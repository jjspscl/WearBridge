import Foundation
import HealthKit
import CoreLocation

/// Lazily reads the GPS route of one selected workout written by this app.
///
/// Scope: only objects this app wrote (HKSource.default()) are queried, so no
/// read authorization prompt is requested. Nothing is cached or logged. Locations
/// are returned in the order HealthKit delivers them; timestamp ordering and gaps
/// are left to the caller. Routes above `maxPoints` are rejected, not truncated.
struct WorkoutRouteReader {

    enum ReadError: Error, Equatable {
        case unavailable
        case invalidWorkoutID
        case ambiguousWorkout
        case ambiguousRoute
        case tooManyPoints
    }

    /// Upper bound on returned points to keep memory bounded.
    static let maxPoints = 100_000

    /// Fetches points for (workoutSyncID, routeSyncID). Injectable for tests.
    typealias Fetch = (String, String) async throws -> [RoutePoint]

    private let fetch: Fetch

    init(fetch: @escaping (String, String) async throws -> [RoutePoint]) {
        self.fetch = fetch
    }

    init(store: HKHealthStore = HKHealthStore()) {
        self.fetch = { workoutID, routeID in
            try await Self.healthKitFetch(store: store, workoutID: workoutID, routeID: routeID)
        }
    }

    /// Returns [] when no matching workout/route exists. Throws on invalid ID,
    /// unavailable HealthKit, ambiguous matches, query failure or cancellation.
    func load(workout: HistoryWorkout, nonce: UInt32) async throws -> [RoutePoint] {
        guard HistorySummary.matches(workout.id, nonce: nonce, metric: .workouts) else {
            throw ReadError.invalidWorkoutID
        }
        try Task.checkCancellation()
        let routeID = workout.id + HealthKitWriter.routeSuffix
        let points = try await fetch(workout.id, routeID)
        try Task.checkCancellation()
        guard points.count <= Self.maxPoints else { throw ReadError.tooManyPoints }
        return points
    }

    // MARK: - HealthKit

    private static func healthKitFetch(store: HKHealthStore, workoutID: String,
                                       routeID: String) async throws -> [RoutePoint] {
        guard HKHealthStore.isHealthDataAvailable() else { throw ReadError.unavailable }

        let workouts = try await samples(store: store, type: HKObjectType.workoutType(), syncID: workoutID)
        guard let first = workouts.first else { return [] }
        guard workouts.count == 1, let workout = first as? HKWorkout else {
            throw ReadError.ambiguousWorkout
        }

        let associated = NSCompoundPredicate(andPredicateWithSubpredicates: [
            HKQuery.predicateForObjects(from: HKSource.default()),
            HKQuery.predicateForObjects(withMetadataKey: HKMetadataKeySyncIdentifier,
                                        allowedValues: [routeID]),
            HKQuery.predicateForObjects(from: workout)
        ])
        let routes = try await samples(store: store, type: HKSeriesType.workoutRoute(),
                                       predicate: associated)
        guard let routeSample = routes.first else { return [] }
        guard routes.count == 1, let route = routeSample as? HKWorkoutRoute else {
            throw ReadError.ambiguousRoute
        }

        var points: [RoutePoint] = []
        let descriptor = HKWorkoutRouteQueryDescriptor(route)
        for try await location in descriptor.results(for: store) {
            try Task.checkCancellation()
            guard points.count < maxPoints else { throw ReadError.tooManyPoints }
            points.append(RoutePoint(latitude: location.coordinate.latitude,
                                     longitude: location.coordinate.longitude,
                                     date: location.timestamp))
        }
        return points
    }

    private static func samples(store: HKHealthStore, type: HKSampleType,
                                syncID: String) async throws -> [HKSample] {
        try await samples(store: store, type: type, predicate: NSCompoundPredicate(andPredicateWithSubpredicates: [
            HKQuery.predicateForObjects(from: HKSource.default()),
            HKQuery.predicateForObjects(withMetadataKey: HKMetadataKeySyncIdentifier,
                                        allowedValues: [syncID])
        ]))
    }

    private static func samples(store: HKHealthStore, type: HKSampleType,
                                predicate: NSPredicate) async throws -> [HKSample] {
        try Task.checkCancellation()
        // Two results suffice to detect ambiguous associations.
        let query = HKSampleQueryDescriptor<HKSample>(predicates: [.sample(type: type, predicate: predicate)],
                                                      sortDescriptors: [], limit: 2)
        let result = try await query.result(for: store)
        try Task.checkCancellation()
        return result
    }
}
