import Foundation

/// Per-watch consent switches. All off until the user enables them.
struct ToolGrants: Equatable {
    var camera: Bool
    var ring: Bool
    var contacts: Bool

    init(camera: Bool = false, ring: Bool = false, contacts: Bool = false) {
        self.camera = camera
        self.ring = ring
        self.contacts = contacts
    }

    init(bits: Int) {
        self.init(camera: bits & 1 != 0, ring: bits & 2 != 0, contacts: bits & 4 != 0)
    }

    var bits: Int {
        (camera ? 1 : 0) | (ring ? 2 : 0) | (contacts ? 4 : 0)
    }

    static let none = ToolGrants()
}

enum ToolGrantKind {
    case camera
    case ring
    case contacts
}

/// Persists confirmed trust and grants per watch, keyed by BLE peer UUID.
///
/// Only the selected peer's record is ever read or written through `trustedPeer` and `grants`.
/// Grants are never copied between peers. The legacy single-peer keys are migrated once
/// into the per-peer map and then removed.
final class ToolTrustStore {
    private let defaults: UserDefaults
    private let legacyPeerKey = "companionTools.trustedPeer.v1"
    private let legacyGrantsKey = "companionTools.grants.v1"
    private let recordsKey = "companionTools.peerTrust.v2"
    private let noSelectionKey = "companionTools.noSelection.v2"

    /// Peer chosen by `selectWatch`. Nil means no watch is selected.
    private(set) var selectedPeer: UUID?
    /// True once `selectWatch` has been called. Until then the store falls back to a sole trusted peer.
    private(set) var selectionIsExplicit = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        migrateLegacyIfNeeded()
        let stored = records()
        if defaults.bool(forKey: noSelectionKey) {
            selectionIsExplicit = true
        } else if stored.count == 1, let only = stored.keys.first {
            selectedPeer = UUID(uuidString: only)
        }
    }

    /// Selects the watch whose trust and grants apply. Nil selects no watch. Loads nothing else.
    func selectWatch(_ peer: UUID?) {
        selectedPeer = peer
        selectionIsExplicit = true
        defaults.set(peer == nil, forKey: noSelectionKey)
    }

    /// Purges trust and grants for `peer` only. Clears selection if it was that peer.
    func forgetWatch(_ peer: UUID) {
        var stored = records()
        stored.removeValue(forKey: peer.uuidString)
        saveRecords(stored)
        if selectedPeer == peer { selectWatch(nil) }
    }

    /// The selected peer, only when it has a confirmed trust record.
    var trustedPeer: UUID? {
        get {
            guard let peer = selectedPeer, records()[peer.uuidString] != nil else { return nil }
            return peer
        }
        set {
            var stored = records()
            if let value = newValue {
                if stored[value.uuidString] == nil {
                    stored[value.uuidString] = ToolGrants.none.bits
                }
                selectedPeer = value
                saveRecords(stored)
            } else if let current = selectedPeer {
                stored.removeValue(forKey: current.uuidString)
                saveRecords(stored)
            }
        }
    }

    /// Grants for the selected peer. Empty when no peer is trusted.
    var grants: ToolGrants {
        get {
            guard let peer = trustedPeer, let bits = records()[peer.uuidString] else { return .none }
            return ToolGrants(bits: bits)
        }
        set {
            guard let peer = trustedPeer else { return }
            var stored = records()
            stored[peer.uuidString] = newValue.bits
            saveRecords(stored)
        }
    }

    /// Removes trust and grants for the selected peer only.
    func clear() {
        trustedPeer = nil
    }

    // MARK: - Storage

    private func records() -> [String: Int] {
        defaults.dictionary(forKey: recordsKey) as? [String: Int] ?? [:]
    }

    private func saveRecords(_ stored: [String: Int]) {
        if stored.isEmpty {
            defaults.removeObject(forKey: recordsKey)
        } else {
            defaults.set(stored, forKey: recordsKey)
        }
    }

    /// Moves the legacy single trusted peer and grants into the per-peer map, then removes legacy keys.
    /// Existing per-peer records win; the legacy peer is added only when absent.
    private func migrateLegacyIfNeeded() {
        guard defaults.object(forKey: legacyPeerKey) != nil || defaults.object(forKey: legacyGrantsKey) != nil else {
            return
        }
        if let peer = defaults.string(forKey: legacyPeerKey).flatMap(UUID.init(uuidString:)) {
            var stored = records()
            if stored[peer.uuidString] == nil {
                stored[peer.uuidString] = defaults.integer(forKey: legacyGrantsKey)
            }
            saveRecords(stored)
        }
        defaults.removeObject(forKey: legacyPeerKey)
        defaults.removeObject(forKey: legacyGrantsKey)
    }
}
