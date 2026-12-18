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

/// Persists only the explicitly confirmed trusted peer and its grants.
final class ToolTrustStore {
    private let defaults: UserDefaults
    private let peerKey = "companionTools.trustedPeer.v1"
    private let grantsKey = "companionTools.grants.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var trustedPeer: UUID? {
        get { defaults.string(forKey: peerKey).flatMap(UUID.init(uuidString:)) }
        set {
            if let value = newValue {
                defaults.set(value.uuidString, forKey: peerKey)
            } else {
                defaults.removeObject(forKey: peerKey)
            }
        }
    }

    var grants: ToolGrants {
        get { ToolGrants(bits: defaults.integer(forKey: grantsKey)) }
        set { defaults.set(newValue.bits, forKey: grantsKey) }
    }

    func clear() {
        defaults.removeObject(forKey: peerKey)
        defaults.removeObject(forKey: grantsKey)
    }
}
