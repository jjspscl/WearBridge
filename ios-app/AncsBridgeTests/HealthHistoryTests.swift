import XCTest
import HealthKit
@testable import AncsBridge

/// Synthetic tests for health history summarisation. Expectations are derived
/// from the agreed history contract, not from the implementation.
final class HealthHistoryTests: XCTestCase {

    private let nonce: UInt32 = 4_242

    private func calendar(_ identifier: String) -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: identifier)!
        return cal
    }

    private func date(_ cal: Calendar, _ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    private func sample(_ syncID: String, _ metric: HistoryMetric, _ start: Date, _ end: Date, _ value: Double) -> HistorySample {
        HistorySample(syncID: syncID, metric: metric, start: start, end: end, value: value)
    }

    private func id(_ n: Int64) -> String { "watch-bridge-\(nonce)-\(n)" }

    // MARK: - Sync identifier matching

    func testCanonicalIdentifiersMatchForOwnInstall() {
        XCTAssertTrue(HistorySummary.matches(id(1), nonce: nonce, metric: .steps))
        XCTAssertTrue(HistorySummary.matches(id(Int64.max), nonce: nonce, metric: .sleep))
    }

    func testWrongInstallNonceDoesNotMatch() {
        XCTAssertFalse(HistorySummary.matches("watch-bridge-4243-5", nonce: nonce, metric: .steps))
    }

    func testMalformedIdentifiersDoNotMatch() {
        let bad = [
            "watch-bridge-4242-0",        // non-positive id
            "watch-bridge-4242--1",       // negative id
            "watch-bridge-4242-",         // missing id
            "watch-bridge-4242-abc",      // non-numeric id
            "watch-bridge-4242-5-distance", // workout distance suffix
            "galaxy-bridge-4242-5",       // wrong prefix
            "watch-bridge-4242-5-hr",     // heartRate suffix without count
        ]
        for syncID in bad {
            XCTAssertFalse(HistorySummary.matches(syncID, nonce: nonce, metric: .heartRate), syncID)
            XCTAssertFalse(HistorySummary.matches(syncID, nonce: nonce, metric: .steps), syncID)
        }
    }

    func testHeartRateSuffixOnlyMatchesHeartRate() {
        XCTAssertTrue(HistorySummary.matches("\(id(9))-hr1", nonce: nonce, metric: .heartRate))
        XCTAssertFalse(HistorySummary.matches("\(id(9))-hr1", nonce: nonce, metric: .steps))
        XCTAssertFalse(HistorySummary.matches("\(id(9))-hr1", nonce: nonce, metric: .sleep))
    }

    // MARK: - Calendar buckets

    func testEmptyDaysAreNilAndZeroIsNotNoData() {
        let cal = calendar("UTC")
        let interval = DateInterval(start: date(cal, 2026, 5, 1), end: date(cal, 2026, 5, 4))
        let samples = [
            sample(id(1), .steps, date(cal, 2026, 5, 1, 9), date(cal, 2026, 5, 1, 9, 30), 0),
            sample(id(2), .steps, date(cal, 2026, 5, 3, 9), date(cal, 2026, 5, 3, 9, 30), 120),
        ]
        let buckets = HistorySummary.buckets(samples, nonce: nonce, metric: .steps, interval: interval, calendar: cal)
        XCTAssertEqual(buckets.count, 3)
        XCTAssertEqual(buckets[0].value, 0)
        XCTAssertNil(buckets[1].value)
        XCTAssertEqual(buckets[2].value, 120)
        XCTAssertEqual(buckets[0].date, date(cal, 2026, 5, 1))
    }

    func testAdditiveStepsSumBySampleStart() {
        let cal = calendar("UTC")
        let interval = DateInterval(start: date(cal, 2026, 5, 1), end: date(cal, 2026, 5, 2))
        let samples = [
            sample(id(1), .steps, date(cal, 2026, 5, 1, 8), date(cal, 2026, 5, 1, 8, 10), 100),
            sample(id(2), .steps, date(cal, 2026, 5, 1, 23, 50), date(cal, 2026, 5, 2, 0, 10), 40),
            sample(id(3), .steps, date(cal, 2026, 5, 1, 12), date(cal, 2026, 5, 1, 12, 5), 7),
        ]
        let buckets = HistorySummary.buckets(samples, nonce: nonce, metric: .steps, interval: interval, calendar: cal)
        XCTAssertEqual(buckets.count, 1)
        // Sample 2 starts inside the day, so it counts here in full.
        XCTAssertEqual(buckets[0].value, 147)
    }

    func testIgnoresInvalidSamplesAndDuplicateIDs() {
        let cal = calendar("UTC")
        let interval = DateInterval(start: date(cal, 2026, 5, 1), end: date(cal, 2026, 5, 2))
        let start = date(cal, 2026, 5, 1, 10)
        let samples = [
            sample(id(1), .flights, start, start, 3),
            sample(id(1), .flights, start, start, 3),                  // duplicate ID
            sample(id(2), .flights, start, start, -1),                 // negative
            sample(id(3), .flights, start, start, .infinity),          // nonfinite
            sample(id(4), .flights, start, start, .nan),               // nonfinite
            sample(id(5), .flights, date(cal, 2026, 5, 1, 12), date(cal, 2026, 5, 1, 11), 9), // reversed
            sample("watch-bridge-9999-6", .flights, start, start, 5),  // wrong install
            sample("watch-bridge-4242-x", .flights, start, start, 5),  // malformed
        ]
        let buckets = HistorySummary.buckets(samples, nonce: nonce, metric: .flights, interval: interval, calendar: cal)
        XCTAssertEqual(buckets.count, 1)
        XCTAssertEqual(buckets[0].value, 3)
    }

    func testOnlyInvalidSamplesYieldNoData() {
        let cal = calendar("UTC")
        let interval = DateInterval(start: date(cal, 2026, 5, 1), end: date(cal, 2026, 5, 2))
        let start = date(cal, 2026, 5, 1, 10)
        let samples = [sample(id(1), .meters, start, start, -4)]
        let buckets = HistorySummary.buckets(samples, nonce: nonce, metric: .meters, interval: interval, calendar: cal)
        XCTAssertEqual(buckets.count, 1)
        XCTAssertNil(buckets[0].value)
    }

    func testBucketBoundariesAreHalfOpen() {
        let cal = calendar("UTC")
        let interval = DateInterval(start: date(cal, 2026, 5, 1), end: date(cal, 2026, 5, 3))
        let samples = [
            sample(id(1), .steps, date(cal, 2026, 5, 2, 0), date(cal, 2026, 5, 2, 0, 1), 11), // exactly next day start
            sample(id(2), .steps, date(cal, 2026, 5, 1, 23, 59), date(cal, 2026, 5, 2, 0, 0), 5),
        ]
        let buckets = HistorySummary.buckets(samples, nonce: nonce, metric: .steps, interval: interval, calendar: cal)
        XCTAssertEqual(buckets.count, 2)
        XCTAssertEqual(buckets[0].value, 5)
        XCTAssertEqual(buckets[1].value, 11)
    }

    // MARK: - DST

    func testSpringForwardDayIsTwentyThreeHoursLocally() {
        let cal = calendar("America/New_York")
        // 2026-03-08 clocks move forward at 02:00 local.
        let interval = DateInterval(start: date(cal, 2026, 3, 7), end: date(cal, 2026, 3, 10))
        let mar8 = date(cal, 2026, 3, 8)
        let mar9 = date(cal, 2026, 3, 9)
        XCTAssertEqual(mar9.timeIntervalSince(mar8), 23 * 3600, accuracy: 0.5)

        let samples = [sample(id(1), .steps, date(cal, 2026, 3, 8, 12), date(cal, 2026, 3, 8, 12, 5), 50)]
        let buckets = HistorySummary.buckets(samples, nonce: nonce, metric: .steps, interval: interval, calendar: cal)
        XCTAssertEqual(buckets.count, 3)
        XCTAssertEqual(buckets[1].date, mar8)
        XCTAssertEqual(buckets[1].value, 50)
        XCTAssertNil(buckets[0].value)
        XCTAssertNil(buckets[2].value)
    }

    func testSleepClippedAcrossDSTDayUsesRealElapsedHours() {
        let cal = calendar("America/New_York")
        let interval = DateInterval(start: date(cal, 2026, 3, 7), end: date(cal, 2026, 3, 10))
        // Sleep from 23:00 local on Mar 7 until 07:00 local on Mar 8 = 7 real hours,
        // split across the Mar 7 and Mar 8 buckets (Mar 8 has 2:00 skipped).
        let samples = [sample(id(1), .sleep, date(cal, 2026, 3, 7, 23), date(cal, 2026, 3, 8, 7), 0)]
        let buckets = HistorySummary.buckets(samples, nonce: nonce, metric: .sleep, interval: interval, calendar: cal)
        XCTAssertEqual(buckets.count, 3)
        // Mar 7 bucket holds 23:00 to midnight = 1h.
        XCTAssertEqual(buckets[0].value ?? -1, 1.0, accuracy: 0.001)
        // Mar 8 bucket holds 00:00 to 07:00 local, minus the skipped 02:00-03:00 hour = 6h.
        XCTAssertEqual(buckets[1].value ?? -1, 6.0, accuracy: 0.001)
    }

    // MARK: - Monthly

    func testMidnightClockChangeDoesNotShiftFollowingBucket() {
        let cal = calendar("America/Havana")
        let interval = DateInterval(start: date(cal, 2026, 3, 7), end: date(cal, 2026, 3, 10))
        let midnight = date(cal, 2026, 3, 9)
        let point = sample(id(1), .steps, midnight, midnight, 20)
        let buckets = HistorySummary.buckets([point], nonce: nonce, metric: .steps, interval: interval, calendar: cal)
        XCTAssertEqual(buckets.last?.date, midnight)
        XCTAssertEqual(buckets.last?.value, 20)
    }

    func testDetectedSleepHasNoMeasuredStage() {
        XCTAssertEqual(HealthHistoryReader.measuredStage(HKCategoryValueSleepAnalysis.asleepCore.rawValue), .light)
        XCTAssertEqual(HealthHistoryReader.measuredStage(HKCategoryValueSleepAnalysis.asleepDeep.rawValue), .deep)
        XCTAssertEqual(HealthHistoryReader.measuredStage(HKCategoryValueSleepAnalysis.asleepREM.rawValue), .rem)
        for stage in [HKCategoryValueSleepAnalysis.inBed, .awake, .asleepUnspecified] {
            XCTAssertNil(HealthHistoryReader.measuredStage(stage.rawValue))
        }
        XCTAssertNil(HealthHistoryReader.measuredStage(255))
    }

    func testMonthlyBucketsUseLocalMonthStarts() {
        let cal = calendar("America/New_York")
        let interval = DateInterval(start: date(cal, 2026, 1, 1), end: date(cal, 2026, 4, 1))
        let samples = [
            sample(id(1), .workouts, date(cal, 2026, 1, 15), date(cal, 2026, 1, 15), 1),
            sample(id(2), .workouts, date(cal, 2026, 3, 31, 22), date(cal, 2026, 3, 31, 22), 1),
        ]
        let buckets = HistorySummary.buckets(samples, nonce: nonce, metric: .workouts, interval: interval, calendar: cal, monthly: true)
        XCTAssertEqual(buckets.count, 3)
        XCTAssertEqual(buckets[0].date, date(cal, 2026, 1, 1))
        XCTAssertEqual(buckets[0].value, 1)
        XCTAssertNil(buckets[1].value)
        XCTAssertEqual(buckets[2].value, 1)
    }

    func testMonthlySleepSpanningMonthBoundaryIsSplit() {
        let cal = calendar("UTC")
        let interval = DateInterval(start: date(cal, 2026, 1, 1), end: date(cal, 2026, 3, 1))
        let samples = [sample(id(1), .sleep, date(cal, 2026, 1, 31, 22), date(cal, 2026, 2, 1, 2), 0)]
        let buckets = HistorySummary.buckets(samples, nonce: nonce, metric: .sleep, interval: interval, calendar: cal, monthly: true)
        // Interval covers January and February, so two monthly buckets.
        XCTAssertEqual(buckets.count, 2)
        XCTAssertEqual(buckets[0].value ?? -1, 2.0, accuracy: 0.001)
        XCTAssertEqual(buckets[1].value ?? -1, 2.0, accuracy: 0.001)
    }

    // MARK: - Partial days and sleep union

    func testOverlappingSleepSegmentsAreUnioned() {
        let cal = calendar("UTC")
        let interval = DateInterval(start: date(cal, 2026, 5, 1), end: date(cal, 2026, 5, 2))
        let samples = [
            sample(id(1), .sleep, date(cal, 2026, 5, 1, 1), date(cal, 2026, 5, 1, 3), 0),
            sample(id(2), .sleep, date(cal, 2026, 5, 1, 2), date(cal, 2026, 5, 1, 4), 0),
            sample(id(3), .sleep, date(cal, 2026, 5, 1, 6), date(cal, 2026, 5, 1, 7), 0),
        ]
        let buckets = HistorySummary.buckets(samples, nonce: nonce, metric: .sleep, interval: interval, calendar: cal)
        // 01:00-04:00 union = 3h, plus 06:00-07:00 = 1h.
        XCTAssertEqual(buckets[0].value ?? -1, 4.0, accuracy: 0.001)
    }

    func testPartialFirstDayIsClippedToIntervalWindowForSleep() {
        let cal = calendar("UTC")
        // Interval starts at noon on May 1; the sleep before noon is outside the range.
        let interval = DateInterval(start: date(cal, 2026, 5, 1, 12), end: date(cal, 2026, 5, 2))
        let samples = [sample(id(1), .sleep, date(cal, 2026, 5, 1, 8), date(cal, 2026, 5, 1, 14), 0)]
        let buckets = HistorySummary.buckets(samples, nonce: nonce, metric: .sleep, interval: interval, calendar: cal)
        XCTAssertEqual(buckets.count, 1)
        XCTAssertEqual(buckets[0].value ?? -1, 2.0, accuracy: 0.001)
    }

    func testSleepWithNoSamplesIsNilNotZero() {
        let cal = calendar("UTC")
        let interval = DateInterval(start: date(cal, 2026, 5, 1), end: date(cal, 2026, 5, 2))
        let buckets = HistorySummary.buckets([], nonce: nonce, metric: .sleep, interval: interval, calendar: cal)
        XCTAssertEqual(buckets.count, 1)
        XCTAssertNil(buckets[0].value)
    }

    // MARK: - Heart rate

    func testRangesIncludePartialCurrentPeriod() {
        let cal = calendar("America/New_York")
        let now = date(cal, 2026, 3, 10, 14)
        XCTAssertEqual(HistoryRange.week.interval(ending: now, calendar: cal).start, date(cal, 2026, 3, 4))
        XCTAssertEqual(HistoryRange.month.interval(ending: now, calendar: cal).start, date(cal, 2026, 2, 9))
        XCTAssertEqual(HistoryRange.year.interval(ending: now, calendar: cal).start, date(cal, 2025, 4, 1))
    }

    func testGoalsStayWithWatchAndClearOnRemoval() throws {
        let suite = "goals-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let a = UUID(), b = UUID()
        let directory = WatchDirectory(defaults: defaults)
        directory.select(a)
        directory.setGoal(4000, for: .steps, watch: a)
        directory.setGoal(0, for: .steps, watch: a)
        directory.setGoal(500, for: .sleep, watch: a)
        directory.select(b)
        directory.setGoal(999, for: .steps, watch: a)
        XCTAssertNil(directory.selected?.goals)
        let restored = WatchDirectory(defaults: defaults)
        restored.select(a)
        XCTAssertEqual(restored.selected?.goals, ["steps": 4000])
        restored.setGoal(nil, for: .steps, watch: a)
        XCTAssertNil(restored.selected?.goals?["steps"])
        restored.setGoal(100, for: .meters, watch: a)
        restored.remove(a)
        restored.select(a)
        XCTAssertNil(restored.selected?.goals)
    }

    func testHeartRateUsesLatestPointInBucketIncludingPointMeasurements() {
        let cal = calendar("UTC")
        let interval = DateInterval(start: date(cal, 2026, 5, 1), end: date(cal, 2026, 5, 2))
        let samples = [
            sample("\(id(1))-hr1", .heartRate, date(cal, 2026, 5, 1, 7), date(cal, 2026, 5, 1, 7), 62),
            sample("\(id(2))-hr2", .heartRate, date(cal, 2026, 5, 1, 18, 30), date(cal, 2026, 5, 1, 18, 30), 88),
            sample("\(id(3))-hr3", .heartRate, date(cal, 2026, 5, 1, 12), date(cal, 2026, 5, 1, 12), 75),
        ]
        let buckets = HistorySummary.buckets(samples, nonce: nonce, metric: .heartRate, interval: interval, calendar: cal)
        XCTAssertEqual(buckets.count, 1)
        XCTAssertEqual(buckets[0].value, 88)
    }

    func testHeartRateEmptyBucketIsNil() {
        let cal = calendar("UTC")
        let interval = DateInterval(start: date(cal, 2026, 5, 1), end: date(cal, 2026, 5, 3))
        let samples = [sample("\(id(1))-hr1", .heartRate, date(cal, 2026, 5, 2, 9), date(cal, 2026, 5, 2, 9), 70)]
        let buckets = HistorySummary.buckets(samples, nonce: nonce, metric: .heartRate, interval: interval, calendar: cal)
        XCTAssertEqual(buckets.count, 2)
        XCTAssertNil(buckets[0].value)
        XCTAssertEqual(buckets[1].value, 70)
    }

    func testDetectedSampleRoundTripsWithoutInventingStages() async throws {
        let sample = HealthKitWriter.detectedSleepSample(startMs: 1_700_000_000_000, endMs: 1_700_028_800_000,
                                                         recordId: 42, nonce: nonce)
        XCTAssertEqual(sample.value, HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue)
        XCTAssertEqual(sample.metadata?[HealthKitWriter.sourceLabelKey] as? String, "Detected by watch")
        XCTAssertEqual(sample.metadata?[HKMetadataKeySyncIdentifier] as? String, id(42))
        XCTAssertEqual(sample.endDate.timeIntervalSince(sample.startDate), 28_800)
        let reader = HealthHistoryReader(available: true) { type, _, _ in
            .init(samples: type == HKCategoryType(.sleepAnalysis) ? [sample] : [])
        }
        let result = try await reader.load(nonce: nonce, interval: DateInterval(start: sample.startDate, end: sample.endDate))
        XCTAssertEqual(result.samples.count, 1)
        XCTAssertEqual(result.samples.first?.detected, true)
        XCTAssertNil(result.samples.first?.stage)
    }

    func testReaderFiltersPagesAndIsolatesUnavailableMetrics() async throws {
        let interval = DateInterval(start: Date(timeIntervalSince1970: 1_700_000_000), duration: 604800)
        let distance = HKQuantityType(.distanceWalkingRunning)
        func meters(_ id: Int64, _ install: UInt32, _ suffix: String = "") -> HKQuantitySample {
            HKQuantitySample(type: distance, quantity: HKQuantity(unit: .meter(), doubleValue: 123.45),
                             start: interval.start, end: interval.start.addingTimeInterval(60),
                             metadata: HealthKitWriter.metadata(for: id, nonce: install, suffix: suffix))
        }
        let removed = meters(1, nonce)
        let selected = nonce
        let reader = HealthHistoryReader(available: true) { type, _, anchor in
            if type == HKQuantityType(.flightsClimbed) { throw CocoaError(.fileReadNoPermission) }
            guard type == distance else { return .init(samples: []) }
            if anchor == nil {
                return .init(samples: [removed, meters(2, selected + 1), meters(3, selected, "-distance")],
                             next: HKQueryAnchor(fromValue: 1))
            }
            return .init(samples: [meters(4, selected)], deleted: [removed.uuid])
        }
        let result = try await reader.load(nonce: nonce, interval: interval)
        XCTAssertEqual(result.samples.map(\.syncID), [id(4)])
        XCTAssertEqual(result.samples.map(\.value), [123.45])
        XCTAssertEqual(result.unavailable, [.flights])
    }

    func testReaderSelectsLatestHeartRateAndMapsHeaderOnlyWorkout() async throws {
        let end = Date(timeIntervalSince1970: 1_700_000_000)
        let interval = DateInterval(start: end.addingTimeInterval(-604800), end: end)
        let selected = nonce
        let reader = HealthHistoryReader(available: true) { type, window, _ in
            if type == HKQuantityType(.heartRate) {
                XCTAssertEqual(window.duration, 86400)
                func point(_ time: TimeInterval, _ bpm: Double, _ id: Int64) -> HKQuantitySample {
                    let date = end.addingTimeInterval(time)
                    let unit = HKUnit.count().unitDivided(by: .minute())
                    return HKQuantitySample(type: HKQuantityType(.heartRate), quantity: HKQuantity(unit: unit, doubleValue: bpm),
                        start: date, end: date, metadata: HealthKitWriter.metadata(for: id, nonce: selected, suffix: "-hr0"))
                }
                return .init(samples: [point(-86401, 85, 1), point(-5, 72, 2), point(-60, 64, 3), point(1, 88, 4)])
            }
            if type == HKObjectType.workoutType() {
                // In-memory fixture only. Production uses HKWorkoutBuilder.
                let workout = HKWorkout(activityType: .cycling, start: end.addingTimeInterval(-900), end: end,
                                        duration: 900, totalEnergyBurned: nil, totalDistance: nil,
                                        metadata: HealthKitWriter.metadata(for: 10, nonce: selected))
                return .init(samples: [workout, workout])
            }
            return .init(samples: [])
        }
        let result = try await reader.load(nonce: selected, interval: interval)
        XCTAssertEqual(result.samples.map(\.value), [72])
        XCTAssertEqual(result.workouts.map(\.title), ["Cycling"])
        XCTAssertEqual(result.workouts.first?.duration, 900)
        XCTAssertNil(result.workouts.first?.meters)
        XCTAssertNil(result.workouts.first?.activeKcal)
    }

    func testCancellationDoesNotPublishPartialHistory() async {
        let reader = HealthHistoryReader(available: true) { _, _, _ in throw CancellationError() }
        do {
            _ = try await reader.load(nonce: nonce, interval: DateInterval(start: Date(), duration: 60))
            XCTFail("Expected cancellation")
        } catch { XCTAssertTrue(error is CancellationError) }
    }
}
