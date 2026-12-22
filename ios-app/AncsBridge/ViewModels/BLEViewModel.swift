import SwiftUI
import CoreBluetooth
import Combine
import ActivityKit
import WidgetKit
import UserNotifications

/// Pure low-battery alert rule for the watch battery reading.
/// Alerts once per downward crossing of `lowThreshold`; re-arms only at or above
/// `rearmThreshold`. Readings older than `maxAge`, too far in the future, invalid,
/// or not strictly newer than the last accepted reading never alert.
struct WatchBatteryAlertPolicy {
    static let lowThreshold: UInt8 = 20
    static let rearmThreshold: UInt8 = 25
    static let maxAge: TimeInterval = 30 * 60

    private(set) var isArmed = true
    private(set) var lastDate: Date?

    init() {}

    /// Clears crossing state and the ordering baseline (new install or new user choice).
    mutating func reset() {
        isArmed = true
        lastDate = nil
    }

    /// Returns true when the caller should raise a low-battery alert.
    mutating func accept(percent: UInt8, date: Date, now: Date) -> Bool {
        guard percent <= 100 else { return false }
        let age = now.timeIntervalSince(date)
        guard (0...Self.maxAge).contains(age) else { return false }
        if let lastDate, date <= lastDate { return false }
        lastDate = date
        if percent >= Self.rearmThreshold {
            isArmed = true
            return false
        }
        guard percent <= Self.lowThreshold, isArmed else { return false }
        isArmed = false
        return true
    }
}

class BLEViewModel: ObservableObject {
    let peripheralManager = PeripheralManager()

    private var cancellables = Set<AnyCancellable>()

    // MARK: Opt-in local alerts

    @Published private(set) var disconnectAlerts = false
    @Published private(set) var lowBatteryAlerts = false
    /// User-facing note about alert permission or scheduling. Nil when nothing to report.
    @Published private(set) var alertMessage: String?

    private static let disconnectAlertsKey = "alerts.disconnect.enabled"
    private static let lowBatteryAlertsKey = "alerts.lowBattery.enabled"
    private static let disconnectNotificationID = "com.wearos.ancsbridge.alert.disconnect"
    private static let lowBatteryNotificationID = "com.wearos.ancsbridge.alert.lowBattery"
    private static let disconnectGraceSeconds: TimeInterval = 60
    private static let deniedMessage = "Notifications are off for WearBridge. Allow them in iOS Settings to use alerts."

    private var wasWatchSubscribed = false
    private var batteryPolicies: [UInt32: WatchBatteryAlertPolicy] = [:]
    private var notificationRequests: [String: UUID] = [:]
    private var disconnectPermissionRequest = UUID()
    private var batteryPermissionRequest = UUID()
    private var publishedWidget: BridgeWidgetSnapshot?

    private typealias Status = Activity<WatchStatusAttributes>
    private var activities: [WatchStatusAttributes.Purpose: Status] = [:]

    private func widgetSnapshot() -> BridgeWidgetSnapshot {
        let manager = peripheralManager
        return BridgeWidgetSnapshot(connected: manager.isWatchSubscribed,
                                    signal: manager.lastBridgeSignal,
                                    battery: manager.healthSyncManager.lastBatteryPercent,
                                    batteryDate: manager.healthSyncManager.lastBatteryDate, updated: Date())
    }

    private func publishWidget(force: Bool = false) {
        let next = widgetSnapshot()
        // Coalesce repeated control messages. Keep cache freshness separate
        // from unrelated UI updates and HealthKit saves.
        if !force, let previous = publishedWidget, previous.connected == next.connected,
           previous.status(at: next.updated) == next.status(at: next.updated),
           previous.battery == next.battery, previous.batteryDate == next.batteryDate,
           next.updated.timeIntervalSince(previous.updated) < 120 { return }
        if BridgeWidgetStore.write(next) {
            publishedWidget = next
            WidgetCenter.shared.reloadTimelines(ofKind: BridgeWidgetStore.kind)
        } else if force || publishedWidget != nil {
            publishedWidget = nil
            WidgetCenter.shared.reloadTimelines(ofKind: BridgeWidgetStore.kind)
        }
    }

    // Optional foreground presentation. Task state stays authoritative even if
    // the user dismisses the activity or disables Live Activities entirely.
    @MainActor private func present(_ purpose: WatchStatusAttributes.Purpose, active: Bool) {
        if !active {
            if let old = activities.removeValue(forKey: purpose) {
                Task { await old.end(nil, dismissalPolicy: .immediate) }
            }
            return
        }
        guard activities[purpose] == nil, UIApplication.shared.applicationState == .active,
              ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let seconds: TimeInterval = purpose == .find ? 30 : 300
        let end = Date().addingTimeInterval(seconds)
        let content = ActivityContent<WatchStatusAttributes.ContentState>(
            state: .init(connected: true, battery: nil, lastSync: nil), staleDate: end)
        guard let activity = try? Status.request(attributes: .init(purpose: purpose, deadline: end),
                                                 content: content) else { return }
        activities[purpose] = activity
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if self?.activities[purpose]?.id == activity.id { self?.present(purpose, active: false) }
        }
    }

    init() {
        let defaults = UserDefaults.standard
        disconnectAlerts = defaults.bool(forKey: Self.disconnectAlertsKey)
        lowBatteryAlerts = defaults.bool(forKey: Self.lowBatteryAlertsKey)

        let health = peripheralManager.healthSyncManager
        Publishers.Merge3(peripheralManager.$isWatchSubscribed.map { _ in () },
                          peripheralManager.$lastBridgeSignal.map { _ in () },
                          health.$lastBatteryDate.map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.publishWidget() }
            .store(in: &cancellables)
        for orphan in Status.activities {
            Task { await orphan.end(nil, dismissalPolicy: .immediate) }
        }
        peripheralManager.tools.$findingWatch.removeDuplicates().sink { [weak self] active in
            Task { @MainActor in self?.present(.find, active: active) }
        }.store(in: &cancellables)
        health.$pendingWorkout.combineLatest(peripheralManager.$isWatchSubscribed)
            .map { $0 && $1 }.removeDuplicates().sink { [weak self] active in
                Task { @MainActor in self?.present(.transfer, active: active) }
            }.store(in: &cancellables)
        // Observe bluetooth state changes to update UI
        peripheralManager.$bluetoothState
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        peripheralManager.$discoveredWatches
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        peripheralManager.$isAdvertising
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        peripheralManager.settingsStore.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        peripheralManager.directory.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        // Health cards observe their model directly. Only the shared controls
        // need bridge availability and the watch-app picker loading state.
        Publishers.Merge4(peripheralManager.$discoveryReady.removeDuplicates().map { _ in () },
                          peripheralManager.$lastBridgeSignal.map { _ in () },
                          peripheralManager.$isWatchSubscribed.removeDuplicates().map { _ in () },
                          health.$isFetchingWatchApps.removeDuplicates().map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        // Subscription loss starts the disconnect alert; reconnect cancels it.
        peripheralManager.$isWatchSubscribed
            .sink { [weak self] subscribed in self?.handleSubscriptionChange(subscribed) }
            .store(in: &cancellables)

        // The CoreBluetooth delegate runs on main. An intentional switch or
        // removal invalidates pending alerts from the previous watch.
        peripheralManager.selectionChanged.sink { [weak self] in
            self?.cancelNotification(id: Self.disconnectNotificationID)
            self?.cancelNotification(id: Self.lowBatteryNotificationID)
            self?.publishWidget(force: true)
        }.store(in: &cancellables)

        // Battery alerts. $lastBatteryDate publishes after the matching percent is set
        // (HealthSyncManager ordering), so reading the percent here yields the same reading.
        // Keep the crossing state by installation across brief disconnects.
        health.$lastBatteryDate
            .sink { [weak self] date in self?.handleBatteryReading(date: date) }
            .store(in: &cancellables)
    }

    func toggleAdvertising() {
        if peripheralManager.isAdvertising {
            peripheralManager.stopAdvertising()
        } else {
            peripheralManager.startAdvertising()
        }
    }

    // MARK: - Alert settings

    func setDisconnectAlerts(_ enabled: Bool) {
        let request = UUID()
        disconnectPermissionRequest = request
        guard enabled else {
            disconnectAlerts = false
            UserDefaults.standard.set(false, forKey: Self.disconnectAlertsKey)
            cancelNotification(id: Self.disconnectNotificationID)
            alertMessage = nil
            return
        }
        requestAlertPermission { [weak self] granted in
            guard let self, self.disconnectPermissionRequest == request else { return }
            self.disconnectAlerts = granted
            UserDefaults.standard.set(granted, forKey: Self.disconnectAlertsKey)
            self.alertMessage = granted ? nil : Self.deniedMessage
        }
    }

    func setLowBatteryAlerts(_ enabled: Bool) {
        let request = UUID()
        batteryPermissionRequest = request
        batteryPolicies.removeAll()
        guard enabled else {
            lowBatteryAlerts = false
            UserDefaults.standard.set(false, forKey: Self.lowBatteryAlertsKey)
            cancelNotification(id: Self.lowBatteryNotificationID)
            alertMessage = nil
            return
        }
        requestAlertPermission { [weak self] granted in
            guard let self, self.batteryPermissionRequest == request else { return }
            self.lowBatteryAlerts = granted
            UserDefaults.standard.set(granted, forKey: Self.lowBatteryAlertsKey)
            self.alertMessage = granted ? nil : Self.deniedMessage
            if granted { self.handleBatteryReading(date: self.peripheralManager.healthSyncManager.lastBatteryDate) }
        }
    }

    // MARK: - Alert handling

    private func handleSubscriptionChange(_ subscribed: Bool) {
        defer { wasWatchSubscribed = subscribed }
        if subscribed {
            cancelNotification(id: Self.disconnectNotificationID)
        } else if wasWatchSubscribed, disconnectAlerts {
            scheduleNotification(id: Self.disconnectNotificationID,
                                 title: "WearBridge disconnected",
                                 body: "The watch connection was lost.",
                                 delay: Self.disconnectGraceSeconds)
        }
    }

    private func handleBatteryReading(date: Date?) {
        let health = peripheralManager.healthSyncManager
        guard let date, let percent = health.lastBatteryPercent,
              let nonce = peripheralManager.settingsStore.selectedInstallNonce, lowBatteryAlerts else { return }
        if batteryPolicies[nonce, default: WatchBatteryAlertPolicy()].accept(percent: percent, date: date, now: Date()) {
            scheduleNotification(id: Self.lowBatteryNotificationID,
                                 title: "Watch battery low",
                                 body: "The watch battery is at \(percent)%.",
                                 delay: nil)
        }
    }

    /// Requests alert permission if needed. `completion` runs on the main queue.
    private func requestAlertPermission(completion: @escaping (Bool) -> Void) {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral:
                DispatchQueue.main.async { completion(true) }
            case .notDetermined:
                center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                    DispatchQueue.main.async { completion(granted) }
                }
            default:
                DispatchQueue.main.async { completion(false) }
            }
        }
    }

    /// Schedules one notification under a WearBridge-only identifier. Replaces only
    /// a pending request with the same identifier. Content is generic: no health
    /// values beyond the battery percentage, no device names or notification text.
    private func scheduleNotification(id: String, title: String, body: String, delay: TimeInterval?) {
        let center = UNUserNotificationCenter.current()
        let token = UUID()
        notificationRequests[id] = token
        Task { @MainActor [weak self] in
            let settings = await center.notificationSettings()
            guard let self, self.notificationRequests[id] == token else { return }
            guard [.authorized, .provisional, .ephemeral].contains(settings.authorizationStatus) else {
                self.alertMessage = Self.deniedMessage
                return
            }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            let trigger = delay.map { UNTimeIntervalNotificationTrigger(timeInterval: max($0, 1), repeats: false) }
            center.removePendingNotificationRequests(withIdentifiers: [id])
            do {
                try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
                if self.notificationRequests[id] == nil { self.cancelNotification(id: id) }
            } catch {
                if self.notificationRequests[id] == token { self.alertMessage = "Could not schedule a WearBridge alert." }
            }
        }
    }

    /// Cancels only the named WearBridge request, pending and delivered.
    private func cancelNotification(id: String) {
        notificationRequests[id] = nil
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [id])
        center.removeDeliveredNotifications(withIdentifiers: [id])
    }
}
