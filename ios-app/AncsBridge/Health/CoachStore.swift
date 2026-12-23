import Foundation
import UserNotifications

/// Numeric check-in snapshot for the optional export. Ranges:
/// satisfaction and energy 1...5, habitsDone 0...3, score 0...100.
struct CoachCheckIn: Codable, Equatable, Sendable {
    var satisfaction: Int?
    var energy: Int?
    var habitsDone: Int?
    var score: Int?
}

struct CoachDay: Codable, Equatable, Sendable {
    var energy: Int?
    var satisfaction: Int?
    var habits: Set<CoachHabit> = []
    var score: Int?
}

struct CoachReminderPrefs: Codable, Equatable, Sendable {
    var bedtimeOn = false
    var morningOn = false
    /// Off: generic text with no numbers. On: includes target times.
    var detailed = false
    var bedtimeMinute = 1320
    var morningMinute = 420
}

struct CoachState: Codable, Equatable, Sendable {
    var survey: CoachSurvey?
    var planStart: Date?
    /// Keyed by CoachDayKey (yyyymmdd).
    var days: [Int: CoachDay] = [:]
    var reminders = CoachReminderPrefs()
    /// Last weekly recommendation. Do not move it again when answers change midweek.
    var bedtimeAnchor: Int?
    var bedtimeWeek = 0
    /// Sleep score captured before the plan's first change.
    var baselineScore: Int?

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        survey = try c.decodeIfPresent(CoachSurvey.self, forKey: .survey)
        planStart = try c.decodeIfPresent(Date.self, forKey: .planStart)
        days = try c.decodeIfPresent([Int: CoachDay].self, forKey: .days) ?? [:]
        reminders = try c.decodeIfPresent(CoachReminderPrefs.self, forKey: .reminders) ?? CoachReminderPrefs()
        bedtimeAnchor = try c.decodeIfPresent(Int.self, forKey: .bedtimeAnchor)
        bedtimeWeek = try c.decodeIfPresent(Int.self, forKey: .bedtimeWeek) ?? 0
        baselineScore = try c.decodeIfPresent(Int.self, forKey: .baselineScore)
    }

    mutating func advanceBedtime(metrics: [SleepCoachEngine.NightMetric], advancedWeeks: Int) {
        guard let survey else { return }
        let anchor = bedtimeAnchor ?? SleepCoachEngine.anchorClock(survey, metrics: metrics)
        bedtimeAnchor = SleepCoachEngine.recommendedBedtime(survey: survey, metrics: metrics, anchor: anchor,
            advancedWeeks: max(0, advancedWeeks - bedtimeWeek))
        bedtimeWeek = max(bedtimeWeek, advancedWeeks)
    }

    /// Checklist count per local day start.
    nonisolated func habitCounts(_ calendar: Calendar) -> [Date: Int] {
        var out: [Date: Int] = [:]
        for (key, day) in days {
            if let date = CoachDayKey.date(key, calendar) {
                out[date] = min(SleepCoachEngine.habitsPerDay, day.habits.count)
            }
        }
        return out
    }

    /// Check-in for a local wake day, or nil when nothing was recorded.
    nonisolated func checkIn(day: Date, calendar: Calendar) -> CoachCheckIn? {
        guard let record = days[CoachDayKey.make(day, calendar)] else { return nil }
        return CoachCheckIn(
            satisfaction: record.satisfaction.map { min(5, max(1, $0)) },
            energy: record.energy.map { min(5, max(1, $0)) },
            habitsDone: min(SleepCoachEngine.habitsPerDay, record.habits.count),
            score: record.score.map { min(100, max(0, $0)) }
        )
    }

    /// Energy and satisfaction values on or after `since` (local day).
    func recentValues(since: Date, _ calendar: Calendar) -> (energy: [Int], satisfaction: [Int]) {
        let start = calendar.startOfDay(for: since)
        var energy: [Int] = []
        var satisfaction: [Int] = []
        for (key, day) in days.sorted(by: { $0.key < $1.key }) {
            guard let date = CoachDayKey.date(key, calendar), date >= start else { continue }
            if let value = day.energy { energy.append(value) }
            if let value = day.satisfaction { satisfaction.append(value) }
        }
        return (energy, satisfaction)
    }
}

/// Protected per-install store. One file per HELLO nonce, excluded from backup.
enum CoachStore {
    nonisolated static func directory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("WatchBridge/Coach", isDirectory: true)
    }

    nonisolated static func fileURL(nonce: UInt32) -> URL {
        directory().appendingPathComponent("coach-\(nonce).json")
    }

    /// Never overwrite or silently export an unreadable protected file as a new plan.
    nonisolated static func read(nonce: UInt32) throws -> CoachState {
        do {
            let data = try Data(contentsOf: fileURL(nonce: nonce))
            return try JSONDecoder().decode(CoachState.self, from: data)
        } catch CocoaError.fileReadNoSuchFile {
            return CoachState()
        }
    }

    /// Writes atomically with complete file protection. Returns false on failure.
    @discardableResult
    nonisolated static func save(_ state: CoachState, nonce: UInt32) -> Bool {
        let dir = directory()
        do {
            try FileManager.default.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.complete]
            )
            var excluded = URLResourceValues()
            excluded.isExcludedFromBackup = true
            var dirURL = dir
            try dirURL.setResourceValues(excluded)

            let data = try JSONEncoder().encode(state)
            let url = fileURL(nonce: nonce)
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            var fileTarget = url
            try fileTarget.setResourceValues(excluded)
            return true
        } catch {
            return false
        }
    }

    /// Deletes all coach data for this nonce. Prefer `CoachReminders.deleteAll`,
    /// which also cancels pending reminders in order.
    static func remove(at url: URL) -> Bool {
        do {
            try FileManager.default.removeItem(at: url)
            return true
        } catch CocoaError.fileNoSuchFile {
            return true
        } catch {
            return false
        }
    }

}

/// Local reminders with fixed identifiers. Generic by default; never carries
/// watch data. All state changes run through one serialized queue, so
/// permission prompts, watch switches, saves and resets cannot interleave.
@MainActor
enum CoachReminders {
    enum Kind: Sendable { case bedtime, morning }

    static let bedtimeIdentifier = "coach.bedtime"
    static let morningIdentifier = "coach.morning"
    private static let identifiers = [bedtimeIdentifier, morningIdentifier]
    private static var activeNonce: UInt32?

    /// Tail of the serialized chain. Each queued operation awaits its predecessor.
    private static var tail: Task<Void, Never>?

    static func serialized<T: Sendable>(_ work: @escaping @MainActor () async -> T) async -> T {
        let previous = tail
        let task = Task<T, Never> { @MainActor in
            _ = await previous?.value
            return await work()
        }
        tail = Task { @MainActor in _ = await task.value }
        return await task.value
    }

    /// nil cancels every coach schedule. A nonce replaces the fixed schedules
    /// with the enabled reminders for that watch.
    static func refresh(nonce: UInt32?) {
        if nonce != activeNonce {
            let center = UNUserNotificationCenter.current()
            center.removePendingNotificationRequests(withIdentifiers: identifiers)
            center.removeDeliveredNotifications(withIdentifiers: identifiers)
        }
        activeNonce = nonce
        Task { @MainActor in
            await serialized { await apply(nonce: activeNonce) }
        }
    }

    /// Clears coach data for the watch and cancels its schedules, in order.
    static func deleteAll(nonce: UInt32) async -> Bool {
        await serialized {
            if activeNonce == nonce {
                UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: identifiers)
                await apply(nonce: nil)
            }
            return CoachStore.remove(at: CoachStore.fileURL(nonce: nonce))
        }
    }

    /// Consent path. Asks iOS only when enabling. Permission is requested before
    /// loading state, so check-ins written during the prompt are kept.
    static func update(nonce: UInt32, requestPermission: Bool,
                       _ change: @escaping @MainActor (inout CoachReminderPrefs) -> Void) async -> Bool {
        await serialized { () async -> Bool in
            guard nonce == activeNonce else { return false }
            if requestPermission {
                let granted = (try? await UNUserNotificationCenter.current()
                    .requestAuthorization(options: [.alert, .sound])) ?? false
                guard granted, nonce == activeNonce else { return false }
            }
            guard var state = try? CoachStore.read(nonce: nonce), state.survey != nil else { return false }
            let previous = state.reminders
            change(&state.reminders)
            guard CoachStore.save(state, nonce: nonce) else { return false }
            if (previous.detailed && !state.reminders.detailed) ||
                (previous.bedtimeOn && !state.reminders.bedtimeOn) ||
                (previous.morningOn && !state.reminders.morningOn) {
                UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: identifiers)
            }
            await apply(nonce: nonce)
            return true
        }
    }

    /// Replaces coach schedules. Call only inside `serialized`.
    static func apply(nonce: UInt32?) async {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
        guard let nonce, nonce == activeNonce else { return }

        guard let prefs = try? CoachStore.read(nonce: nonce).reminders else { return }
        guard prefs.bedtimeOn || prefs.morningOn, await isAuthorized(center), nonce == activeNonce else { return }

        if prefs.bedtimeOn {
            await schedule(center, id: bedtimeIdentifier, minute: prefs.bedtimeMinute,
                           title: "Wind-down time", detailed: prefs.detailed,
                           detailText: "Recommended lights out \(clockText(prefs.bedtimeMinute)).")
        }
        if prefs.morningOn && nonce == activeNonce {
            await schedule(center, id: morningIdentifier, minute: prefs.morningMinute,
                           title: "Morning check-in", detailed: prefs.detailed,
                           detailText: "Usual wake time \(clockText(prefs.morningMinute)). Log your energy.")
        }
    }

    private static func isAuthorized(_ center: UNUserNotificationCenter) async -> Bool {
        let settings = await center.notificationSettings()
        return settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
    }

    private static func schedule(_ center: UNUserNotificationCenter, id: String, minute: Int,
                                 title: String, detailed: Bool, detailText: String) async {
        guard (0..<1440).contains(minute) else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = detailed ? detailText : "Open WearBridge for your check-in."
        content.sound = .default
        var components = DateComponents()
        components.hour = minute / 60
        components.minute = minute % 60
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: true)
        try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }

    static func clockText(_ minute: Int) -> String {
        String(format: "%02d:%02d", minute / 60, minute % 60)
    }
}
