import Foundation

/// Where a night's asleep time came from. Mixed nights carry stages only for their measured periods.
enum SleepSourceKind: Equatable {
    case measured, detected, mixed
}

/// One measured stage period inside a night.
struct SleepStageSpan: Equatable {
    let stage: HistorySleepStage
    let interval: DateInterval
}

/// One main sleep period for a wake day, built only from this app's own
/// HealthKit samples. Shared by the dashboard, the coach and export.
struct SleepNight: Identifiable {
    /// Local start of the wake day.
    let day: Date
    /// Sorted, non-overlapping union of asleep spans (staged and detected).
    let intervals: [DateInterval]
    /// Heart-rate samples inside asleep spans (half-open `[start, end)`), oldest first.
    let heart: [HistorySample]
    /// Merged measured awake minutes inside the night; nil when no awake sample exists.
    let awakeMinutes: Double?
    /// True when every asleep span is watch-detected (no stages).
    let detected: Bool
    /// Measured stage periods only. Empty for detected-only nights.
    let stages: [SleepStageSpan]
    let sourceKind: SleepSourceKind

    /// Keeps the original five-argument initializer working for tests and the coach.
    init(day: Date, intervals: [DateInterval], heart: [HistorySample] = [], awakeMinutes: Double? = nil,
         detected: Bool = false, stages: [SleepStageSpan] = [], sourceKind: SleepSourceKind? = nil) {
        self.day = day
        self.intervals = intervals
        self.heart = heart
        self.awakeMinutes = awakeMinutes
        self.detected = detected
        self.stages = stages
        self.sourceKind = sourceKind ?? (detected ? .detected : .measured)
    }

    var id: Date { day }
    var start: Date { intervals.first?.start ?? day }
    var end: Date { intervals.last?.end ?? day }
    /// Total asleep time (union of `intervals`, so overlaps are not double counted).
    var duration: TimeInterval { SleepNight.total(intervals) }

    func nearestHeart(to time: Date) -> HistorySample? {
        guard let asleep = intervals.first(where: { $0.start <= time && time < $0.end }) else { return nil }
        return heart.lazy.filter {
            asleep.start <= $0.start && $0.start < asleep.end && abs($0.start.timeIntervalSince(time)) <= 600
        }.min { abs($0.start.timeIntervalSince(time)) < abs($1.start.timeIntervalSince(time)) }
    }

    /// Shorter asleep totals are treated as naps and excluded.
    static let minimumDuration: TimeInterval = 3 * 3600
    /// Spans separated by at most this gap belong to one night.
    static let mergeGap: TimeInterval = 120 * 60

    /// Apply measured awake periods before grouping. Deduplicate here, before
    /// splitting, since all pieces of a detected interval share its sync ID.
    static func asleepSamples(_ samples: [HistorySample], nonce: UInt32) -> [HistorySample] {
        var seen = Set<String>()
        let spans = samples
            .filter { $0.metric == .sleep && $0.start < $0.end
                && HistorySummary.matches($0.syncID, nonce: nonce, metric: .sleep)
                && seen.insert($0.syncID).inserted }
            .sorted { $0.start < $1.start }
        guard spans.contains(where: \.detected) else { return spans }
        let awake = merge(samples.compactMap { sample in
            guard sample.metric == .awake, sample.end > sample.start,
                  HistorySummary.matches(sample.syncID, nonce: nonce, metric: .awake) else { return nil }
            return DateInterval(start: sample.start, end: sample.end)
        })
        guard !awake.isEmpty else { return spans }
        var result: [HistorySample] = []
        var index = 0
        for span in spans {
            guard span.detected else { result.append(span); continue }
            var start = span.start
            func append(until end: Date) {
                guard start < end else { return }
                result.append(HistorySample(syncID: span.syncID, metric: .sleep, start: start,
                                            end: end, value: 0, detected: true))
            }
            while index < awake.count && awake[index].end <= start { index += 1 }
            for gap in awake[index...] {
                if gap.start >= span.end { break }
                append(until: gap.start)
                start = max(start, gap.end)
            }
            append(until: span.end)
        }
        return result.sorted { $0.start < $1.start }
    }

    /// Group by local wake day. Absolute durations account for changes in UTC offset.
    static func build(samples: [HistorySample], nonce: UInt32, calendar: Calendar) -> [SleepNight] {
        let spans = asleepSamples(samples, nonce: nonce)
        guard !spans.isEmpty else { return [] }
        let heartSamples = samples
            .filter { $0.metric == .heartRate && $0.value.isFinite && $0.value > 0
                && HistorySummary.matches($0.syncID, nonce: nonce, metric: .heartRate) }
            .sorted { $0.start < $1.start }
        let awakeSpans = samples.filter { $0.metric == .awake && $0.start < $0.end
            && HistorySummary.matches($0.syncID, nonce: nonce, metric: .awake) }

        // Cluster spans separated by at most mergeGap.
        var clusters: [[HistorySample]] = []
        var clusterEnd = Date.distantPast
        for span in spans {
            if clusters.isEmpty || span.start.timeIntervalSince(clusterEnd) > mergeGap {
                clusters.append([span])
            } else {
                clusters[clusters.count - 1].append(span)
            }
            clusterEnd = max(clusterEnd, span.end)
        }

        var best: [Date: SleepNight] = [:]
        for cluster in clusters {
            let union = merge(cluster.map { DateInterval(start: $0.start, end: $0.end) })
            guard let first = union.first, let last = union.last else { continue }
            let asleep = total(union)
            guard asleep >= minimumDuration else { continue }

            let day = calendar.startOfDay(for: last.end)
            let window = DateInterval(start: first.start, end: last.end)
            let heart = heartSamples.filter { sample in
                union.contains { $0.start <= sample.start && sample.start < $0.end }
            }
            let clippedAwake = awakeSpans.compactMap { sample -> DateInterval? in
                let start = max(sample.start, window.start)
                let end = min(sample.end, window.end)
                return start < end ? DateInterval(start: start, end: end) : nil
            }
            let awake: Double? = clippedAwake.isEmpty ? nil : total(merge(clippedAwake)) / 60

            let stages = HistorySleepStage.allCases.flatMap { stage in
                merge(cluster.filter { $0.stage == stage }.map {
                    DateInterval(start: $0.start, end: $0.end)
                }).map { SleepStageSpan(stage: stage, interval: $0) }
            }.sorted { $0.interval.start < $1.interval.start }
            let hasStaged = cluster.contains { $0.stage != nil }
            let hasDetected = cluster.contains { $0.detected }
            let kind: SleepSourceKind = hasStaged && hasDetected ? .mixed : (hasDetected ? .detected : .measured)

            let night = SleepNight(
                day: day,
                intervals: union,
                heart: heart,
                awakeMinutes: awake,
                detected: kind == .detected,
                stages: stages,
                sourceKind: kind
            )
            if let existing = best[day], existing.duration >= asleep { continue }
            best[day] = night
        }
        return best.values.sorted { $0.day < $1.day }
    }

    /// Merges overlapping or touching intervals into a sorted union.
    static func merge(_ intervals: [DateInterval]) -> [DateInterval] {
        var output: [DateInterval] = []
        for interval in intervals.sorted(by: { $0.start < $1.start }) {
            if let last = output.last, interval.start <= last.end {
                output[output.count - 1] = DateInterval(start: last.start, end: max(last.end, interval.end))
            } else {
                output.append(interval)
            }
        }
        return output
    }

    static func total(_ intervals: [DateInterval]) -> TimeInterval {
        intervals.reduce(0) { $0 + $1.duration }
    }
}

extension HistorySnapshot {
    struct Bundle {
        let snapshot: HistorySnapshot
        /// Nights whose wake day falls in the last 31 days, oldest first.
        let nights: [SleepNight]
    }

    /// One bounded read serves the period snapshot and nights: the selected range
    /// for totals and workouts, plus 31 days of sleep and heart rate. Heart rate is
    /// never read for longer than that window.
    static func loadBundle(nonce: UInt32, range: HistoryRange, now: Date = Date(),
                           calendar: Calendar = .current) async throws -> Bundle {
        let rangeInterval = range.interval(ending: now, calendar: calendar)
        let nightsStart = calendar.date(byAdding: .day, value: -31, to: calendar.startOfDay(for: now)) ?? now
        let fetchInterval = DateInterval(start: min(rangeInterval.start, nightsStart), end: now)
        let heartWindow = DateInterval(start: nightsStart, end: now)
        let result = try await HealthHistoryReader().load(nonce: nonce, interval: fetchInterval, heartSeries: heartWindow)
        try Task.checkCancellation()
        let snapshot = make(result: result, nonce: nonce, range: range, now: now, calendar: calendar)
        let firstWakeDay = calendar.date(byAdding: .day, value: 1, to: nightsStart) ?? nightsStart
        let nights = SleepNight.build(samples: result.samples.filter { $0.end >= nightsStart && $0.end <= now },
                                      nonce: nonce, calendar: calendar)
            .filter { $0.day >= firstWakeDay }
        return Bundle(snapshot: snapshot, nights: nights)
    }
}
