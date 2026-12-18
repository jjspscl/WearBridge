import ActivityKit
import Foundation

struct WatchStatusAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        let connected: Bool
        let battery: UInt8?
        let lastSync: Date?

        func status(stale: Bool) -> String {
            if !connected { return "Disconnected" }
            return stale ? "Status out of date" : "Connected"
        }
    }
}
