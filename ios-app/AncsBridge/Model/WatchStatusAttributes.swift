import ActivityKit
import Foundation

/// Only non-identifying connection and watch battery information crosses the
/// app-group boundary. No health, contact, notification or peer fields.
struct BridgeWidgetSnapshot: Codable, Equatable {
    let connected: Bool
    let signal: Date?
    let battery: UInt8?
    let batteryDate: Date?
    let updated: Date

    var linkExpiry: Date? {
        guard connected, let signal else { return nil }
        return min(signal.addingTimeInterval(360), updated.addingTimeInterval(900))
    }

    func status(at now: Date) -> String {
        guard (0..<900).contains(now.timeIntervalSince(updated)) else { return "Stale" }
        guard connected else { return "Disconnected" }
        guard let signal else { return "Waiting" }
        return (0..<360).contains(now.timeIntervalSince(signal)) ? "Connected" : "Stale"
    }

    func charge(at now: Date) -> UInt8? {
        guard let batteryDate, now.timeIntervalSince(batteryDate) < 1800 else { return nil }
        return lastCharge(at: now)
    }

    /// Older readings may be displayed only when explicitly labelled as cached.
    /// A heartbeat never advances the battery measurement time.
    func lastCharge(at now: Date) -> UInt8? {
        guard updated <= now, let battery, battery <= 100, let batteryDate, batteryDate <= now else { return nil }
        return battery
    }

    func refreshDates(after now: Date) -> [Date] {
        var dates = Set([updated.addingTimeInterval(900)])
        if connected, let signal { dates.insert(signal.addingTimeInterval(360)) }
        if let battery, battery <= 100, let batteryDate { dates.insert(batteryDate.addingTimeInterval(1800)) }
        return dates.filter { $0 > now }.sorted()
    }
}

enum BridgeWidgetStore {
    static let kind = "WearBridgeStatus"

    private static var url: URL? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "WearBridgeWidgetGroup") as? String,
              group.hasPrefix("group.") else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appendingPathComponent("bridge-status.json")
    }

    static func read() -> BridgeWidgetSnapshot? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(BridgeWidgetSnapshot.self, from: data)
    }

    static func write(_ value: BridgeWidgetSnapshot) -> Bool {
        guard let url else { return false }
        do {
            try JSONEncoder().encode(value).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return true
        } catch {
            // Never deliberately leave a previous watch's snapshot on screen.
            try? FileManager.default.removeItem(at: url)
            return false
        }
    }
}

struct WatchStatusAttributes: ActivityAttributes {
    enum Purpose: String, Codable { case find, transfer }
    var purpose: Purpose?
    var deadline: Date?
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
