import Foundation

enum HistoryMetric: String, CaseIterable {
    case steps, flights, meters, sleep, heartRate, workouts, awake

    var label: String {
        switch self {
        case .steps: return "Steps"
        case .flights: return "Flights climbed"
        case .meters: return "Passive distance"
        case .sleep: return "Sleep"
        case .heartRate: return "Heart rate"
        case .workouts: return "Workouts"
        case .awake: return "Awake time"
        }
    }
}

/// Measured sleep stage (HealthKit asleepCore / asleepDeep / asleepREM).
/// Watch-detected sleep (asleepUnspecified) carries no stage.
enum HistorySleepStage: String, CaseIterable {
    case light, deep, rem

    var label: String {
        switch self {
        case .light: return "Light"
        case .deep: return "Deep"
        case .rem: return "REM"
        }
    }
}

struct HistorySample {
    let syncID: String
    let metric: HistoryMetric
    let start: Date
    let end: Date
    let value: Double
    /// True for watch-detected sleep (asleepUnspecified). Only meaningful for `.sleep`.
    var detected: Bool = false
    /// Measured stage for `.sleep` samples; nil for detected or non-sleep samples.
    var stage: HistorySleepStage? = nil
}

struct HistoryWorkout: Identifiable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let duration: TimeInterval
    let activeKcal: Double?
    let meters: Double?
}

struct HistoryResult {
    var samples: [HistorySample] = []
    var workouts: [HistoryWorkout] = []
    var unavailable: Set<HistoryMetric> = []
}

struct HistoryBucket: Identifiable {
    let date: Date
    var value: Double?
    var id: Date { date }
}

enum HistorySummary {
    /// Accept precisely the forms created by HealthKitWriter. In particular,
    /// workout distance is a separate sample and cannot augment passive distance.
    static func matches(_ syncID: String, nonce: UInt32, metric: HistoryMetric) -> Bool {
        let prefix = "watch-bridge-\(nonce)-"
        guard syncID.hasPrefix(prefix) else { return false }
        let fields = syncID.dropFirst(prefix.count).split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard let first = fields.first, let id = Int64(first), id > 0,
              String(id) == first else { return false }
        if fields.count == 1 { return true }
        guard metric == .heartRate, fields[1].hasPrefix("hr"),
              let index = UInt(fields[1].dropFirst(2)) else { return false }
        return fields[1] == "hr\(index)"
    }

    /// A count belongs to the local day on which the source interval began.
    /// Sleep uses elapsed time and is split at actual calendar boundaries.
    static func buckets(_ samples: [HistorySample], nonce: UInt32, metric: HistoryMetric,
                        interval: DateInterval, calendar: Calendar, monthly: Bool = false) -> [HistoryBucket] {
        let unit: Calendar.Component = monthly ? .month : .day
        guard interval.duration > 0, var date = calendar.dateInterval(of: unit, for: interval.start)?.start else { return [] }
        var result: [HistoryBucket] = []
        var indices: [Date: Int] = [:]
        while date < interval.end {
            indices[date] = result.count
            result.append(HistoryBucket(date: date))
            guard let next = calendar.dateInterval(of: unit, for: date)?.end, next > date else { break }
            date = next
        }

        var seen = Set<String>()
        var sleep: [DateInterval] = []
        var latest: [Int: Date] = [:]
        let source = metric == .sleep ? SleepNight.asleepSamples(samples, nonce: nonce) : samples
        for sample in source where sample.metric == metric {
            guard sample.value.isFinite, sample.value >= 0, sample.start <= sample.end,
                  sample.start < interval.end, sample.end >= interval.start,
                  matches(sample.syncID, nonce: nonce, metric: metric) else { continue }
            if metric == .sleep {
                let start = max(interval.start, sample.start), end = min(interval.end, sample.end)
                guard start < end else { continue }
                sleep.append(DateInterval(start: start, end: end))
                continue
            }
            guard sample.start >= interval.start,
                  let key = calendar.dateInterval(of: unit, for: sample.start)?.start,
                  let i = indices[key], seen.insert(sample.syncID).inserted else { continue }
            if metric == .heartRate {
                guard sample.value > 0, sample.start > (latest[i] ?? .distantPast) else { continue }
                latest[i] = sample.start
                result[i].value = sample.value
            } else {
                result[i].value = (result[i].value ?? 0) + sample.value
            }
        }

        // Overlapping asleep stages contribute only their union. Do not fill gaps.
        var coveredUntil = interval.start
        for span in sleep.sorted(by: { $0.start < $1.start }) {
            var cursor = max(coveredUntil, span.start)
            while cursor < span.end, let period = calendar.dateInterval(of: unit, for: cursor),
                  let i = indices[period.start] {
                let end = min(period.end, span.end)
                guard end > cursor else { break }
                result[i].value = (result[i].value ?? 0) + end.timeIntervalSince(cursor) / 3600
                cursor = end
            }
            coveredUntil = max(coveredUntil, span.end)
        }
        return result
    }
}

enum HistoryRange: String, CaseIterable {
    case week = "7 days", month = "30 days", year = "12 months"

    func interval(ending now: Date, calendar: Calendar) -> DateInterval {
        let unit: Calendar.Component = self == .year ? .month : .day
        let current = calendar.dateInterval(of: unit, for: now)?.start ?? now
        let offset = self == .week ? -6 : self == .month ? -29 : -11
        let start = calendar.date(byAdding: unit, value: offset, to: current) ?? current
        return DateInterval(start: calendar.dateInterval(of: unit, for: start)?.start ?? start, end: now)
    }
}

/// Aggregate away raw samples off the main actor before publishing view state.
struct HistorySnapshot {
    let range: HistoryRange
    let interval: DateInterval
    let today: [HistoryMetric: Double]
    let trends: [HistoryMetric: [HistoryBucket]]
    /// Most recent heart-rate sample within the last 24 hours.
    let latestHeartRate: HistorySample?
    let heartByDay: [HistoryBucket]
    let workouts: [HistoryWorkout]
    let unavailable: Set<HistoryMetric>
    static let chartMetrics: [HistoryMetric] = [.steps, .flights, .meters, .sleep]

    /// Builds period totals from one already-loaded result. No additional reads.
    static func make(result: HistoryResult, nonce: UInt32, range: HistoryRange,
                     now: Date, calendar: Calendar) -> HistorySnapshot {
        let interval = range.interval(ending: now, calendar: calendar)
        let day = DateInterval(start: calendar.startOfDay(for: now), end: now)
        var today: [HistoryMetric: Double] = [:]
        var trends: [HistoryMetric: [HistoryBucket]] = [:]
        for metric in chartMetrics {
            trends[metric] = HistorySummary.buckets(result.samples, nonce: nonce, metric: metric,
                                                    interval: interval, calendar: calendar, monthly: range == .year)
            // Weekly and monthly charts already contain today's local-day bucket.
            if range == .year {
                today[metric] = HistorySummary.buckets(result.samples, nonce: nonce, metric: metric,
                                                       interval: day, calendar: calendar).first?.value
            } else if let last = trends[metric]?.last, last.date == day.start {
                today[metric] = last.value
            }
        }
        let recentCutoff = now.addingTimeInterval(-24 * 60 * 60)
        let latest = result.samples
            .filter { $0.metric == .heartRate && $0.start >= recentCutoff && $0.start <= now &&
                $0.value.isFinite && $0.value > 0 && HistorySummary.matches($0.syncID, nonce: nonce, metric: .heartRate) }
            .max { $0.start < $1.start }
        return HistorySnapshot(
            range: range,
            interval: interval,
            today: today,
            trends: trends,
            latestHeartRate: latest,
            heartByDay: HistorySummary.buckets(result.samples, nonce: nonce, metric: .heartRate,
                interval: HistoryRange.month.interval(ending: now, calendar: calendar), calendar: calendar),
            workouts: result.workouts.filter { $0.start >= interval.start && $0.start < interval.end &&
                HistorySummary.matches($0.id, nonce: nonce, metric: .workouts) },
            unavailable: result.unavailable
        )
    }

    static func load(nonce: UInt32, range: HistoryRange, now: Date = Date(),
                     calendar: Calendar = .current) async throws -> HistorySnapshot {
        try await loadBundle(nonce: nonce, range: range, now: now, calendar: calendar).snapshot
    }
}
