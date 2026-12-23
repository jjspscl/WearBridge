import Foundation

// Original, deterministic wellness coach. Pure functions only: no I/O, no
// networking, no logging. Wellness guidance, not medical advice.

// MARK: - Survey vocabulary

enum CoachProfile: String, Codable, CaseIterable, Identifiable, Sendable {
    case steady, catchUp, earlyRise, lateSettler

    var id: String { rawValue }

    var title: String {
        switch self {
        case .steady: return "Steady"
        case .catchUp: return "Catch-up"
        case .earlyRise: return "Early rise"
        case .lateSettler: return "Late settler"
        }
    }

    var summary: String {
        switch self {
        case .steady: return "Steady 8 h nights on a fixed schedule."
        case .catchUp: return "Longer target while you rebuild a short-sleep pattern."
        case .earlyRise: return "Earlier wind-down for an early start."
        case .lateSettler: return "Later rhythm, shifted in small steps."
        }
    }

    /// Target sleep need in hours.
    var needHours: Double {
        switch self {
        case .steady: return 8
        case .catchUp: return 8.5
        case .earlyRise, .lateSettler: return 7.5
        }
    }

    /// Allowed bedtime/wake spread in minutes before regularity drops to 50.
    var toleranceMinutes: Double {
        switch self {
        case .steady, .earlyRise: return 30
        case .catchUp, .lateSettler: return 45
        }
    }
}

enum CoachGoal: String, Codable, CaseIterable, Identifiable, Sendable {
    case moreSleep, steadierBedtime, feelRested, fewerWakeups

    var id: String { rawValue }

    var title: String {
        switch self {
        case .moreSleep: return "Sleep longer"
        case .steadierBedtime: return "Steadier bedtime"
        case .feelRested: return "Feel rested"
        case .fewerWakeups: return "Fewer wake-ups"
        }
    }

    /// Focus this goal feeds into when the plan orders its weeks.
    var focus: CoachFocus {
        switch self {
        case .moreSleep: return .sleepLonger
        case .steadierBedtime: return .steadyBedtime
        case .feelRested: return .fallAsleepFaster
        case .fewerWakeups: return .fewerWakeups
        }
    }
}

struct CoachSurvey: Codable, Equatable, Sendable {
    /// Manual schedule type. Used only when `profileOverridden` is true.
    var profile: CoachProfile = .steady
    /// False: the suggested profile (from duration and regularity) is used.
    var profileOverridden = false
    var goals: Set<CoachGoal> = []
    var variableWakeTime = false
    /// Usual wake time, local clock minutes 0..<1440.
    var wakeMinute: Int = 420
    /// Typical time to fall asleep, minutes 0...120.
    var latencyMinutes: Int = 15
    /// Typical night-time wake-ups, 0...5.
    var interruptions: Int = 0
    var caffeineAfterNoon = false
    /// Evenings with alcohol per week, 0...7.
    var alcoholEveningsPerWeek: Int = 0
    /// Starting satisfaction, 1...5.
    var baselineSatisfaction: Int = 3

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        variableWakeTime = try c.decodeIfPresent(Bool.self, forKey: .variableWakeTime) ?? false
        profile = try c.decodeIfPresent(CoachProfile.self, forKey: .profile) ?? .steady
        profileOverridden = try c.decodeIfPresent(Bool.self, forKey: .profileOverridden) ?? false
        goals = try c.decodeIfPresent(Set<CoachGoal>.self, forKey: .goals) ?? []
        wakeMinute = try c.decodeIfPresent(Int.self, forKey: .wakeMinute) ?? 420
        latencyMinutes = try c.decodeIfPresent(Int.self, forKey: .latencyMinutes) ?? 15
        interruptions = try c.decodeIfPresent(Int.self, forKey: .interruptions) ?? 0
        caffeineAfterNoon = try c.decodeIfPresent(Bool.self, forKey: .caffeineAfterNoon) ?? false
        alcoholEveningsPerWeek = try c.decodeIfPresent(Int.self, forKey: .alcoholEveningsPerWeek) ?? 0
        baselineSatisfaction = try c.decodeIfPresent(Int.self, forKey: .baselineSatisfaction) ?? 3
    }

    var normalized: CoachSurvey {
        var copy = self
        copy.wakeMinute = min(1439, max(0, wakeMinute))
        copy.latencyMinutes = min(120, max(0, latencyMinutes))
        copy.interruptions = min(5, max(0, interruptions))
        copy.alcoholEveningsPerWeek = min(7, max(0, alcoholEveningsPerWeek))
        copy.baselineSatisfaction = min(5, max(1, baselineSatisfaction))
        return copy
    }
}

// MARK: - Focus and habits

/// Four weekly focuses. Each successful week uses a different one.
enum CoachFocus: String, Codable, CaseIterable, Identifiable, Sendable {
    case sleepLonger, steadyBedtime, fallAsleepFaster, fewerWakeups

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sleepLonger: return "Sleep longer"
        case .steadyBedtime: return "Steady bedtime"
        case .fallAsleepFaster: return "Fall asleep faster"
        case .fewerWakeups: return "Fewer wake-ups"
        }
    }

    var summary: String {
        switch self {
        case .sleepLonger: return "Protect time in bed before the wake time."
        case .steadyBedtime: return "Keep the same lights-out time, moved gradually."
        case .fallAsleepFaster: return "Shorten the time from lights-out to sleep."
        case .fewerWakeups: return "Reduce night-time disruptions."
        }
    }

    /// Exactly three habits per focus.
    var habits: [CoachHabit] {
        switch self {
        case .sleepLonger: return [.bedtimeAnchor, .caffeineCutoff, .alcoholLimit]
        case .steadyBedtime: return [.fixedWake, .bedtimeAnchor, .morningLight]
        case .fallAsleepFaster: return [.windDown, .screensDim, .caffeineCutoff]
        case .fewerWakeups: return [.alcoholLimit, .caffeineCutoff, .screensDim]
        }
    }
}

enum CoachHabit: String, Codable, CaseIterable, Identifiable, Sendable {
    case fixedWake, morningLight, windDown, caffeineCutoff, screensDim, alcoholLimit, bedtimeAnchor

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fixedWake: return "Same wake time"
        case .morningLight: return "Morning light"
        case .windDown: return "Wind-down routine"
        case .caffeineCutoff: return "Caffeine cutoff"
        case .screensDim: return "Dim screens at night"
        case .alcoholLimit: return "Alcohol-free evening"
        case .bedtimeAnchor: return "Lights out at this week's time"
        }
    }

    var detail: String {
        switch self {
        case .fixedWake: return "Get up at your usual time, even after a short night."
        case .morningLight: return "Spend a few minutes outdoors soon after waking."
        case .windDown: return "Start a calm 20-minute routine before bed."
        case .caffeineCutoff: return "No caffeine after noon."
        case .screensDim: return "Lower screen brightness in the last hour."
        case .alcoholLimit: return "Skip alcohol in the evening where possible."
        case .bedtimeAnchor: return "Aim for this week's recommended bedtime."
        }
    }
}

/// Stable local-day key: yyyymmdd. Avoids timezone drift in stored records.
enum CoachDayKey {
    nonisolated static func make(_ day: Date, _ calendar: Calendar) -> Int {
        let c = calendar.dateComponents([.year, .month, .day], from: day)
        return (c.year ?? 0) * 10000 + (c.month ?? 0) * 100 + (c.day ?? 0)
    }

    nonisolated static func date(_ key: Int, _ calendar: Calendar) -> Date? {
        let components = DateComponents(year: key / 10000, month: key / 100 % 100, day: key % 100)
        return calendar.date(from: components).map { calendar.startOfDay(for: $0) }
    }
}

// MARK: - Engine

enum SleepCoachEngine {
    /// Last 14 wake days, today−13 through today, inclusive.
    static let windowDays = 14
    static let minimumNights = 3
    static let minimumCountedDuration: TimeInterval = 3 * 3600
    static let guidanceStepMinutes = 15.0
    static let minimumPlanWeeks = 4
    static let maximumPlanWeeks = 8
    /// Checklist size; adherence denominator.
    nonisolated static let habitsPerDay = 3
    static let adherenceThreshold = 0.5

    enum Eligibility: Equatable, Sendable {
        case eligible(nights: Int)
        case needMore(have: Int, need: Int)
    }

    struct NightMetric: Equatable, Sendable {
        let day: Date
        /// Minutes since local noon, so late bedtimes stay contiguous.
        let bedtime: Double
        /// Minutes since local noon.
        let wake: Double
        let hours: Double
        /// Nil unless the watch measured awake time for this night.
        let awakeFraction: Double?
    }

    struct Guidance: Equatable, Sendable {
        let currentBedtime: Int
        let targetBedtime: Int
        let nextBedtime: Int
        let stepMinutes: Int
    }

    struct Axes: Equatable, Sendable {
        var duration: Int?
        var regularity: Int?
        var awake: Int?
        var timing: Int?
        var satisfaction: Int?
        /// Self-rated energy. Reported separately, never blended into `overall`.
        var energy: Int?

        /// Sleep score 0...100 from the five sleep axes only.
        var overall: Int? {
            let values = [duration, regularity, awake, timing, satisfaction].compactMap { $0 }
            guard !values.isEmpty else { return nil }
            return values.reduce(0, +) / values.count
        }
    }

    struct PlanStatus: Equatable, Sendable {
        let week: Int
        let totalWeeks: Int
        let finished: Bool
        let repeatedWeeks: Int
        let lastAdherence: Double?
        /// Successful blocks so far; drives focus and bedtime steps.
        let advancedWeeks: Int
        let focus: CoachFocus
    }

    struct WeeklyReport: Equatable, Sendable {
        let averageHours: Double?
        let bedtimeVariationMinutes: Int?
        let adherence: Double?
        let averageEnergy: Double?
        let averageSatisfaction: Double?

        var lines: [String] {
            var out: [String] = []
            if let averageHours {
                out.append(String(format: "Average sleep %.1f h.", averageHours))
            } else {
                out.append("Average sleep: not enough nights yet.")
            }
            if let bedtimeVariationMinutes {
                out.append("Bedtime variation \(bedtimeVariationMinutes) min.")
            }
            if let adherence {
                out.append("Habit checklist \(Int((adherence * 100).rounded()))% done.")
            }
            if let averageEnergy {
                out.append(String(format: "Energy %.1f of 5.", averageEnergy))
            }
            if let averageSatisfaction {
                out.append(String(format: "Satisfaction %.1f of 5.", averageSatisfaction))
            }
            return out
        }
    }

    // MARK: Window and eligibility

    /// First wake day of the 14-day window: today−13.
    static func windowStart(now: Date, calendar: Calendar) -> Date {
        let today = calendar.startOfDay(for: now)
        return calendar.date(byAdding: .day, value: -(windowDays - 1), to: today) ?? today
    }

    /// Completed, non-nap nights, one per wake day, inside the 14-day window.
    /// Accepts detected nights or nights with valid staging. Excludes future,
    /// unfinished and out-of-window sleep.
    static func countedNights(_ nights: [SleepNight], now: Date, calendar: Calendar) -> [SleepNight] {
        let today = calendar.startOfDay(for: now)
        let start = windowStart(now: now, calendar: calendar)
        var best: [Date: SleepNight] = [:]
        for night in nights {
            let day = calendar.startOfDay(for: night.day)
            guard night.start < night.end, night.intervals.allSatisfy({ $0.end > $0.start && $0.end <= now }),
                  calendar.isDate(night.end, inSameDayAs: day),
                  night.duration >= minimumCountedDuration,
                  day >= start,
                  day <= today,
                  isNightlyStart(night.start, calendar) else { continue }
            if let current = best[day], current.duration >= night.duration { continue }
            best[day] = night
        }
        return best.keys.sorted().compactMap { best[$0] }
    }

    static func eligibility(_ nights: [SleepNight], now: Date, calendar: Calendar) -> Eligibility {
        let count = countedNights(nights, now: now, calendar: calendar).count
        return count >= minimumNights ? .eligible(nights: count) : .needMore(have: count, need: minimumNights)
    }

    static func metrics(_ nights: [SleepNight], now: Date, calendar: Calendar) -> [NightMetric] {
        countedNights(nights, now: now, calendar: calendar).map { (night: SleepNight) -> NightMetric in
            var awake: Double?
            if let minutes = night.awakeMinutes, night.duration > 0 {
                awake = min(1, max(0, minutes * 60 / night.end.timeIntervalSince(night.start)))
            }
            return NightMetric(
                day: calendar.startOfDay(for: night.day),
                bedtime: sinceNoon(night.start, calendar),
                wake: sinceNoon(night.end, calendar),
                hours: night.duration / 3600,
                awakeFraction: awake
            )
        }
    }

    // MARK: Profile suggestion

    /// Suggests a profile from duration and regularity. Needs minimumNights.
    static func suggestedProfile(_ metrics: [NightMetric]) -> CoachProfile {
        guard metrics.count >= minimumNights, let hours = mean(metrics.map(\.hours)) else { return .steady }
        let spread = averageSpread(metrics) ?? 0
        if hours < 7 { return .catchUp }
        if hours < 7.5 && spread > 45 { return .catchUp }
        if let bed = median(metrics.map(\.bedtime)), bed > 780 { return .lateSettler }
        if let wake = median(metrics.map(\.wake)), clockMinute(sinceNoon: wake) < 360 { return .earlyRise }
        return .steady
    }

    /// Manual choice when overridden; otherwise the data-driven suggestion.
    static func resolvedProfile(_ survey: CoachSurvey, metrics: [NightMetric]) -> CoachProfile {
        survey.profileOverridden ? survey.profile : suggestedProfile(metrics)
    }

    /// Goal-ordered focuses, then the remaining focuses. Always four distinct.
    static func focusOrder(_ survey: CoachSurvey) -> [CoachFocus] {
        var order: [CoachFocus] = []
        for goal in CoachGoal.allCases where survey.goals.contains(goal) {
            if !order.contains(goal.focus) { order.append(goal.focus) }
        }
        if survey.variableWakeTime && !order.contains(.steadyBedtime) { order.append(.steadyBedtime) }
        for focus in CoachFocus.allCases where !order.contains(focus) { order.append(focus) }
        return order
    }

    // MARK: Targets, anchors and bedtime steps

    /// Long-term target bedtime (minutes since noon) = wake − need − latency.
    static func targetBedtime(_ survey: CoachSurvey, metrics: [NightMetric] = []) -> Double {
        let s = survey.normalized
        let need = resolvedProfile(s, metrics: metrics).needHours
        let wake = sinceNoon(clockMinute: s.wakeMinute)
        return wrap(wake - need * 60 - Double(s.latencyMinutes))
    }

    /// Recommended bedtime for the current week (clock minutes). Starts at the
    /// anchor and moves toward target by at most 15 min per advanced week.
    /// The distant target is never scheduled directly.
    static func recommendedBedtime(survey: CoachSurvey, metrics: [NightMetric],
                                   anchor: Int?, advancedWeeks: Int) -> Int {
        let target = clockMinute(sinceNoon: targetBedtime(survey, metrics: metrics))
        return weeklyBedtime(anchor: anchor ?? target, target: target, advancedWeeks: advancedWeeks)
    }

    static func weeklyBedtime(anchor: Int, target: Int, advancedWeeks: Int) -> Int {
        var current = sinceNoon(clockMinute: anchor)
        let goal = sinceNoon(clockMinute: target)
        for _ in 0..<min(max(0, advancedWeeks), maximumPlanWeeks) {
            var diff = wrap(goal - current)
            if diff > 720 { diff -= 1440 }
            current = wrap(current + min(guidanceStepMinutes, max(-guidanceStepMinutes, diff)))
        }
        return clockMinute(sinceNoon: current)
    }

    /// Anchor = current median bedtime when measured, else the target.
    static func anchorClock(_ survey: CoachSurvey, metrics: [NightMetric]) -> Int {
        if let median = median(metrics.map(\.bedtime)) { return clockMinute(sinceNoon: median) }
        return clockMinute(sinceNoon: targetBedtime(survey, metrics: metrics))
    }

    /// Current median vs target, for display only.
    static func guidance(_ metrics: [NightMetric], survey: CoachSurvey) -> Guidance? {
        guard let current = median(metrics.map(\.bedtime)) else { return nil }
        let target = targetBedtime(survey, metrics: metrics)
        var diff = wrap(target - current)
        if diff > 720 { diff -= 1440 }
        let step = min(guidanceStepMinutes, max(-guidanceStepMinutes, diff))
        return Guidance(
            currentBedtime: clockMinute(sinceNoon: current),
            targetBedtime: clockMinute(sinceNoon: target),
            nextBedtime: clockMinute(sinceNoon: current + step),
            stepMinutes: Int(step.rounded())
        )
    }

    // MARK: Scoring

    static func axes(_ metrics: [NightMetric], survey: CoachSurvey, satisfaction: [Int], energy: [Int]) -> Axes {
        let s = survey.normalized
        let profile = resolvedProfile(s, metrics: metrics)
        var axes = Axes()

        if let meanHours = mean(metrics.map(\.hours)) {
            axes.duration = score(100 - abs(meanHours - profile.needHours) * 40)
        }
        if metrics.count >= minimumNights, let spread = averageSpread(metrics) {
            axes.regularity = score(100 * (1 - spread / (2 * profile.toleranceMinutes)))
        }
        if let awake = mean(metrics.compactMap(\.awakeFraction)) {
            axes.awake = score(100 - awake * 500)
        }
        if let med = median(metrics.map(\.bedtime)) {
            let gap = circularGap(med, targetBedtime(s, metrics: metrics))
            axes.timing = score(100 - gap * 100 / 60)
        }
        if let sat = mean(satisfaction.map { (value: Int) -> Double in Double(value) }) {
            axes.satisfaction = score((sat - 1) * 25)
        }
        if let level = mean(energy.map { (value: Int) -> Double in Double(value) }) {
            axes.energy = score(level * 20)
        }
        return axes
    }

    // MARK: Habits

    /// Exactly `habitsPerDay` habits for a focus, adapted to the survey.
    static func habits(for focus: CoachFocus, survey: CoachSurvey) -> [CoachHabit] {
        let s = survey.normalized
        var excluded: Set<CoachHabit> = []
        if s.alcoholEveningsPerWeek == 0 { excluded.insert(.alcoholLimit) }
        if !s.caffeineAfterNoon { excluded.insert(.caffeineCutoff) }

        var list: [CoachHabit] = []
        for habit in focus.habits where !excluded.contains(habit) && !list.contains(habit) {
            list.append(habit)
        }
        let fallback: [CoachHabit] = [.fixedWake, .windDown, .morningLight, .screensDim, .bedtimeAnchor, .caffeineCutoff, .alcoholLimit]
        for habit in fallback where list.count < habitsPerDay && !excluded.contains(habit) && !list.contains(habit) {
            list.append(habit)
        }
        return Array(list.prefix(habitsPerDay))
    }

    /// Habits for the first focus (week one).
    static func habits(for survey: CoachSurvey) -> [CoachHabit] {
        habits(for: focusOrder(survey).first ?? .sleepLonger, survey: survey)
    }

    // MARK: Plan

    /// Adaptive plan: each completed 7-day block at ≥50% checklist adherence
    /// advances the week and its focus. A low-adherence block repeats (max 8).
    static func planStatus(start: Date?, habitsDone: [Date: Int], now: Date, calendar: Calendar,
                           survey: CoachSurvey? = nil) -> PlanStatus {
        let order = focusOrder(survey ?? CoachSurvey())
        guard let start else {
            return PlanStatus(week: 1, totalWeeks: minimumPlanWeeks, finished: false, repeatedWeeks: 0,
                              lastAdherence: nil, advancedWeeks: 0, focus: order[0])
        }
        let startDay = calendar.startOfDay(for: start)
        let today = calendar.startOfDay(for: now)
        let elapsed = max(0, calendar.dateComponents([.day], from: startDay, to: today).day ?? 0)
        let completed = min(maximumPlanWeeks, elapsed / 7)

        var successes = 0
        var failures = 0
        var processed = 0
        var last: Double?
        while processed < completed && successes < minimumPlanWeeks {
            var total = 0
            for offset in 0..<7 {
                let index = processed * 7 + offset
                if let day = calendar.date(byAdding: .day, value: index, to: startDay) {
                    total += min(habitsPerDay, habitsDone[calendar.startOfDay(for: day)] ?? 0)
                }
            }
            let adherence = Double(total) / Double(7 * habitsPerDay)
            last = adherence
            if adherence >= adherenceThreshold { successes += 1 } else { failures += 1 }
            processed += 1
        }
        let finished = successes >= minimumPlanWeeks || processed >= maximumPlanWeeks
        let totalWeeks = finished ? processed : min(maximumPlanWeeks, minimumPlanWeeks + failures)
        let week = finished ? totalWeeks : min(processed + 1, totalWeeks)
        return PlanStatus(week: week, totalWeeks: totalWeeks, finished: finished,
                          repeatedWeeks: failures, lastAdherence: last,
                          advancedWeeks: successes, focus: order[min(successes, order.count - 1)])
    }

    // MARK: Insights and reports (fixed templates)

    static func insights(_ metrics: [NightMetric], axes: Axes, survey: CoachSurvey) -> [String] {
        let s = survey.normalized
        let profile = resolvedProfile(s, metrics: metrics)
        var out: [String] = []
        guard metrics.count >= minimumNights else {
            return ["Keep logging nights. Insights appear after \(minimumNights) counted nights."]
        }
        if let hours = mean(metrics.map(\.hours)), hours < profile.needHours - 0.5 {
            out.append("Average sleep is under your target. Use this week's bedtime.")
        }
        if let spread = averageSpread(metrics), spread > profile.toleranceMinutes {
            out.append("Bedtimes vary more than your schedule allows. Keep one wake time.")
        }
        if s.latencyMinutes > 20 {
            out.append("Falling asleep takes a while. Keep the wind-down routine.")
        }
        if s.caffeineAfterNoon {
            out.append("Move the caffeine cutoff earlier than noon.")
        }
        if let awake = axes.awake, awake < 50 {
            out.append("Measured awake time is high. Review the room and evening routine.")
        } else if s.interruptions >= 2 {
            out.append("You reported several wake-ups. Try a quieter, darker room.")
        }
        if out.isEmpty {
            out.append("Pattern is steady. Keep the current habits.")
        }
        return Array(out.prefix(3))
    }

    /// Inputs cover the last 7 wake days; `habitsDone` holds one count per day.
    static func weeklyReport(metrics: [NightMetric], habitsDone: [Int], slots: Int,
                             energy: [Int], satisfaction: [Int]) -> WeeklyReport {
        let sd = standardDeviation(metrics.map(\.bedtime)).map { Int($0.rounded()) }
        var adherence: Double?
        if !habitsDone.isEmpty, slots > 0 {
            adherence = Double(habitsDone.reduce(0, +)) / Double(habitsDone.count * slots)
        }
        return WeeklyReport(
            averageHours: mean(metrics.map(\.hours)),
            bedtimeVariationMinutes: sd,
            adherence: adherence,
            averageEnergy: mean(energy.map { (value: Int) -> Double in Double(value) }),
            averageSatisfaction: mean(satisfaction.map { (value: Int) -> Double in Double(value) })
        )
    }

    /// Final report using the baseline score stored at plan start.
    static func finalReport(baselineScore: Int?, end: Axes, status: PlanStatus) -> [String] {
        var out = ["Plan finished after \(status.totalWeeks) week blocks, \(status.advancedWeeks) successful."]
        if let baselineScore, let now = end.overall {
            let change = now - baselineScore
            let direction = change == 0 ? "unchanged" : (change > 0 ? "up \(change)" : "down \(-change)")
            out.append("Sleep score \(baselineScore) at start, \(now) now (\(direction)).")
        } else {
            out.append("Not enough data to compare the sleep score with the start.")
        }
        out.append("Repeated low-adherence blocks: \(status.repeatedWeeks).")
        return out
    }

    // MARK: Time helpers

    nonisolated static func sinceNoon(_ date: Date, _ calendar: Calendar) -> Double {
        let c = calendar.dateComponents([.hour, .minute], from: date)
        return wrap(Double((c.hour ?? 0) * 60 + (c.minute ?? 0)) - 720)
    }

    nonisolated static func sinceNoon(clockMinute minute: Int) -> Double {
        wrap(Double(minute) - 720)
    }

    nonisolated static func clockMinute(sinceNoon value: Double) -> Int {
        Int(wrap(value + 720).rounded()) % 1440
    }

    nonisolated static func wrap(_ value: Double) -> Double {
        let r = value.truncatingRemainder(dividingBy: 1440)
        return r < 0 ? r + 1440 : r
    }

    nonisolated static func circularGap(_ a: Double, _ b: Double) -> Double {
        var d = wrap(a - b)
        if d > 720 { d = 1440 - d }
        return d
    }

    static func isNightlyStart(_ start: Date, _ calendar: Calendar) -> Bool {
        let hour = calendar.component(.hour, from: start)
        return hour >= 18 || hour <= 10
    }

    // MARK: Statistics

    static func averageSpread(_ metrics: [NightMetric]) -> Double? {
        guard let bed = standardDeviation(metrics.map(\.bedtime)),
              let wake = standardDeviation(metrics.map(\.wake)) else { return nil }
        return (bed + wake) / 2
    }

    static func mean(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }

    static func standardDeviation(_ values: [Double]) -> Double? {
        guard values.count >= 2, let m = mean(values) else { return nil }
        let variance = values.reduce(0) { $0 + pow($1 - m, 2) } / Double(values.count)
        return sqrt(variance)
    }

    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }

    static func score(_ value: Double) -> Int {
        Int(min(100, max(0, value)).rounded())
    }
}
