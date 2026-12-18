import XCTest
import CoreGraphics
@testable import AncsBridge

/// Synthetic workout route tests. Expectations come from the agreed route
/// contract (validation, ordering, splitting, projection), not the implementation.
/// All coordinates and identifiers are synthetic.
final class WorkoutRouteTests: XCTestCase {

    private let nonce: UInt32 = 4_242
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let accuracy = 0.01 // relative tolerance for projected metres

    private func at(_ seconds: Double) -> Date { t0.addingTimeInterval(seconds) }

    private func point(_ lat: Double, _ lon: Double, _ seconds: Double) -> RoutePoint {
        RoutePoint(latitude: lat, longitude: lon, date: at(seconds))
    }

    private func interval(_ from: Double = 0, _ to: Double = 3_600) -> DateInterval {
        DateInterval(start: at(from), end: at(to))
    }

    private func assertClose(_ actual: CGFloat, _ expected: Double, tolerance: Double, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        let delta = abs(Double(actual) - expected)
        XCTAssertLessThanOrEqual(delta, max(1.0, abs(expected) * tolerance), message, file: file, line: line)
    }

    // MARK: - Validation

    func testRejectsInvalidCoordinates() {
        let bad: [(Double, Double)] = [
            (90.0001, 0), (-90.5, 0), (0, 180.5), (0, -181),
            (.nan, 0), (0, .nan), (.infinity, 0), (0, -.infinity),
        ]
        var points = bad.enumerated().map { i, c in point(c.0, c.1, Double(i)) }
        points.append(point(10, 20, 100))
        let trace = RouteTrace(points: points, interval: interval())
        XCTAssertEqual(trace.points.count, 1)
        XCTAssertEqual(trace.points.first?.latitude, 10)
    }

    func testAcceptsBoundaryCoordinates() {
        let trace = RouteTrace(points: [
            point(90, 180, 0),
            point(-90, -180, 10),
        ], interval: interval())
        XCTAssertEqual(trace.points.count, 2)
    }

    func testRejectsPointsOutsideIntervalButKeepsInclusiveBounds() {
        let trace = RouteTrace(points: [
            point(10, 20, -1),
            point(10, 20, 0),
            point(10, 20, 3_600),
            point(10, 20, 3_601),
        ], interval: interval(0, 3_600))
        XCTAssertEqual(trace.points.map { $0.date }, [at(0), at(3_600)])
    }

    // MARK: - Ordering and duplicates

    func testSortsAscendingByDate() {
        let trace = RouteTrace(points: [
            point(10.0, 20.0, 30),
            point(10.1, 20.0, 10),
            point(10.2, 20.0, 20),
        ], interval: interval())
        XCTAssertEqual(trace.points.map { $0.date }, [at(10), at(20), at(30)])
        XCTAssertEqual(trace.points.map { $0.latitude }, [10.1, 10.2, 10.0])
    }

    func testKeepsFirstValidPointPerTimestamp() {
        let trace = RouteTrace(points: [
            point(10.0, 20.0, 5),
            point(99.0, 20.0, 5),  // invalid, must not claim the slot
            point(10.5, 20.5, 5),  // later duplicate of valid timestamp: dropped
            point(11.0, 21.0, 6),
        ], interval: interval())
        XCTAssertEqual(trace.points.count, 2)
        XCTAssertEqual(trace.points.first?.latitude, 10.0)
        XCTAssertEqual(trace.points.first?.longitude, 20.0)
        XCTAssertEqual(trace.segments.map(\.count), [1, 1])
    }

    func testInvalidDuplicateDoesNotClaimFirstValidFix() {
        let trace = RouteTrace(points: [point(98, 0, 0), point(0, 1, 0), point(0, 2, 0)], interval: interval())
        XCTAssertEqual(trace.points, [point(0, 1, 0)])
    }

    func testDrawingKeepsBoundariesAndFullResolutionCursor() throws {
        let dense = (0..<10_000).map { point(0, Double($0) / 1_000_000, Double($0)) }
        let trace = RouteTrace(points: dense + [point(0, 0.02, 11_000)], interval: interval(0, 11_000))
        let indices = try trace.drawingIndices()
        XCTAssertEqual(trace.points.count, 10_001)
        XCTAssertEqual(indices.count, 2)
        XCTAssertEqual(indices[0].first, 0)
        XCTAssertEqual(indices[0].last, 9_999)
        XCTAssertLessThan(indices[0].count, 5000)
        XCTAssertEqual(indices[1], [10_000])
    }

    // MARK: - Segmentation

    func testSplitsOnInvalidCoordinateBetweenValidPoints() {
        // The invalid point is dropped and must break the trace.
        let trace = RouteTrace(points: [
            point(10.0, 20.0, 0),
            point(10.0001, 20.0001, 10),
            point(200, 20.0, 20),
            point(10.0002, 20.0002, 30),
            point(10.0003, 20.0003, 40),
        ], interval: interval())
        XCTAssertEqual(trace.segments.count, 2)
        XCTAssertEqual(trace.segments.map { $0.count }, [2, 2])
    }

    func testSplitsOnGapLongerThan120Seconds() {
        let trace = RouteTrace(points: [
            point(10.0, 20.0, 0),
            point(10.0001, 20.0, 60),
            point(10.0002, 20.0, 60 + 121),
            point(10.0003, 20.0, 60 + 121 + 30),
        ], interval: interval())
        XCTAssertEqual(trace.segments.map { $0.count }, [2, 2])
    }

    func testGapOfExactly120SecondsDoesNotSplit() {
        let trace = RouteTrace(points: [
            point(10.0, 20.0, 0),
            point(10.0001, 20.0, 120),
        ], interval: interval())
        XCTAssertEqual(trace.segments.count, 1)
    }

    func testSingleValidPointIsPreservedAsOwnSegment() {
        let trace = RouteTrace(points: [
            point(10.0, 20.0, 0),
            point(10.0001, 20.0, 500),
        ], interval: interval())
        XCTAssertEqual(trace.segments.count, 2)
        XCTAssertEqual(trace.segments.map { $0.count }, [1, 1])
        XCTAssertEqual(trace.points.count, 2)
    }

    func testSegmentsFlattenToPointsInOrder() {
        let trace = RouteTrace(points: [
            point(10.0, 20.0, 0),
            point(10.0001, 20.0, 10),
            point(10.0002, 20.0, 500),
        ], interval: interval())
        XCTAssertEqual(trace.points, trace.segments.flatMap { $0 })
    }

    // MARK: - Projection

    func testFirstPointProjectsToOrigin() {
        let trace = RouteTrace(points: [
            point(12.5, -45.25, 0),
            point(12.6, -45.25, 10),
        ], interval: interval())
        XCTAssertEqual(trace.projected.count, 2)
        XCTAssertEqual(trace.projected[0].x, 0, accuracy: 1e-9)
        XCTAssertEqual(trace.projected[0].y, 0, accuracy: 1e-9)
    }

    func testNorthIsNegativeYAndEastIsPositiveX() {
        // Roughly 0.01° latitude ≈ 1.11 km north; 0.01° longitude at 0° ≈ 1.11 km east.
        let trace = RouteTrace(points: [
            point(0, 0, 0),
            point(0.01, 0, 10),   // north
            point(0, 0.01, 20),   // east
        ], interval: interval())
        XCTAssertLessThan(trace.projected[1].y, 0)
        assertClose(trace.projected[1].y, -1_113.2, tolerance: accuracy, "north y")
        XCTAssertGreaterThan(trace.projected[2].x, 0)
        assertClose(trace.projected[2].x, 1_113.2, tolerance: accuracy, "east x")
    }

    func testLongitudeScalesWithLatitude() {
        // At 60° latitude, one degree of longitude is about half a degree at the equator.
        let trace = RouteTrace(points: [
            point(60, 0, 0),
            point(60, 0.01, 10),
        ], interval: interval())
        assertClose(trace.projected[1].x, 556.6, tolerance: accuracy, "east x at 60N")
    }

    func testProjectedCountMatchesPoints() {
        let trace = RouteTrace(points: [
            point(10, 20, 0),
            point(10.001, 20.001, 10),
            point(10.002, 20.002, 900),
        ], interval: interval())
        XCTAssertEqual(trace.projected.count, trace.points.count)
    }

    func testShortAntimeridianCrossingStaysShort() {
        // 179.99°E to 179.99°W is 0.02° of longitude across 180°, not 359.98°.
        let trace = RouteTrace(points: [
            point(0, 179.99, 0),
            point(0, -179.99, 10),
        ], interval: interval())
        XCTAssertEqual(trace.segments.count, 1, "crossing must not split a short gap")
        XCTAssertEqual(trace.projected.count, 2)
        // 0.02° ≈ 2.23 km at the equator; expect a small positive east offset.
        assertClose(trace.projected[1].x, 2_226.4, tolerance: accuracy, "wrapped east x")
        XCTAssertLessThan(abs(trace.projected[1].x), 10_000)
    }

    func testOverviewFitsAndZoomFollowsSelectedPoint() {
        let trace = RouteTrace(points: [point(0, 0, 1), point(0.05, 0.02, 2), point(-0.01, -0.03, 3)], interval: interval())
        let size = CGSize(width: 320, height: 280)
        let overview = trace.transform(size: size, zoom: 1, index: 0)
        for location in trace.projected {
            let pixel = location.applying(overview)
            XCTAssertTrue((31...289).contains(pixel.x))
            XCTAssertTrue((39...241).contains(pixel.y))
        }
        let close = trace.transform(size: size, zoom: 8, index: 1)
        let selected = trace.projected[1].applying(close)
        XCTAssertEqual(selected.x, 160, accuracy: 0.001)
        XCTAssertEqual(selected.y, 140, accuracy: 0.001)
        XCTAssertEqual(close.a, 8 * overview.a, accuracy: 0.001)
    }

    func testStationaryRouteHasFiniteScale() {
        let trace = RouteTrace(points: [point(10, 10, 0), point(10, 10, 1)], interval: interval())
        let transform = trace.transform(size: CGSize(width: 200, height: 200), zoom: 1, index: 0)
        XCTAssertTrue(transform.a.isFinite)
        XCTAssertEqual(trace.projected[0].applying(transform), CGPoint(x: 100, y: 100))
    }

    // MARK: - Reader

    private final class Recorder: @unchecked Sendable {
        var calls: [(String, String)] = []
    }

    private func workout(_ syncID: String) -> HistoryWorkout {
        HistoryWorkout(id: syncID, title: "Synthetic Run", start: at(0), end: at(1_800),
                       duration: 1_800, activeKcal: nil, meters: nil)
    }

    func testReaderRequestsExactWorkoutAndRouteSyncIDs() async throws {
        let recorder = Recorder()
        let reader = WorkoutRouteReader { workoutID, routeID in
            recorder.calls.append((workoutID, routeID))
            return [RoutePoint(latitude: 10, longitude: 20, date: self.at(0))]
        }
        let workoutID = "watch-bridge-\(nonce)-7"
        let points = try await reader.load(workout: workout(workoutID), nonce: nonce)
        XCTAssertEqual(points.count, 1)
        XCTAssertEqual(recorder.calls.count, 1)
        XCTAssertEqual(recorder.calls.first?.0, workoutID)
        XCTAssertEqual(recorder.calls.first?.1, "\(workoutID)-route")
    }

    func testReaderRejectsWrongInstallationBeforeFetch() async {
        let recorder = Recorder()
        let reader = WorkoutRouteReader { workoutID, routeID in
            recorder.calls.append((workoutID, routeID))
            return []
        }
        do {
            _ = try await reader.load(workout: workout("watch-bridge-4243-7"), nonce: nonce)
            XCTFail("wrong installation must throw")
        } catch { XCTAssertEqual(error as? WorkoutRouteReader.ReadError, .invalidWorkoutID) }
        XCTAssertTrue(recorder.calls.isEmpty, "fetch must not run for a foreign installation")
    }

    func testReaderPropagatesFetchFailure() async {
        struct Synthetic: Error {}
        let reader = WorkoutRouteReader { _, _ in throw Synthetic() }
        do {
            _ = try await reader.load(workout: workout("watch-bridge-\(nonce)-7"), nonce: nonce)
            XCTFail("fetch failure must propagate")
        } catch {
            XCTAssertTrue(error is Synthetic)
        }
    }

    func testReaderPropagatesCancellation() async {
        let reader = WorkoutRouteReader { _, _ in throw CancellationError() }
        do {
            _ = try await reader.load(workout: workout("watch-bridge-\(nonce)-7"), nonce: nonce)
            XCTFail("cancellation must propagate")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testReaderReturnsEmptyWhenRouteMissing() async throws {
        let reader = WorkoutRouteReader { _, _ in [] }
        let points = try await reader.load(workout: workout("watch-bridge-\(nonce)-7"), nonce: nonce)
        XCTAssertEqual(points, [])
    }

    func testReaderRejectsMoreThan100000Points() async {
        let many = (0..<100_001).map { i in
            RoutePoint(latitude: 10, longitude: 20, date: at(Double(i)))
        }
        let reader = WorkoutRouteReader { _, _ in many }
        do {
            _ = try await reader.load(workout: workout("watch-bridge-\(nonce)-7"), nonce: nonce)
            XCTFail("oversized route must throw")
        } catch { XCTAssertEqual(error as? WorkoutRouteReader.ReadError, .tooManyPoints) }
    }

    func testReaderAcceptsExactly100000Points() async throws {
        let exact = (0..<100_000).map { i in
            RoutePoint(latitude: 10, longitude: 20, date: at(Double(i)))
        }
        let reader = WorkoutRouteReader { _, _ in exact }
        let points = try await reader.load(workout: workout("watch-bridge-\(nonce)-7"), nonce: nonce)
        XCTAssertEqual(points.count, 100_000)
    }
}
