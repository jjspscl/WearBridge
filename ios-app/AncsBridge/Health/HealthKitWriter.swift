import Foundation
import HealthKit
import CoreLocation
import os.log

private enum WorkoutWriteError: Error {
    case noWorkout
    case writePermissionMissing
}

/// Per-metric HealthKit write permission. Each metric is checked on its own so
/// a denied metric never blocks records of an allowed one.
enum HealthMetric: CaseIterable {
    case heartRate
    case steps
    case floors
    case distanceWalkingRunning
    case distanceCycling
    case distanceSwimming
    case sleep
    case workout
    case workoutRoute
    case activeEnergy

    var sampleType: HKSampleType {
        switch self {
        case .heartRate: return HKQuantityType(.heartRate)
        case .steps: return HKQuantityType(.stepCount)
        case .floors: return HKQuantityType(.flightsClimbed)
        case .distanceWalkingRunning: return HKQuantityType(.distanceWalkingRunning)
        case .distanceCycling: return HKQuantityType(.distanceCycling)
        case .distanceSwimming: return HKQuantityType(.distanceSwimming)
        case .sleep: return HKCategoryType(.sleepAnalysis)
        case .workout: return HKObjectType.workoutType()
        case .workoutRoute: return HKSeriesType.workoutRoute()
        case .activeEnergy: return HKQuantityType(.activeEnergyBurned)
        }
    }

    var label: String {
        switch self {
        case .heartRate: return "Heart rate"
        case .steps: return "Steps"
        case .floors: return "Flights climbed"
        case .distanceWalkingRunning: return "Walking/running distance"
        case .distanceCycling: return "Cycling distance"
        case .distanceSwimming: return "Swimming distance"
        case .sleep: return "Sleep"
        case .workout: return "Workouts"
        case .workoutRoute: return "Workout routes"
        case .activeEnergy: return "Active energy"
        }
    }
}

/// Maps decoded health records to HealthKit objects and saves them.
///
/// Every object carries HKMetadataKeySyncIdentifier ("watch-bridge-<nonce>-<recordId>"
/// plus a subsample suffix where one record yields several samples) and
/// HKMetadataKeySyncVersion. Dedupe is enforced by AckedRecordsStore before
/// writes; the sync identifier is a second guard against re-imports.
///
/// Methods are non-final so tests can subclass and override authorization and
/// write calls.
class HealthKitWriter {

    private let logger = Logger(subsystem: "com.wearos.ancsbridge", category: "HealthKitWriter")
    private let store = HKHealthStore()

    var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    // MARK: - Authorization

    /// Requests write access for every metric. Completion receives true when at
    /// least one metric is writable; per-metric status comes from isAuthorized.
    func requestAuthorization(_ completion: @escaping (Bool) -> Void) {
        guard isAvailable else {
            logger.error("HealthKit not available on this device")
            completion(false)
            return
        }
        let types = Set(HealthMetric.allCases.map { $0.sampleType })
        store.requestAuthorization(toShare: types, read: nil) { _, error in
            if let error = error {
                self.logger.error("HealthKit authorization error: \((error as NSError).code)")
            }
            completion(HealthMetric.allCases.contains { self.isAuthorized($0) })
        }
    }

    /// Per-metric write permission. Overridable for tests.
    func isAuthorized(_ metric: HealthMetric) -> Bool {
        store.authorizationStatus(for: metric.sampleType) == .sharingAuthorized
    }

    // MARK: - Simple samples

    func writeHeartRate(bpm: UInt16, startMs: Int64, recordId: Int64, nonce: UInt32,
                        completion: @escaping (Bool) -> Void) {
        let date = HealthKitWriter.date(ms: startMs)
        let sample = HKQuantitySample(
            type: HKQuantityType(.heartRate),
            quantity: HKQuantity(unit: .count().unitDivided(by: .minute()), doubleValue: Double(bpm)),
            start: date,
            end: date,
            device: HealthKitWriter.watchDevice,
            metadata: HealthKitWriter.metadata(for: recordId, nonce: nonce)
        )
        save(sample, completion: completion)
    }

    func writeSteps(count: UInt32, startMs: Int64, endMs: Int64, recordId: Int64, nonce: UInt32,
                    completion: @escaping (Bool) -> Void) {
        let sample = HKQuantitySample(
            type: HKQuantityType(.stepCount),
            quantity: HKQuantity(unit: .count(), doubleValue: Double(count)),
            start: HealthKitWriter.date(ms: startMs),
            end: HealthKitWriter.date(ms: endMs),
            device: HealthKitWriter.watchDevice,
            metadata: HealthKitWriter.metadata(for: recordId, nonce: nonce)
        )
        save(sample, completion: completion)
    }

    func writeFloors(count: UInt32, startMs: Int64, endMs: Int64, recordId: Int64, nonce: UInt32,
                     completion: @escaping (Bool) -> Void) {
        // Flights are whole counts; never scaled.
        let sample = HKQuantitySample(
            type: HKQuantityType(.flightsClimbed),
            quantity: HKQuantity(unit: .count(), doubleValue: Double(count)),
            start: HealthKitWriter.date(ms: startMs),
            end: HealthKitWriter.date(ms: endMs),
            device: HealthKitWriter.watchDevice,
            metadata: HealthKitWriter.metadata(for: recordId, nonce: nonce)
        )
        save(sample, completion: completion)
    }

    /// Watch sends centimetres; HealthKit stores metres.
    func writeDistanceCm(count: UInt32, startMs: Int64, endMs: Int64, recordId: Int64, nonce: UInt32,
                         completion: @escaping (Bool) -> Void) {
        let sample = HKQuantitySample(
            type: HKQuantityType(.distanceWalkingRunning),
            quantity: HKQuantity(unit: .meter(), doubleValue: HealthKitWriter.meters(fromCentimeters: count)),
            start: HealthKitWriter.date(ms: startMs),
            end: HealthKitWriter.date(ms: endMs),
            device: HealthKitWriter.watchDevice,
            metadata: HealthKitWriter.metadata(for: recordId, nonce: nonce)
        )
        save(sample, completion: completion)
    }

    func writeSleep(stage: UInt8, startMs: Int64, endMs: Int64, recordId: Int64, nonce: UInt32,
                    completion: @escaping (Bool) -> Void) {
        guard let value = HealthKitWriter.sleepValue(for: stage) else {
            logger.warning("Unknown sleep stage; sample skipped")
            completion(false)
            return
        }
        let sample = HKCategorySample(
            type: HKCategoryType(.sleepAnalysis),
            value: Int(value.rawValue),
            start: HealthKitWriter.date(ms: startMs),
            end: HealthKitWriter.date(ms: endMs),
            device: HealthKitWriter.watchDevice,
            metadata: HealthKitWriter.metadata(for: recordId, nonce: nonce)
        )
        save(sample, completion: completion)
    }

    /// Watch-detected sleep (tag 11): asleepUnspecified, no stages, labelled for the user.
    func writeDetectedSleep(startMs: Int64, endMs: Int64, recordId: Int64, nonce: UInt32,
                            completion: @escaping (Bool) -> Void) {
        save(Self.detectedSleepSample(startMs: startMs, endMs: endMs, recordId: recordId, nonce: nonce),
             completion: completion)
    }

    static func detectedSleepSample(startMs: Int64, endMs: Int64, recordId: Int64, nonce: UInt32) -> HKCategorySample {
        var metadata = HealthKitWriter.metadata(for: recordId, nonce: nonce)
        metadata[HealthKitWriter.sourceLabelKey] = HealthKitWriter.detectedSleepLabel
        return HKCategorySample(
            type: HKCategoryType(.sleepAnalysis),
            value: Int(HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue),
            start: HealthKitWriter.date(ms: startMs),
            end: HealthKitWriter.date(ms: endMs),
            device: HealthKitWriter.watchDevice,
            metadata: metadata
        )
    }

    /// Custom metadata key carrying the user-visible source label.
    static let sourceLabelKey = "com.wearos.ancsbridge.sourceLabel"
    static let detectedSleepLabel = "Detected by watch"

    // MARK: - Workouts

    /// Workout and stream IDs share one ACK decision. Never confirm omitted chunks.
    func writeWorkout(
        header: WorkoutHeader,
        hrSamples: [(timestampMs: Int64, bpm: UInt16)],
        gpsPoints: [GpsPoint],
        recordId: Int64,
        nonce: UInt32,
        completion: @escaping (Bool) -> Void
    ) {
        Task {
            let ok = await self.writeWorkoutAsync(
                header: header,
                hrSamples: hrSamples,
                gpsPoints: gpsPoints,
                recordId: recordId,
                nonce: nonce
            )
            completion(ok)
        }
    }

    private func writeWorkoutAsync(
        header: WorkoutHeader,
        hrSamples: [(timestampMs: Int64, bpm: UInt16)],
        gpsPoints: [GpsPoint],
        recordId: Int64,
        nonce: UInt32
    ) async -> Bool {
        let startDate = HealthKitWriter.date(ms: header.startMs)
        let endDate = HealthKitWriter.date(ms: header.endMs)

        let config = HKWorkoutConfiguration()
        config.activityType = HealthKitWriter.activityType(for: header.activityType)
        config.locationType = gpsPoints.isEmpty ? .unknown : .outdoor

        let locations = HealthKitWriter.workoutLocations(gpsPoints)
        let workoutSyncId = Self.syncIdentifier(for: recordId, nonce: nonce)
        let workoutMetadata = HealthKitWriter.metadata(for: recordId, nonce: nonce)

        do {
            // Retry after a route failure resumes on the saved workout: the
            // workout is looked up by sync identifier and never created twice.
            try await Self.commitWorkout(
                existing: { () async throws -> HKWorkout? in
                    guard !locations.isEmpty else { return nil }
                    return try await self.existingWorkout(syncIdentifier: workoutSyncId)
                },
                create: {
                    guard self.isAuthorized(.workout), hrSamples.isEmpty || self.isAuthorized(.heartRate),
                          header.caloriesTenths == 0 || self.isAuthorized(.activeEnergy),
                          locations.isEmpty || self.isAuthorized(.workoutRoute) else {
                        throw WorkoutWriteError.writePermissionMissing
                    }
                    if header.distanceMeters > 0, let metric = Self.distanceMetric(for: header.activityType),
                       !self.isAuthorized(metric) { throw WorkoutWriteError.writePermissionMissing }
                    let samples = self.workoutSamples(header: header, hrSamples: hrSamples, startDate: startDate,
                                                      endDate: endDate, recordId: recordId, nonce: nonce)
                    return try await self.createWorkout(config: config, metadata: workoutMetadata,
                                                 samples: samples, startDate: startDate, endDate: endDate)
                },
                finishRoute: { workout in
                    guard !locations.isEmpty else { return }
                    try await self.saveRouteIfNeeded(locations, workout: workout,
                                                     recordId: recordId, nonce: nonce)
                }
            )
            return true
        } catch {
            logger.error("Workout write failed: \((error as NSError).code)")
            return false
        }
    }

    /// Resumable commit: uses the existing workout when present, otherwise
    /// creates one; then finishes the route. Generic so tests can exercise the
    /// control flow without HealthKit. Throws from `finishRoute` leave the
    /// workout committed; a retry calls `existing` and skips `create`.
    static func commitWorkout<T>(
        existing: () async throws -> T?,
        create: () async throws -> T,
        finishRoute: (T) async throws -> Void
    ) async throws {
        let committed: T
        if let found = try await existing() {
            committed = found
        } else {
            committed = try await create()
        }
        try await finishRoute(committed)
    }

    private func createWorkout(
        config: HKWorkoutConfiguration,
        metadata: [String: Any],
        samples: [HKSample],
        startDate: Date,
        endDate: Date
    ) async throws -> HKWorkout {
        let builder = HKWorkoutBuilder(healthStore: store, configuration: config, device: HealthKitWriter.watchDevice)
        try await builder.beginCollection(at: startDate)
        try await builder.addMetadata(metadata)
        if !samples.isEmpty {
            try await builder.addSamples(samples)
        }
        try await builder.endCollection(at: endDate)
        guard let workout = try await builder.finishWorkout() else {
            throw WorkoutWriteError.noWorkout
        }
        return workout
    }

    /// Route is skipped if a route with the stable "-route" sync identifier
    /// already exists, so a retry never adds a second route.
    private func saveRouteIfNeeded(_ locations: [CLLocation], workout: HKWorkout,
                                   recordId: Int64, nonce: UInt32) async throws {
        let routeSyncId = Self.syncIdentifier(for: recordId, nonce: nonce, suffix: HealthKitWriter.routeSuffix)
        let existingRoutes = try await querySamples(HKSeriesType.workoutRoute(), syncIdentifier: routeSyncId)
        if !existingRoutes.isEmpty {
            return
        }
        guard isAuthorized(.workoutRoute) else { throw WorkoutWriteError.writePermissionMissing }
        let routeBuilder = HKWorkoutRouteBuilder(healthStore: store, device: HealthKitWriter.watchDevice)
        try await routeBuilder.insertRouteData(locations)
        _ = try await routeBuilder.finishRoute(
            with: workout,
            metadata: HealthKitWriter.metadata(for: recordId, nonce: nonce, suffix: HealthKitWriter.routeSuffix)
        )
    }

    /// Looks up this app's own workout by sync identifier. Reads only objects
    /// this app wrote, so no HealthKit read authorization is requested.
    private func existingWorkout(syncIdentifier: String) async throws -> HKWorkout? {
        try await querySamples(HKObjectType.workoutType(), syncIdentifier: syncIdentifier).first as? HKWorkout
    }

    private func querySamples(_ type: HKSampleType, syncIdentifier: String) async throws -> [HKSample] {
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            HKQuery.predicateForObjects(from: HKSource.default()),
            HKQuery.predicateForObjects(withMetadataKey: HKMetadataKeySyncIdentifier,
                                        allowedValues: [syncIdentifier])
        ])
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(sampleType: type, predicate: predicate, limit: 1,
                                      sortDescriptors: nil) { _, samples, error in
                if let error = error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: samples ?? [])
                }
            }
            store.execute(query)
        }
    }

    /// Paired watch builds send active energy only. Legacy total-calorie rows
    /// are filtered before encoding by HealthRecordMapper.
    private func workoutSamples(
        header: WorkoutHeader,
        hrSamples: [(timestampMs: Int64, bpm: UInt16)],
        startDate: Date,
        endDate: Date,
        recordId: Int64,
        nonce: UInt32
    ) -> [HKSample] {
        var samples: [HKSample] = []
        if header.caloriesTenths > 0 {
            samples.append(HKQuantitySample(
                type: HKQuantityType(.activeEnergyBurned),
                quantity: HKQuantity(unit: .kilocalorie(), doubleValue: Double(header.caloriesTenths) / 10),
                start: startDate, end: endDate, device: Self.watchDevice,
                metadata: Self.metadata(for: recordId, nonce: nonce, suffix: "-energy")
            ))
        }
        if !hrSamples.isEmpty {
            for (index, sample) in hrSamples.enumerated() {
                let date = HealthKitWriter.date(ms: sample.timestampMs)
                samples.append(HKQuantitySample(
                    type: HKQuantityType(.heartRate),
                    quantity: HKQuantity(unit: .count().unitDivided(by: .minute()), doubleValue: Double(sample.bpm)),
                    start: date,
                    end: date,
                    device: HealthKitWriter.watchDevice,
                    metadata: HealthKitWriter.metadata(for: recordId, nonce: nonce, suffix: "-hr\(index)")
                ))
            }
        }
        if header.distanceMeters > 0,
           let metric = HealthKitWriter.distanceMetric(for: header.activityType),
           let distanceType = metric.sampleType as? HKQuantityType {
            samples.append(HKQuantitySample(
                type: distanceType,
                quantity: HKQuantity(unit: .meter(), doubleValue: Double(header.distanceMeters)),
                start: startDate,
                end: endDate,
                device: HealthKitWriter.watchDevice,
                metadata: HealthKitWriter.metadata(for: recordId, nonce: nonce, suffix: "-distance")
            ))
        }
        return samples
    }

    private static func workoutLocations(_ gpsPoints: [GpsPoint]) -> [CLLocation] {
        gpsPoints.map { point in
            CLLocation(
                coordinate: CLLocationCoordinate2D(
                    latitude: Double(point.latitudeE7) / 1e7,
                    longitude: Double(point.longitudeE7) / 1e7
                ),
                altitude: CLLocationDistance(point.altitudeMeters),
                horizontalAccuracy: 5.0,
                verticalAccuracy: 5.0,
                timestamp: date(ms: point.timestampMs)
            )
        }
    }

    // MARK: - Shared helpers

    private func save(_ sample: HKSample, completion: @escaping (Bool) -> Void) {
        store.save(sample) { success, error in
            if let error = error {
                self.logger.error("Sample save failed: \((error as NSError).code)")
            }
            completion(success)
        }
    }

    /// HKDevice's named-field initializer is unavailable on macOS; the iOS
    /// build gets the full device attribution.
    static let watchDevice: HKDevice? = {
        #if os(iOS)
        return HKDevice(name: "WearBridge", manufacturer: nil, model: nil,
                        hardwareVersion: nil, firmwareVersion: nil, softwareVersion: nil,
                        localIdentifier: nil, udiDeviceIdentifier: nil)
        #else
        return nil
        #endif
    }()

    /// Sync identifier + version per install (nonce), record ID and optional
    /// subsample suffix. Stable across retries, so re-saves do not duplicate.
    static func metadata(for recordId: Int64, nonce: UInt32, suffix: String = "") -> [String: Any] {
        [
            HKMetadataKeySyncIdentifier: syncIdentifier(for: recordId, nonce: nonce, suffix: suffix),
            HKMetadataKeySyncVersion: NSNumber(value: 1),
        ]
    }

    static func syncIdentifier(for recordId: Int64, nonce: UInt32, suffix: String = "") -> String {
        "watch-bridge-\(nonce)-\(recordId)\(suffix)"
    }

    /// Stable suffix for the workout route sample. Retries reuse it.
    static let routeSuffix = "-route"

    /// Watch centimetres → HealthKit metres. 12345 cm → 123.45 m.
    static func meters(fromCentimeters count: UInt32) -> Double {
        Double(count) / 100.0
    }

    static func date(ms: Int64) -> Date {
        Date(timeIntervalSince1970: Double(ms) / 1000.0)
    }

    static func sleepValue(for stage: UInt8) -> HKCategoryValueSleepAnalysis? {
        switch stage {
        case 0: return .awake
        case 1: return .asleepCore
        case 2: return .asleepDeep
        case 3: return .asleepREM
        case 4: return .inBed
        default: return nil
        }
    }

    static func activityType(for raw: UInt8) -> HKWorkoutActivityType {
        switch raw {
        case 0: return .running
        case 1: return .walking
        case 2: return .cycling
        case 3: return .swimming
        case 4: return .traditionalStrengthTraining
        case 5: return .yoga
        case 6: return .hiking
        case 7: return .elliptical
        case 8: return .rowing
        case 9: return .highIntensityIntervalTraining
        case 10: return .dance
        case 11: return .boxing
        case 12: return .pilates
        case 13: return .gymnastics
        case 14: return .golf
        case 15: return .tennis
        case 16: return .basketball
        case 17: return .soccer
        case 18: return .rugby
        case 19: return .cricket
        case 20: return .downhillSkiing
        case 21: return .snowboarding
        case 22: return .skatingSports
        case 23: return .climbing
        default: return .other
        }
    }

    private static func distanceMetric(for raw: UInt8) -> HealthMetric? {
        switch raw {
        case 0, 1, 6: return .distanceWalkingRunning
        case 2: return .distanceCycling
        case 3: return .distanceSwimming
        default: return nil
        }
    }
}
