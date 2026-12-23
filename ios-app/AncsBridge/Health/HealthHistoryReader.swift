import Foundation
import HealthKit

/// Reads this app's own HealthKit samples for the history view.
///
/// Only objects written by this app are considered (HKSource.default()), so no
/// additional read authorization prompt is needed. Every query is bounded by the
/// requested interval. The default heart-rate query covers the last 24 h.
/// Per-metric failures are isolated and reported as `unavailable` without raw
/// error details.
final class HealthHistoryReader {

    /// Heart-rate lookback, measured back from the interval end.
    static let heartRateLookback: TimeInterval = 24 * 60 * 60

    struct Page {
        let samples: [HKSample]
        var deleted: [UUID] = []
        var next: HKQueryAnchor?
    }
    typealias ReadPage = (HKSampleType, DateInterval, HKQueryAnchor?) async throws -> Page
    private let readPage: ReadPage
    private let available: Bool

    init(store: HKHealthStore = HKHealthStore()) {
        available = HKHealthStore.isHealthDataAvailable()
        readPage = { type, interval, anchor in
            let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                HKQuery.predicateForObjects(from: HKSource.default()),
                HKQuery.predicateForSamples(withStart: interval.start, end: interval.end, options: [])
            ])
            let pageSize = 1000
            let query = HKAnchoredObjectQueryDescriptor<HKSample>(
                predicates: [.sample(type: type, predicate: predicate)], anchor: anchor, limit: pageSize)
            let page = try await query.result(for: store)
            let more = page.addedSamples.count + page.deletedObjects.count >= pageSize
            return Page(samples: page.addedSamples, deleted: page.deletedObjects.map(\.uuid),
                        next: more ? page.newAnchor : nil)
        }
    }

    init(available: Bool, readPage: @escaping ReadPage) {
        self.available = available
        self.readPage = readPage
    }

    /// Loads history for `interval`, keeping only sync IDs that belong to
    /// `nonce` (see `HistorySummary.matches`). Throws only on cancellation.
    func load(nonce: UInt32, interval: DateInterval, includeHeartSeries: Bool = false) async throws -> HistoryResult {
        try await load(nonce: nonce, interval: interval, heartSeries: includeHeartSeries ? interval : nil)
    }

    /// `heartSeries`: every heart sample inside that window (oldest first, bounded by the caller).
    /// nil fetches only the latest 24 h of heart rate.
    func load(nonce: UInt32, interval: DateInterval, heartSeries: DateInterval?) async throws -> HistoryResult {
        var result = HistoryResult()
        guard available else {
            result.unavailable = Set(HistoryMetric.allCases)
            return result
        }

        for metric in HistoryMetric.allCases {
            try Task.checkCancellation()
            do {
                switch metric {
                case .steps, .flights, .meters:
                    result.samples += try await quantitySamples(metric, nonce: nonce, interval: interval)
                case .sleep:
                    // Staged, detected and awake samples share one bounded query.
                    result.samples += try await sleepSamples(nonce: nonce, interval: interval)
                case .awake:
                    break
                case .heartRate:
                    if let window = heartSeries {
                        result.samples += try await heartSamples(nonce: nonce, window: window)
                    } else if let latest = try await latestHeartRate(nonce: nonce, interval: interval) {
                        result.samples.append(latest)
                    }
                case .workouts:
                    result.workouts = try await workouts(nonce: nonce, interval: interval)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if Task.isCancelled { throw CancellationError() }
                result.unavailable.insert(metric)
                if metric == .sleep { result.unavailable.insert(.awake) }
            }
        }
        try Task.checkCancellation()
        return result
    }

    // MARK: - Metric readers

    private func quantitySamples(_ metric: HistoryMetric, nonce: UInt32,
                                 interval: DateInterval) async throws -> [HistorySample] {
        let type: HKQuantityType
        let unit: HKUnit
        switch metric {
        case .steps: type = HKQuantityType(.stepCount); unit = .count()
        case .flights: type = HKQuantityType(.flightsClimbed); unit = .count()
        case .meters: type = HKQuantityType(.distanceWalkingRunning); unit = .meter()
        default: return []
        }
        let raw = try await fetch(type, interval: interval, nonce: nonce, metric: metric)
        return raw.compactMap { sample -> HistorySample? in
            guard let quantity = sample as? HKQuantitySample,
                  let syncID = Self.syncID(of: quantity) else { return nil }
            return HistorySample(
                syncID: syncID,
                metric: metric,
                start: quantity.startDate,
                end: quantity.endDate,
                value: quantity.quantity.doubleValue(for: unit)
            )
        }
    }

    private func sleepSamples(nonce: UInt32, interval: DateInterval) async throws -> [HistorySample] {
        let raw = try await fetch(HKCategoryType(.sleepAnalysis), interval: interval, nonce: nonce, metric: .sleep)
        return raw.compactMap { sample -> HistorySample? in
            guard let category = sample as? HKCategorySample,
                  let syncID = Self.syncID(of: category),
                  let stage = HKCategoryValueSleepAnalysis(rawValue: category.value) else { return nil }
            let metric: HistoryMetric
            var detected = false
            let sleepStage = Self.measuredStage(stage.rawValue)
            switch stage {
            case .asleepUnspecified: metric = .sleep; detected = true
            case .awake: metric = .awake
            default:
                guard sleepStage != nil else { return nil }
                metric = .sleep
            }
            return HistorySample(
                syncID: syncID,
                metric: metric,
                start: category.startDate,
                end: category.endDate,
                value: 0,
                detected: detected,
                stage: sleepStage
            )
        }
    }

    /// Every bounded heart-rate sample in `window`, oldest first (sleep curves, bounded to 31 days).
    private func heartSamples(nonce: UInt32, window: DateInterval) async throws -> [HistorySample] {
        let raw = try await fetch(HKQuantityType(.heartRate), interval: window, nonce: nonce, metric: .heartRate)
        let bpmUnit = HKUnit.count().unitDivided(by: .minute())
        return raw.compactMap { sample -> HistorySample? in
            guard let quantity = sample as? HKQuantitySample,
                  (window.start..<window.end).contains(quantity.startDate),
                  let syncID = Self.syncID(of: quantity) else { return nil }
            let bpm = quantity.quantity.doubleValue(for: bpmUnit)
            guard bpm.isFinite, bpm > 0 else { return nil }
            return HistorySample(syncID: syncID, metric: .heartRate, start: quantity.startDate,
                                 end: quantity.endDate, value: bpm)
        }.sorted { $0.start < $1.start }
    }

    /// Only the last 24 h of the interval are queried; the newest matching
    /// measurement (including workout heart rate) is returned.
    private func latestHeartRate(nonce: UInt32, interval: DateInterval) async throws -> HistorySample? {
        let windowStart = max(interval.start, interval.end.addingTimeInterval(-Self.heartRateLookback))
        guard windowStart < interval.end else { return nil }
        let window = DateInterval(start: windowStart, end: interval.end)
        let raw = try await fetch(HKQuantityType(.heartRate), interval: window, nonce: nonce, metric: .heartRate)
        let bpmUnit = HKUnit.count().unitDivided(by: .minute())
        var latest: HistorySample?
        for sample in raw {
            guard let quantity = sample as? HKQuantitySample,
                  (window.start..<window.end).contains(quantity.startDate),
                  quantity.startDate > (latest?.start ?? .distantPast),
                  let syncID = Self.syncID(of: quantity) else { continue }
            let bpm = quantity.quantity.doubleValue(for: bpmUnit)
            guard bpm.isFinite, bpm > 0 else { continue }
            latest = HistorySample(
                syncID: syncID,
                metric: .heartRate,
                start: quantity.startDate,
                end: quantity.endDate,
                value: bpm
            )
        }
        return latest
    }

    private func workouts(nonce: UInt32, interval: DateInterval) async throws -> [HistoryWorkout] {
        let raw = try await fetch(HKObjectType.workoutType(), interval: interval, nonce: nonce, metric: .workouts)
        var output: [HistoryWorkout] = []
        var seen = Set<String>()
        for sample in raw {
            guard let workout = sample as? HKWorkout,
                  workout.startDate >= interval.start, workout.startDate < interval.end,
                  let syncID = Self.syncID(of: workout),
                  seen.insert(syncID).inserted else { continue }
            output.append(HistoryWorkout(
                id: syncID,
                title: Self.title(for: workout.workoutActivityType),
                start: workout.startDate,
                end: workout.endDate,
                duration: workout.duration,
                activeKcal: Self.activeKcal(of: workout),
                meters: Self.distanceMeters(of: workout)
            ))
        }
        return output.sorted { $0.start > $1.start }
    }

    // MARK: - Query helper

    private func fetch(_ type: HKSampleType, interval: DateInterval,
                       nonce: UInt32, metric: HistoryMetric) async throws -> [HKSample] {
        // The writer embeds the installation in a composite sync ID. Filter
        // each bounded page before retaining samples, without a broad read grant.
        var matches: [UUID: HKSample] = [:]
        var anchor: HKQueryAnchor?
        while true {
            try Task.checkCancellation()
            let page = try await readPage(type, interval, anchor)
            try Task.checkCancellation()
            for sample in page.samples {
                guard let id = Self.syncID(of: sample), HistorySummary.matches(id, nonce: nonce, metric: metric) else { continue }
                matches[sample.uuid] = sample
            }
            for deleted in page.deleted { matches[deleted] = nil }
            guard let next = page.next else { break }
            anchor = next
        }
        return Array(matches.values)
    }

    // MARK: - Mapping helpers

    private static func syncID(of sample: HKSample) -> String? {
        sample.metadata?[HKMetadataKeySyncIdentifier] as? String
    }

    static func measuredStage(_ value: Int) -> HistorySleepStage? {
        guard let stage = HKCategoryValueSleepAnalysis(rawValue: value) else { return nil }
        switch stage {
        case .asleepCore: return .light
        case .asleepDeep: return .deep
        case .asleepREM: return .rem
        default: return nil
        }
    }

    /// Active energy from the workout's statistics. Nil when none was saved.
    private static func activeKcal(of workout: HKWorkout) -> Double? {
        workout.statistics(for: HKQuantityType(.activeEnergyBurned))?
            .sumQuantity()?
            .doubleValue(for: .kilocalorie())
    }

    /// Distance from the workout's statistics, using the type matching its
    /// activity. Nil when no distance was saved (no estimation).
    private static func distanceMeters(of workout: HKWorkout) -> Double? {
        guard let type = distanceType(for: workout.workoutActivityType) else { return nil }
        return workout.statistics(for: type)?
            .sumQuantity()?
            .doubleValue(for: .meter())
    }

    private static func distanceType(for activity: HKWorkoutActivityType) -> HKQuantityType? {
        switch activity {
        case .running, .walking, .hiking: return HKQuantityType(.distanceWalkingRunning)
        case .cycling: return HKQuantityType(.distanceCycling)
        case .swimming: return HKQuantityType(.distanceSwimming)
        default: return nil
        }
    }

    private static func title(for activity: HKWorkoutActivityType) -> String {
        switch activity {
        case .running: return "Running"
        case .walking: return "Walking"
        case .cycling: return "Cycling"
        case .swimming: return "Swimming"
        case .traditionalStrengthTraining: return "Strength training"
        case .yoga: return "Yoga"
        case .hiking: return "Hiking"
        case .elliptical: return "Elliptical"
        case .rowing: return "Rowing"
        case .highIntensityIntervalTraining: return "HIIT"
        case .dance: return "Dance"
        case .boxing: return "Boxing"
        case .pilates: return "Pilates"
        case .gymnastics: return "Gymnastics"
        case .golf: return "Golf"
        case .tennis: return "Tennis"
        case .basketball: return "Basketball"
        case .soccer: return "Soccer"
        case .rugby: return "Rugby"
        case .cricket: return "Cricket"
        case .downhillSkiing: return "Downhill skiing"
        case .snowboarding: return "Snowboarding"
        case .skatingSports: return "Skating"
        case .climbing: return "Climbing"
        default: return "Workout"
        }
    }
}
