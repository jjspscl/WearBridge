import Foundation
import CryptoKit

/// BLE central identities are separate from names returned by iOS watch discovery.
/// Only the selected central may bind a HELLO nonce or use the companion channels.
final class WatchDirectory: ObservableObject {
    struct Watch: Codable, Identifiable, Equatable {
        let id: UUID
        let number: Int
        var nonce: UInt32?
        var liveCalls = false
        var goals: [String: Int]?
        /// Local display name only. Never sent over BLE.
        var nickname: String?
        var lastConnected: Date?
        var title: String {
            if let nickname, !nickname.isEmpty { return nickname }
            return "Watch \(number)"
        }
    }

    private struct State: Codable {
        var watches: [Watch] = []
        var active: UUID?
        var nextNumber = 1
        // Preserve ownership of saved-ID ranges after removal without retaining
        // the removed central's UUID or displaying its previous watch slot.
        var owners: [String: Data] = [:]
    }

    private let defaults: UserDefaults
    private static let key = "bridge.watchDirectory.v1"
    @Published private var state: State
    var watches: [Watch] { state.watches }
    var active: UUID? { state.active }
    var selected: Watch? { watches.first { $0.id == active } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key) {
            // A damaged directory must never silently select the next subscriber.
            state = (try? JSONDecoder().decode(State.self, from: data)) ?? State(nextNumber: 2)
        } else {
            state = State()
        }
    }

    private func save(_ next: State) {
        guard let data = try? JSONEncoder().encode(next) else { return }
        defaults.set(data, forKey: Self.key)
        state = next
    }

    func allows(_ peer: UUID) -> Bool { selected?.id == peer }
    func nonce(for peer: UUID) -> UInt32? { watches.first { $0.id == peer }?.nonce }

    /// Sets or clears the local nickname (max 24 characters, trimmed).
    func rename(_ peer: UUID, to name: String) {
        guard let index = watches.firstIndex(where: { $0.id == peer }) else { return }
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(24))
        let next = trimmed.isEmpty ? nil : trimmed
        guard watches[index].nickname != next else { return }
        var updated = state
        updated.watches[index].nickname = next
        save(updated)
    }

    /// Saved watches not connected for 30 days and not subscribed. Watches without a recorded time are never flagged.
    func unusedIDs(now: Date, online: Set<UUID>) -> Set<UUID> {
        Set(watches.compactMap { watch -> UUID? in
            guard !online.contains(watch.id), !allows(watch.id), let last = watch.lastConnected,
                  now.timeIntervalSince(last) > 30 * 86_400 else { return nil }
            return watch.id
        })
    }

    /// Records the last successful bridge handshake for a watch.
    func markConnected(_ peer: UUID, at date: Date) {
        guard let index = watches.firstIndex(where: { $0.id == peer }) else { return }
        if let last = watches[index].lastConnected, (0..<3600).contains(date.timeIntervalSince(last)) { return }
        var next = state
        next.watches[index].lastConnected = date
        save(next)
    }

    func setLiveCalls(_ enabled: Bool) {
        guard let index = watches.firstIndex(where: { $0.id == active }) else { return }
        var next = state
        next.watches[index].liveCalls = enabled
        save(next)
    }

    /// User-selected daily targets only. Health samples stay in HealthKit.
    func setGoal(_ amount: Int?, for metric: HistoryMetric, watch: UUID) {
        guard allows(watch), [.steps, .flights, .meters].contains(metric),
              let index = watches.firstIndex(where: { $0.id == watch }) else { return }
        if let amount, !(1...100_000).contains(amount) { return }
        var next = state
        var goals = next.watches[index].goals ?? [:]
        goals[metric.rawValue] = amount
        next.watches[index].goals = goals
        save(next)
    }

    func observe(_ peer: UUID) {
        if state.nextNumber == 1, watches.isEmpty { select(peer) }
    }

    func select(_ peer: UUID) {
        guard !allows(peer) else { return }
        var next = state
        if !watches.contains(where: { $0.id == peer }) {
            next.watches.append(Watch(id: peer, number: next.nextNumber))
            next.nextNumber += 1
        }
        next.active = peer
        save(next)
    }

    private func owner(_ peer: UUID, nonce: UInt32) -> Data {
        Data(SHA256.hash(data: Data("\(peer.uuidString):\(nonce)".utf8)))
    }

    func canBind(_ nonce: UInt32, to peer: UUID) -> Bool {
        guard allows(peer) else { return false }
        guard let stored = state.owners[String(nonce)] else { return true }
        return stored == owner(peer, nonce: nonce)
    }

    @discardableResult
    func bind(_ nonce: UInt32, to peer: UUID) -> Bool {
        guard canBind(nonce, to: peer), let index = watches.firstIndex(where: { $0.id == peer }) else { return false }
        if watches[index].nonce == nonce { return true }
        var next = state
        next.watches[index].nonce = nonce
        next.owners[String(nonce)] = owner(peer, nonce: nonce)
        save(next)
        return self.nonce(for: peer) == nonce
    }

    func installs(for peer: UUID) -> Set<UInt32> {
        Set(state.owners.compactMap { key, value in
            guard let nonce = UInt32(key), value == owner(peer, nonce: nonce) else { return nil }
            return nonce
        })
    }

    func remove(_ peer: UUID) {
        guard watches.contains(where: { $0.id == peer }) else { return }
        var next = state
        next.watches.removeAll { $0.id == peer }
        if next.active == peer { next.active = nil }
        save(next)
    }
}

/// UserDefaults-backed settings storage.
class SettingsStore: ObservableObject {
    private let defaults: UserDefaults

    private enum Keys {
        static let autoAdvertise = "autoAdvertise"
        static let installCaches = "healthInstallCaches"
        static let selectedInstallNonce = "healthSelectedInstallNonce"
    }

    /// Per-install health-bridge cache (triggers and watch app list), keyed by
    /// the HELLO install nonce so one watch never receives another's list.
    private struct InstallCache: Codable {
        var triggers: [RemoteTrigger] = []
        var apps: [RemoteAppInfo] = []
        var appsFetchedAt: Date?
    }

    @Published var autoAdvertise: Bool {
        didSet { defaults.set(autoAdvertise, forKey: Keys.autoAdvertise) }
    }

    /// Per-install caches. Persisted as one JSON blob keyed by decimal nonce.
    private var installCaches: [String: InstallCache]

    /// Last install seen over HELLO (the "selected" watch). Kept across launches
    /// so the offline trigger/app picker shows that watch's cache.
    @Published private(set) var selectedInstallNonce: UInt32?

    /// Triggers of the selected install. Edits apply to that install only.
    @Published private(set) var remoteTriggers: [RemoteTrigger] = []

    /// Last watch app list of the selected install (offline picker source).
    @Published private(set) var watchApps: [RemoteAppInfo] = []
    @Published private(set) var watchAppsFetchedAt: Date?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.autoAdvertise = defaults.bool(forKey: Keys.autoAdvertise)
        if let data = defaults.data(forKey: Keys.installCaches),
           let caches = try? JSONDecoder().decode([String: InstallCache].self, from: data) {
            self.installCaches = caches
        } else {
            self.installCaches = [:]
        }
        if let raw = defaults.object(forKey: Keys.selectedInstallNonce) as? Int,
           let nonce = UInt32(exactly: raw) {
            self.selectedInstallNonce = nonce
        } else {
            self.selectedInstallNonce = nil
        }
        if let nonce = selectedInstallNonce {
            let cache = installCaches[String(nonce)] ?? InstallCache()
            self.remoteTriggers = cache.triggers
            self.watchApps = cache.apps
            self.watchAppsFetchedAt = cache.appsFetchedAt
        }
        // Default to false — discoverability only via Add New Watch flow
        if !defaults.contains(key: Keys.autoAdvertise) {
            self.autoAdvertise = false
        }
    }

    // MARK: - Per-install health cache

    /// Older builds did not record which central owned each cache. Keep those
    /// lists separate even if a new subscriber presents the same install nonce.
    func quarantineUnownedCaches(directory: WatchDirectory) {
        let owned = Set(directory.watches.flatMap { directory.installs(for: $0.id) })
        let unknown = Set(installCaches.keys.compactMap(UInt32.init)).subtracting(owned)
        guard !unknown.isEmpty else { return }
        let unassigned = installCaches.filter { unknown.contains(UInt32($0.key) ?? 0) }
        guard let data = try? JSONEncoder().encode(unassigned) else { return }
        defaults.set(data, forKey: "unassignedHealthInstallCaches")
        forgetInstalls(unknown)
    }

    /// Legacy triggers or app lists still lack a verified watch owner.
    var hasUnassignedCaches: Bool { defaults.object(forKey: "unassignedHealthInstallCaches") != nil }

    func clearUnassignedCaches() {
        for key in ["unassignedHealthInstallCaches", "remoteTriggers", "watchApps", "watchAppsFetchedAt"] {
            defaults.removeObject(forKey: key)
        }
    }

    func deselectInstall() {
        selectedInstallNonce = nil
        defaults.removeObject(forKey: Keys.selectedInstallNonce)
        remoteTriggers = []
        watchApps = []
        watchAppsFetchedAt = nil
    }

    func forgetInstalls(_ nonces: Set<UInt32>) {
        if let current = selectedInstallNonce, nonces.contains(current) { deselectInstall() }
        for nonce in nonces { installCaches.removeValue(forKey: String(nonce)) }
        if let data = try? JSONEncoder().encode(installCaches) { defaults.set(data, forKey: Keys.installCaches) }
    }

    /// Triggers stored for one install. Unknown installs get an empty list.
    func triggers(for nonce: UInt32) -> [RemoteTrigger] {
        installCaches[String(nonce)]?.triggers ?? []
    }

    /// Makes `nonce` the selected install and loads its cache for the UI.
    func selectInstall(_ nonce: UInt32) {
        selectedInstallNonce = nonce
        defaults.set(Int(nonce), forKey: Keys.selectedInstallNonce)
        let cache = installCaches[String(nonce)] ?? InstallCache()
        remoteTriggers = cache.triggers
        watchApps = cache.apps
        watchAppsFetchedAt = cache.appsFetchedAt
    }

    /// Appends a trigger to the selected install. No-op without a selected install.
    func addRemoteTrigger(kind: UInt8, payload: String) {
        guard let nonce = selectedInstallNonce else { return }
        var list = triggers(for: nonce)
        let used = Set(list.map(\.index))
        guard let nextIndex = (UInt8.min...UInt8.max).first(where: { !used.contains($0) }) else { return }
        list.append(RemoteTrigger(index: nextIndex, kind: kind, payload: payload))
        setTriggers(list, for: nonce)
    }

    /// Removes triggers at offsets of the selected install's list.
    func removeRemoteTriggers(atOffsets offsets: IndexSet) {
        guard let nonce = selectedInstallNonce else { return }
        var list = triggers(for: nonce)
        list.remove(atOffsets: offsets)
        setTriggers(list, for: nonce)
    }

    /// Replaces the stored trigger list for one install.
    func setTriggers(_ triggers: [RemoteTrigger], for nonce: UInt32) {
        var cache = installCaches[String(nonce)] ?? InstallCache()
        cache.triggers = triggers
        store(cache, for: nonce)
        if nonce == selectedInstallNonce { remoteTriggers = triggers }
    }

    /// Stores a fetched app list for one install, with its fetch time.
    func setWatchApps(_ apps: [RemoteAppInfo], fetchedAt: Date, for nonce: UInt32) {
        var cache = installCaches[String(nonce)] ?? InstallCache()
        cache.apps = apps
        cache.appsFetchedAt = fetchedAt
        store(cache, for: nonce)
        if nonce == selectedInstallNonce {
            watchApps = apps
            watchAppsFetchedAt = fetchedAt
        }
    }

    private func store(_ cache: InstallCache, for nonce: UInt32) {
        installCaches[String(nonce)] = cache
        if let data = try? JSONEncoder().encode(installCaches) {
            defaults.set(data, forKey: Keys.installCaches)
        }
    }

}

private extension UserDefaults {
    func contains(key: String) -> Bool {
        return object(forKey: key) != nil
    }
}
