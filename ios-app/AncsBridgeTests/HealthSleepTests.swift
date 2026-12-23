import XCTest
@testable import AncsBridge

/// Tag 11 (DETECTED_SLEEP), 2.2 negotiation, sleep-night construction and history
/// synthetic tests. Paired with wearos-app/.../health/HealthDetectedSleepFixtureTest.kt
/// and HealthTransferTest.kt (tag 11 cases). Contract: docs/health/health-ble-protocol.md.
///
/// Wire: [u8 11][u16 25][u64 id][u64 start_ms][u64 end_ms][u8 source], source 1 only.
final class HealthSleepTests: XCTestCase {

    private struct RecordVector: Decodable {
        let name: String
        let valid: Bool
        let hex: String
    }

    private static let repoRoot: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private func vectors() throws -> [RecordVector] {
        let url = Self.repoRoot.appendingPathComponent("docs/health/fixtures/records-v2.json")
        return try JSONDecoder().decode([RecordVector].self, from: Data(contentsOf: url))
    }

    private func le(_ v: UInt64, _ n: Int) -> [UInt8] {
        (0..<n).map { UInt8((v >> (8 * UInt64($0))) & 0xFF) }
    }

    /// Independent builder for one tag-11 record in a one-record batch.
    private func detectedSleepBatch(id: UInt64, startMs: UInt64, endMs: UInt64, source: UInt8) -> Data {
        Data([0x01, 0x0B] + le(25, 2) + le(id, 8) + le(startMs, 8) + le(endMs, 8) + [source])
    }

    // MARK: - Shared B6 fixtures (records-v2.json)

    func testValidDetectedSleepFixtureMatchesDocumentedBytes() throws {
        let vector = try XCTUnwrap(vectors().first { $0.name == "detected sleep" })
        let data = WireFixtures.bytes(hex: vector.hex)
        XCTAssertEqual(data, detectedSleepBatch(id: 42, startMs: 1_700_000_000_000,
                                                endMs: 1_700_028_800_000, source: 1))
        let records = try HealthTLVDecoder.decodeBatch(data)
        XCTAssertEqual(records.map(\.recordId), [42])
    }

    func testInvalidDetectedSleepFixturesAreRejected() throws {
        for vector in try vectors() where !vector.valid {
            XCTAssertThrowsError(try HealthTLVDecoder.decodeBatch(WireFixtures.bytes(hex: vector.hex)), vector.name)
        }
    }

    func testContractViolationsInWellFormedRecordsAreRejected() {
        let base: UInt64 = 1_700_000_000_000
        let day: UInt64 = 24 * 3_600_000
        let cases: [(String, Data)] = [
            ("zero id", detectedSleepBatch(id: 0, startMs: base, endMs: base + 1, source: 1)),
            ("reserved id", detectedSleepBatch(id: UInt64(Int64.max), startMs: base, endMs: base + 1, source: 1)),
            ("equal start end", detectedSleepBatch(id: 1, startMs: base, endMs: base, source: 1)),
            ("reversed", detectedSleepBatch(id: 1, startMs: base + 1, endMs: base, source: 1)),
            ("over 24 h", detectedSleepBatch(id: 1, startMs: base, endMs: base + day + 1, source: 1)),
            ("sign bit start", detectedSleepBatch(id: 1, startMs: 1 << 63, endMs: (1 << 63) + 1, source: 1)),
            ("sign bit end", detectedSleepBatch(id: 1, startMs: base, endMs: 1 << 63, source: 1)),
            ("source 0", detectedSleepBatch(id: 1, startMs: base, endMs: base + 1, source: 0)),
            ("source 2", detectedSleepBatch(id: 1, startMs: base, endMs: base + 1, source: 2)),
        ]
        for (name, data) in cases {
            XCTAssertThrowsError(try HealthTLVDecoder.decodeBatch(data), name)
        }
    }

    func testExactlyTwentyFourHoursFromSourceOneIsAccepted() throws {
        let base: UInt64 = 1_700_000_000_000
        let data = detectedSleepBatch(id: 1, startMs: base, endMs: base + 24 * 3_600_000, source: 1)
        XCTAssertEqual(try HealthTLVDecoder.decodeBatch(data).count, 1)
    }

    func testWrongPayloadLengthAndTrailingBytesAreRejected() {
        var short = detectedSleepBatch(id: 1, startMs: 1_700_000_000_000, endMs: 1_700_000_000_001, source: 1)
        short[2] = 24
        XCTAssertThrowsError(try HealthTLVDecoder.decodeBatch(short))
        var padded = detectedSleepBatch(id: 1, startMs: 1_700_000_000_000, endMs: 1_700_000_000_001, source: 1)
        padded.append(0)
        XCTAssertThrowsError(try HealthTLVDecoder.decodeBatch(padded))
    }

    // MARK: - 2.2 capability negotiation (wire-v2.json)

    func testNegotiationAdmitsTagElevenOnlyWhenOfferedAndAgreed() {
        XCTAssertEqual(HealthCapabilities.negotiate(recordCaps: 2039), 2039)
        XCTAssertEqual(HealthCapabilities.negotiate(recordCaps: 1015), 1015)
        XCTAssertEqual(HealthCapabilities.helloOnlyRecordCaps, 1015)
        XCTAssertFalse(HealthCapabilities.allowsImport(.detectedSleep, mask: HealthCapabilities.helloOnlyRecordCaps))
        XCTAssertTrue(HealthCapabilities.allowsImport(.detectedSleep, mask: 2039))
    }
}

// MARK: - Watch sync: negotiated, held, denied, failed, replay and gap

final class DetectedSleepSyncTests: XCTestCase {

    private final class SleepChannel: HealthControlChannel {
        var onAck: (() -> Void)?
        private(set) var sent: [Data] = []
        @discardableResult
        func sendHealthControl(_ data: Data) -> Bool {
            sent.append(data)
            if case .ack? = try? HealthControlCodec.decode(data) { onAck?() }
            return true
        }
        var ackBatches: [[Int64]] {
            sent.compactMap { data in
                if case .ack(let ids)? = try? HealthControlCodec.decode(data) { return ids }
                return nil
            }
        }
        var capsReplies: [Data] {
            sent.filter { if case .capsReply? = try? HealthControlCodec.decode($0) { return true }; return false }
        }
    }

    private var writer: MockHealthKitWriter!
    private var channel: SleepChannel!
    private var store: AckedRecordsStore!
    private var manager: HealthSyncManager!

    override func setUp() {
        super.setUp()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sleep-sync-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        writer = MockHealthKitWriter()
        channel = SleepChannel()
        store = AckedRecordsStore(directory: dir)
        manager = HealthSyncManager(writer: writer, ackedStore: store)
        manager.channel = channel
    }

    override func tearDown() {
        manager = nil
        store = nil
        channel = nil
        writer = nil
        super.tearDown()
    }

    private let base: UInt64 = 1_700_000_000_000

    private func le(_ v: UInt64, _ n: Int) -> [UInt8] {
        (0..<n).map { UInt8((v >> (8 * UInt64($0))) & 0xFF) }
    }

    private func detected(_ id: Int64, source: UInt8 = 1) -> [UInt8] {
        let payload = le(UInt64(bitPattern: id), 8) + le(base, 8) + le(base + 28_800_000, 8) + [source]
        return [11] + le(UInt64(payload.count), 2) + payload
    }

    /// Sentinel steps record (tag 2, 31 B) used to drain the queue after a batch.
    private func steps(_ id: Int64) -> [UInt8] {
        let payload = le(UInt64(bitPattern: id), 8) + le(50, 4) + le(0, 8) + le(10, 8)
        return [2] + le(UInt64(payload.count), 2) + payload
    }

    private func batch(_ records: [[UInt8]]) -> Data {
        Data([UInt8(records.count)] + records.flatMap { $0 })
    }

    private func hello(nonce: UInt32) {
        manager.handleControlWrite(HealthControlCodec.encode(
            .hello(installNonce: nonce, typeBitmap: 0xFF, cursorRecordId: 0)
        ))
    }

    private func caps(_ recordCaps: UInt32) {
        manager.handleControlWrite(HealthControlCodec.encode(.caps(version: 2, recordCaps: recordCaps, featureCaps: 0)))
    }

    /// Delivers one B6 batch and waits for its ACK, which always includes the sentinel.
    private func deliver(_ data: Data) {
        let ack = expectation(description: "ACK")
        channel.onAck = { ack.fulfill() }
        manager.handleDataWrite(data)
        wait(for: [ack], timeout: 3)
        channel.onAck = nil
    }

    private func deliverWithSentinel(_ records: [[UInt8]]) {
        deliver(batch(records + [steps(999)]))
    }

    private var lastAck: [Int64] { channel.ackBatches.last ?? [] }

    func testNegotiatedPeerSavesAndAcksDetectedSleep() {
        hello(nonce: 1)
        caps(2039)
        deliverWithSentinel([detected(5)])
        XCTAssertEqual(writer.saved.map(\.kind), ["detectedSleep", "steps"])
        XCTAssertEqual(lastAck, [5, 999])
        XCTAssertTrue(store.contains(5, for: 1))
    }

    func testReplyEchoesIntersectionForTwoTwoOffer() throws {
        let offer = try XCTUnwrap(WireFixtures.load().first { $0.name == "2.2 watch offers detected sleep" })
        let expected = try XCTUnwrap(WireFixtures.load().first { $0.name == "2.2 phone accepts detected sleep" })
        hello(nonce: 1)
        manager.handleControlWrite(WireFixtures.bytes(hex: offer.hex))
        XCTAssertEqual(channel.capsReplies, [WireFixtures.bytes(hex: expected.hex)])
    }

    func testHelloOnlyLegacyPeerHoldsDetectedSleepButSavesOtherRecords() {
        hello(nonce: 1)
        deliverWithSentinel([detected(5)])
        XCTAssertEqual(writer.saved.map(\.kind), ["steps"])
        XCTAssertEqual(lastAck, [999])
        XCTAssertFalse(store.contains(5, for: 1))
    }

    func testTwoOneOfferHoldsDetectedSleep() {
        hello(nonce: 1)
        caps(1015)
        deliverWithSentinel([detected(5)])
        XCTAssertEqual(writer.saved.map(\.kind), ["steps"])
        XCTAssertEqual(lastAck, [999])
    }

    func testHeldRecordIsSavedOnlyAfterNewAgreedHandshake() {
        hello(nonce: 1)
        caps(1015)
        deliverWithSentinel([detected(5)])
        manager.resetLink()
        hello(nonce: 1)
        caps(2039)
        deliverWithSentinel([detected(5)])
        XCTAssertEqual(writer.saved.filter { $0.kind == "detectedSleep" }.map(\.recordId), [5])
        XCTAssertEqual(lastAck, [5, 999])
    }

    func testDeniedSleepIsNotSavedOrAckedWhileOtherMetricsContinue() {
        writer.denied = [.sleep]
        hello(nonce: 1)
        caps(2039)
        deliverWithSentinel([detected(5)])
        XCTAssertEqual(writer.saved.map(\.kind), ["steps"])
        XCTAssertEqual(lastAck, [999])
        XCTAssertFalse(store.contains(5, for: 1))

        writer.denied = []
        deliverWithSentinel([detected(5)])
        XCTAssertEqual(writer.saved.filter { $0.kind == "detectedSleep" }.map(\.recordId), [5])
        XCTAssertEqual(lastAck, [5, 999])
    }

    func testFailedSaveStaysQueuedAndRetrySucceeds() {
        writer.failingRecordIds = [5]
        hello(nonce: 1)
        caps(2039)
        deliverWithSentinel([detected(5)])
        XCTAssertEqual(lastAck, [999])
        XCTAssertFalse(store.contains(5, for: 1))

        writer.failingRecordIds = []
        deliverWithSentinel([detected(5)])
        XCTAssertEqual(lastAck, [5, 999])
        XCTAssertTrue(store.contains(5, for: 1))
    }

    func testReplayedDetectedSleepAcksWithoutSecondSave() {
        hello(nonce: 1)
        caps(2039)
        deliverWithSentinel([detected(5)])
        deliverWithSentinel([detected(5)])
        XCTAssertEqual(writer.saved.filter { $0.kind == "detectedSleep" }.count, 1)
        XCTAssertEqual(channel.ackBatches.map { $0.contains(5) }, [true, true])
    }

    func testGapAfterFailedMiddleRecordAcksOnlySavedIds() {
        writer.failingRecordIds = [11]
        hello(nonce: 1)
        caps(2039)
        deliverWithSentinel([detected(10), detected(11), detected(12)])
        XCTAssertEqual(lastAck, [10, 12, 999])
        XCTAssertTrue(store.contains(10, for: 1))
        XCTAssertFalse(store.contains(11, for: 1))
        XCTAssertTrue(store.contains(12, for: 1))
    }

    func testMalformedDetectedSleepRejectsWholeBatchWithoutAck() {
        hello(nonce: 1)
        caps(2039)
        manager.handleDataWrite(batch([detected(5, source: 2)]))
        deliverWithSentinel([])
        XCTAssertEqual(writer.saved.map(\.kind), ["steps"])
        XCTAssertEqual(lastAck, [999])
    }
}

// MARK: - Sleep nights: day, overlap, nap threshold, detected source, awake, heart rate

final class SleepNightTests: XCTestCase {

    private let nonce: UInt32 = 4_242

    private func calendar(_ identifier: String) -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: identifier)!
        return cal
    }

    private func date(_ cal: Calendar, _ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    private func id(_ n: Int64) -> String { "watch-bridge-\(nonce)-\(n)" }

    private func sleep(_ n: Int64, _ start: Date, _ end: Date, detected: Bool = false) -> HistorySample {
        HistorySample(syncID: id(n), metric: .sleep, start: start, end: end, value: 0,
                      detected: detected, stage: detected ? nil : .light)
    }

    private func awake(_ n: Int64, _ start: Date, _ end: Date) -> HistorySample {
        HistorySample(syncID: id(n), metric: .awake, start: start, end: end, value: 0)
    }

    private func heart(_ n: Int64, _ at: Date, bpm: Double) -> HistorySample {
        HistorySample(syncID: id(n), metric: .heartRate, start: at, end: at, value: bpm)
    }

    private func build(_ samples: [HistorySample], _ cal: Calendar) -> [SleepNight] {
        SleepNight.build(samples: samples, nonce: nonce, calendar: cal)
    }

    func testOvernightNightIsFiledUnderWakeDay() {
        let cal = calendar("UTC")
        let nights = build([sleep(1, date(cal, 2026, 6, 1, 23), date(cal, 2026, 6, 2, 7))], cal)
        XCTAssertEqual(nights.count, 1)
        XCTAssertEqual(nights.first?.day, date(cal, 2026, 6, 2))
        XCTAssertEqual(nights.first?.duration, 8 * 3600)
    }

    func testOverlappingSpansCountOnceInDuration() {
        let cal = calendar("UTC")
        let nights = build([
            sleep(1, date(cal, 2026, 6, 1, 22), date(cal, 2026, 6, 2, 2)),
            sleep(2, date(cal, 2026, 6, 2, 1), date(cal, 2026, 6, 2, 5)),
        ], cal)
        XCTAssertEqual(nights.first?.intervals.count, 1)
        XCTAssertEqual(nights.first?.duration, 7 * 3600)
    }

    func testTouchingSpansMergeIntoOneInterval() {
        let cal = calendar("UTC")
        let nights = build([
            sleep(1, date(cal, 2026, 6, 1, 22), date(cal, 2026, 6, 2, 1)),
            sleep(2, date(cal, 2026, 6, 2, 1), date(cal, 2026, 6, 2, 5)),
        ], cal)
        XCTAssertEqual(nights.first?.intervals.count, 1)
    }

    func testGapUnderMergeThresholdKeepsOneNightWithSeparateIntervals() {
        let cal = calendar("UTC")
        let nights = build([
            sleep(1, date(cal, 2026, 6, 1, 22), date(cal, 2026, 6, 2, 0)),
            sleep(2, date(cal, 2026, 6, 2, 1, 40), date(cal, 2026, 6, 2, 5, 40)),
        ], cal)
        XCTAssertEqual(nights.count, 1)
        XCTAssertEqual(nights.first?.intervals.count, 2)
        XCTAssertEqual(nights.first?.duration, 6 * 3600)
    }

    func testNapUnderThreeHoursIsExcluded() {
        let cal = calendar("UTC")
        XCTAssertTrue(build([sleep(1, date(cal, 2026, 6, 2, 13), date(cal, 2026, 6, 2, 15))], cal).isEmpty)
    }

    func testGapOverThresholdSeparatesClustersAndNapClusterIsDropped() {
        let cal = calendar("UTC")
        let nights = build([
            sleep(1, date(cal, 2026, 6, 2, 1), date(cal, 2026, 6, 2, 2)),
            sleep(2, date(cal, 2026, 6, 2, 4, 10), date(cal, 2026, 6, 2, 8, 10)),
        ], cal)
        XCTAssertEqual(nights.count, 1)
        XCTAssertEqual(nights.first?.intervals.map(\.start), [date(cal, 2026, 6, 2, 4, 10)])
    }

    func testDetectedFlagRequiresEverySpanToBeDetected() {
        let cal = calendar("UTC")
        let allDetected = build([sleep(1, date(cal, 2026, 6, 1, 23), date(cal, 2026, 6, 2, 7), detected: true)], cal)
        XCTAssertEqual(allDetected.first?.detected, true)
        XCTAssertEqual(allDetected.first?.stages, [])
        let mixed = build([
            sleep(1, date(cal, 2026, 6, 1, 23), date(cal, 2026, 6, 2, 2), detected: true),
            sleep(2, date(cal, 2026, 6, 2, 2), date(cal, 2026, 6, 2, 7)),
        ], cal)
        XCTAssertEqual(mixed.first?.detected, false)
        XCTAssertEqual(mixed.first?.sourceKind, .mixed)
        XCTAssertEqual(mixed.first?.stages.map(\.stage), [.light])
    }

    func testSpansFromAnotherInstallAreIgnored() {
        let cal = calendar("UTC")
        let foreign = HistorySample(syncID: "watch-bridge-9999-1", metric: .sleep,
                                    start: date(cal, 2026, 6, 1, 23), end: date(cal, 2026, 6, 2, 7), value: 0)
        XCTAssertTrue(build([foreign], cal).isEmpty)
    }

    func testMalformedIdentifiersAreIgnored() {
        let cal = calendar("UTC")
        let start = date(cal, 2026, 6, 1, 23), end = date(cal, 2026, 6, 2, 7)
        for syncID in ["watch-bridge-\(nonce)-0", "watch-bridge-\(nonce)-01"] {
            let sample = HistorySample(syncID: syncID, metric: .sleep, start: start, end: end, value: 0)
            XCTAssertTrue(build([sample], cal).isEmpty, syncID)
        }
    }

    func testAwakeMinutesAreClippedToNightWindowAndNilWithoutSamples() {
        let cal = calendar("UTC")
        let bare = build([sleep(1, date(cal, 2026, 6, 1, 23), date(cal, 2026, 6, 2, 7))], cal)
        XCTAssertNil(bare.first?.awakeMinutes)

        let withAwake = build([
            sleep(1, date(cal, 2026, 6, 1, 23), date(cal, 2026, 6, 2, 7)),
            awake(2, date(cal, 2026, 6, 1, 22, 30), date(cal, 2026, 6, 1, 23, 20)),
            awake(3, date(cal, 2026, 6, 2, 3), date(cal, 2026, 6, 2, 3, 15)),
        ], cal)
        XCTAssertEqual(withAwake.first?.awakeMinutes ?? -1, 20 + 15, accuracy: 1e-9)
    }

    func testHeartRateKeepsOnlyPositiveFiniteSamplesInsideAsleepSpans() {
        let cal = calendar("UTC")
        let nights = build([
            sleep(1, date(cal, 2026, 6, 1, 23), date(cal, 2026, 6, 2, 7)),
            heart(2, date(cal, 2026, 6, 2, 3), bpm: 52),
            heart(3, date(cal, 2026, 6, 1, 22), bpm: 70),
            heart(4, date(cal, 2026, 6, 2, 5), bpm: 0),
            heart(5, date(cal, 2026, 6, 2, 6), bpm: .nan),
            heart(6, date(cal, 2026, 6, 2, 1), bpm: 60),
        ], cal)
        XCTAssertEqual(nights.first?.heart.map(\.value), [60, 52])
    }

    func testMeasuredAwakeExcludesDetectedSleepAndHeartAcrossAllSummaries() throws {
        let cal = calendar("UTC")
        let start = date(cal, 2026, 6, 1, 23), end = date(cal, 2026, 6, 2, 7)
        let gap = date(cal, 2026, 6, 2, 3)
        let detected = sleep(1, start, end, detected: true)
        let samples = [detected, detected, awake(2, gap, gap.addingTimeInterval(1200)),
                       awake(3, gap.addingTimeInterval(600), gap.addingTimeInterval(1800)),
                       heart(4, gap, bpm: 70), heart(5, gap.addingTimeInterval(1800), bpm: 55),
                       heart(6, end, bpm: 88), HistorySample(syncID: "watch-bridge-9999-9", metric: .awake,
                                                            start: start, end: end, value: 0)]
        let night = try XCTUnwrap(build(samples, cal).first)
        XCTAssertEqual(night.duration, 7.5 * 3600)
        XCTAssertEqual(night.awakeMinutes, 30)
        XCTAssertEqual(night.heart.map(\.value), [55])
        XCTAssertNil(night.nearestHeart(to: gap.addingTimeInterval(1799)))
        XCTAssertEqual(night.nearestHeart(to: gap.addingTimeInterval(1800))?.value, 55)
        XCTAssertNil(night.nearestHeart(to: gap.addingTimeInterval(2401)))
        let days = HistorySummary.buckets(samples, nonce: nonce, metric: .sleep,
            interval: DateInterval(start: start, end: end), calendar: cal)
        XCTAssertEqual(days.compactMap(\.value), [1, 6.5])
    }

    func testDaylightSavingSpringForwardKeepsAbsoluteDurationAndWakeDay() {
        let cal = calendar("America/New_York")
        // 2026-03-08 clocks move forward at 02:00. 23:00 EST to 07:00 EDT is 7 real hours.
        let nights = build([sleep(1, date(cal, 2026, 3, 7, 23), date(cal, 2026, 3, 8, 7))], cal)
        XCTAssertEqual(nights.first?.day, date(cal, 2026, 3, 8))
        XCTAssertEqual(nights.first?.duration ?? 0, 7 * 3600, accuracy: 1)
    }

    func testDaylightSavingFallBackKeepsAbsoluteDuration() {
        let cal = calendar("America/New_York")
        // 2026-11-01 clocks move back at 02:00. 23:00 EDT to 07:00 EST is 9 real hours.
        let nights = build([sleep(1, date(cal, 2026, 10, 31, 23), date(cal, 2026, 11, 1, 7))], cal)
        XCTAssertEqual(nights.first?.day, date(cal, 2026, 11, 1))
        XCTAssertEqual(nights.first?.duration ?? 0, 9 * 3600, accuracy: 1)
    }

    func testHeartRateWindowUsesAbsoluteTimeAcrossDst() {
        let cal = calendar("America/New_York")
        let nights = build([
            sleep(1, date(cal, 2026, 3, 7, 23), date(cal, 2026, 3, 8, 7)),
            heart(2, date(cal, 2026, 3, 8, 3), bpm: 55),
        ], cal)
        XCTAssertEqual(nights.first?.heart.map(\.value), [55])
    }
}
