import XCTest
import HealthKit
@testable import AncsBridge

/// Byte-level tests for the health bridge TLV codec. Bytes are constructed
/// by hand (not via a shared encoder) so a framing regression on either side
/// of the wire fails loudly here.
final class HealthTLVTests: XCTestCase {

    private struct TestWriter {
        var data = Data()
        mutating func u8(_ v: UInt8) { data.append(v) }
        mutating func u16(_ v: UInt16) { for b in 0..<2 { data.append(UInt8((v >> (8 * b)) & 0xFF)) } }
        mutating func u32(_ v: UInt32) { for b in 0..<4 { data.append(UInt8((v >> (8 * b)) & 0xFF)) } }
        mutating func u64(_ v: UInt64) { for b in 0..<8 { data.append(UInt8((v >> (8 * b)) & 0xFF)) } }
        mutating func i32(_ v: Int32) { u32(UInt32(bitPattern: v)) }
        mutating func f32(_ v: Float32) { u32(v.bitPattern) }
    }

    private func batch(_ recordCount: UInt8, _ buildRecords: (inout TestWriter) -> Void) -> Data {
        var w = TestWriter()
        w.u8(recordCount)
        buildRecords(&w)
        return w.data
    }

    private func record(_ w: inout TestWriter, type: UInt8, id: Int64, payload: (inout TestWriter) -> Void) {
        var pw = TestWriter()
        pw.u64(UInt64(bitPattern: id))
        payload(&pw)
        w.u8(type)
        w.u16(UInt16(pw.data.count))
        w.data.append(pw.data)
    }

    // MARK: - Record decoding

    func testLargeAckIsSplitWithoutGaps() throws {
        let ids = (1...101).map(Int64.init)
        let messages = HealthControlCodec.encodeAcks(ids)
        XCTAssertEqual(messages.count, 6)
        var actual = [Int64]()
        for data in messages {
            guard case .ack(let chunk) = try HealthControlCodec.decode(data) else { return XCTFail() }
            XCTAssertLessThanOrEqual(chunk.count, 20)
            actual += chunk
        }
        XCTAssertEqual(actual, ids)
    }

    func testActivityFramingRejectsTruncationAndPadding() {
        for tag: UInt8 in [9, 10] {
            let data = batch(1) { w in
                record(&w, type: tag, id: 7) { p in
                    p.u32(3); p.u64(100); p.u64(200)
                }
            }
            XCTAssertThrowsError(try HealthTLVDecoder.decodeBatch(data.dropLast()))
            var padded = data + Data([0])
            XCTAssertThrowsError(try HealthTLVDecoder.decodeBatch(padded))
            padded[2] = 29
            XCTAssertThrowsError(try HealthTLVDecoder.decodeBatch(padded))
        }
    }

    func testDecodeHeartRate() throws {
        let data = batch(1) { w in
            record(&w, type: 1, id: 42) { p in
                p.u16(72)
                p.u64(1_728_000_000_000)
            }
        }
        let records = try HealthTLVDecoder.decodeBatch(data)
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records[0].recordId, 42)
        XCTAssertEqual(records[0].type, .heartRate)
        guard case .heartRate(let bpm, let startMs) = records[0].payload else { return XCTFail("wrong payload") }
        XCTAssertEqual(bpm, 72)
        XCTAssertEqual(startMs, 1_728_000_000_000)
    }

    func testDecodeSteps() throws {
        let data = batch(1) { w in
            record(&w, type: 2, id: 7) { p in
                p.u32(8_500)
                p.u64(100)
                p.u64(200)
            }
        }
        let records = try HealthTLVDecoder.decodeBatch(data)
        guard case .steps(let count, let startMs, let endMs) = try XCTUnwrap(records.first).payload else { return XCTFail() }
        XCTAssertEqual(count, 8_500)
        XCTAssertEqual(startMs, 100)
        XCTAssertEqual(endMs, 200)
    }

    func testDecodeFloors() throws {
        let data = batch(1) { w in
            record(&w, type: 9, id: 7) { p in
                p.u32(8_500)
                p.u64(100)
                p.u64(200)
            }
        }
        let records = try HealthTLVDecoder.decodeBatch(data)
        guard case .floors(let count, let startMs, let endMs) = try XCTUnwrap(records.first).payload else { return XCTFail() }
        XCTAssertEqual(count, 8_500)
        XCTAssertEqual(startMs, 100)
        XCTAssertEqual(endMs, 200)
    }

    func testDecodeDistanceCm() throws {
        let data = batch(1) { w in
            record(&w, type: 10, id: 7) { p in
                p.u32(8_500)
                p.u64(100)
                p.u64(200)
            }
        }
        let records = try HealthTLVDecoder.decodeBatch(data)
        guard case .distanceCm(let count, let startMs, let endMs) = try XCTUnwrap(records.first).payload else { return XCTFail() }
        XCTAssertEqual(count, 8_500)
        XCTAssertEqual(startMs, 100)
        XCTAssertEqual(endMs, 200)
    }

    /// Explicit bytes (not built via TestWriter) so the wire layout is pinned
    /// independently. Paired with HealthTlvTest.floorsAndDistanceGoldenBytes
    /// (Kotlin): both are 31 bytes, payload 28 B, LE.
    func testFloorsAndDistanceGoldenBytesPairWithKotlin() throws {
        let floors = Data([
            0x09, 0x1C, 0x00,
            0x07, 0, 0, 0, 0, 0, 0, 0,        // id 7
            0x03, 0, 0, 0,                     // 3 flights (whole)
            0x64, 0, 0, 0, 0, 0, 0, 0,        // start 100
            0xC8, 0, 0, 0, 0, 0, 0, 0,        // end 200
        ])
        XCTAssertEqual(floors.count, 31)
        let floorRecords = try HealthTLVDecoder.decodeBatch(Data([0x01]) + floors)
        XCTAssertEqual(floorRecords.first?.recordId, 7)
        guard case .floors(let fCount, let fStart, let fEnd) = try XCTUnwrap(floorRecords.first).payload else {
            return XCTFail("expected floors")
        }
        XCTAssertEqual(fCount, 3)
        XCTAssertEqual(fStart, 100)
        XCTAssertEqual(fEnd, 200)

        let distance = Data([
            0x0A, 0x1C, 0x00,
            0x07, 0, 0, 0, 0, 0, 0, 0,        // id 7
            0x39, 0x30, 0x00, 0x00,            // 12345 cm
            0x64, 0, 0, 0, 0, 0, 0, 0,
            0xC8, 0, 0, 0, 0, 0, 0, 0,
        ])
        XCTAssertEqual(distance.count, 31)
        let distanceRecords = try HealthTLVDecoder.decodeBatch(Data([0x01]) + distance)
        guard case .distanceCm(let dCount, _, _) = try XCTUnwrap(distanceRecords.first).payload else {
            return XCTFail("expected distanceCm")
        }
        XCTAssertEqual(dCount, 12_345)
    }

    func testDecodeSleep() throws {
        let data = batch(1) { w in
            record(&w, type: 3, id: 9) { p in
                p.u8(2)  // deep
                p.u64(100)
                p.u64(4600)
            }
        }
        let records = try HealthTLVDecoder.decodeBatch(data)
        guard case .sleep(let stage, let startMs, let endMs) = try XCTUnwrap(records.first).payload else { return XCTFail() }
        XCTAssertEqual(stage, 2)
        XCTAssertEqual(startMs, 100)
        XCTAssertEqual(endMs, 4600)
    }

    func testDecodeSleepSummary() throws {
        let data = batch(1) { w in
            record(&w, type: 4, id: 10) { p in
                p.u64(0)
                p.u64(28_800_000)
                p.u8(3)
                p.u8(1); p.u32(320)  // light 320 min
                p.u8(2); p.u32(90)   // deep 90 min
                p.u8(3); p.u32(60)   // REM 60 min
            }
        }
        let records = try HealthTLVDecoder.decodeBatch(data)
        guard case .sleepSummary(let startMs, let endMs, let stages) = try XCTUnwrap(records.first).payload else { return XCTFail() }
        XCTAssertEqual(startMs, 0)
        XCTAssertEqual(endMs, 28_800_000)
        XCTAssertEqual(stages.map(\.stage), [1, 2, 3])
        XCTAssertEqual(stages.map(\.minutes), [320, 90, 60])
    }

    func testDecodeWorkoutHeader() throws {
        let data = batch(1) { w in
            record(&w, type: 5, id: 11) { p in
                p.u8(0)          // running
                p.u64(1000)
                p.u64(1_900_000)
                p.u32(30)        // active minutes
                p.u16(2_450)     // 245.0 kcal
                p.u32(5_200)     // meters
                p.u16(150)
                p.u16(178)
                p.u16(240)       // 240 HR stream records expected
                p.u16(900)       // 900 GPS records expected
            }
        }
        let records = try HealthTLVDecoder.decodeBatch(data)
        guard case .workoutHeader(let header) = try XCTUnwrap(records.first).payload else { return XCTFail() }
        XCTAssertEqual(header.activityType, 0)
        XCTAssertEqual(header.startMs, 1000)
        XCTAssertEqual(header.endMs, 1_900_000)
        XCTAssertEqual(header.activeMinutes, 30)
        XCTAssertEqual(header.caloriesTenths, 2_450)
        XCTAssertEqual(header.distanceMeters, 5_200)
        XCTAssertEqual(header.avgHeartRate, 150)
        XCTAssertEqual(header.maxHeartRate, 178)
        XCTAssertEqual(header.hrSampleCount, 240)
        XCTAssertEqual(header.gpsPointCount, 900)
    }

    func testDecodeWorkoutHrStream() throws {
        let data = batch(1) { w in
            record(&w, type: 6, id: 12) { p in
                p.u8(2)
                p.u64(5_000); p.u16(120)
                p.u64(5_100); p.u16(124)
            }
        }
        let records = try HealthTLVDecoder.decodeBatch(data)
        guard case .workoutHrStream(let samples) = try XCTUnwrap(records.first).payload else { return XCTFail() }
        XCTAssertEqual(samples.count, 2)
        XCTAssertEqual(samples[0].timestampMs, 5_000)
        XCTAssertEqual(samples[0].bpm, 120)
        XCTAssertEqual(samples[1].bpm, 124)
    }

    func testDecodeWorkoutGps() throws {
        let data = batch(1) { w in
            record(&w, type: 7, id: 13) { p in
                p.u8(1)
                p.i32(5_250_000_00)   // 52.5 N
                p.i32(1_310_000_00)   // 13.1 E
                p.f32(42.5)
                p.u64(9_000)
            }
        }
        let records = try HealthTLVDecoder.decodeBatch(data)
        guard case .workoutGps(let points) = try XCTUnwrap(records.first).payload else { return XCTFail() }
        XCTAssertEqual(points.count, 1)
        XCTAssertEqual(points[0].latitudeE7, 5_250_000_00)
        XCTAssertEqual(points[0].longitudeE7, 1_310_000_00)
        XCTAssertEqual(points[0].altitudeMeters, 42.5)
        XCTAssertEqual(points[0].timestampMs, 9_000)
    }

    func testDecodeBattery() throws {
        let data = batch(1) { w in
            record(&w, type: 8, id: 14) { p in
                p.u8(83)
                p.u64(777)
            }
        }
        let records = try HealthTLVDecoder.decodeBatch(data)
        guard case .battery(let percent, let timestampMs) = try XCTUnwrap(records.first).payload else { return XCTFail() }
        XCTAssertEqual(percent, 83)
        XCTAssertEqual(timestampMs, 777)
    }

    func testDecodeMultiRecordBatch() throws {
        let data = batch(3) { w in
            record(&w, type: 1, id: 1) { p in p.u16(60); p.u64(10) }
            record(&w, type: 2, id: 2) { p in p.u32(100); p.u64(0); p.u64(50) }
            record(&w, type: 8, id: 3) { p in p.u8(90); p.u64(20) }
        }
        let records = try HealthTLVDecoder.decodeBatch(data)
        XCTAssertEqual(records.map(\.recordId), [1, 2, 3])
        XCTAssertEqual(records.map(\.type), [.heartRate, .steps, .battery])
    }

    // MARK: - Error paths

    func testEmptyBatchThrows() {
        XCTAssertThrowsError(try HealthTLVDecoder.decodeBatch(Data()))
    }

    func testZeroCountThrows() {
        XCTAssertThrowsError(try HealthTLVDecoder.decodeBatch(Data([0])))
    }

    func testTruncatedPayloadThrows() {
        // Declares a 2-record batch but supplies 1 record
        var w = TestWriter()
        w.u8(2)
        record(&w, type: 1, id: 1) { p in p.u16(60); p.u64(10) }
        XCTAssertThrowsError(try HealthTLVDecoder.decodeBatch(w.data))
    }

    func testPayloadLengthLargerThanActualThrows() {
        // Declares payload len 50 for a 10-byte payload
        var w = TestWriter()
        w.u8(1)
        var pw = TestWriter()
        pw.u64(1)
        pw.u16(60)
        pw.u64(10)
        w.u8(1)
        w.u16(50)
        w.data.append(pw.data)
        XCTAssertThrowsError(try HealthTLVDecoder.decodeBatch(w.data))
    }

    func testUnknownRecordTypeThrows() {
        var w = TestWriter()
        w.u8(1)
        var pw = TestWriter()
        pw.u64(1)
        w.u8(99)
        w.u16(UInt16(pw.data.count))
        w.data.append(pw.data)
        XCTAssertThrowsError(try HealthTLVDecoder.decodeBatch(w.data)) { error in
            XCTAssertEqual(error as? HealthTLVError, .unknownRecordType(99))
        }
    }

    // MARK: - Control codec roundtrips

    func testControlHelloRoundtrip() throws {
        let encoded = HealthControlCodec.encode(.hello(installNonce: 0xDEADBEEF, typeBitmap: 0b0000_1111, cursorRecordId: 4242))
        let decoded = try HealthControlCodec.decode(encoded)
        guard case .hello(let nonce, let bitmap, let cursor) = decoded else { return XCTFail() }
        XCTAssertEqual(nonce, 0xDEADBEEF)
        XCTAssertEqual(bitmap, 0b0000_1111)
        XCTAssertEqual(cursor, 4242)
    }

    func testControlAckRoundtrip() throws {
        let encoded = HealthControlCodec.encode(.ack(recordIds: [10, 11, 12, 999]))
        let decoded = try HealthControlCodec.decode(encoded)
        guard case .ack(let ids) = decoded else { return XCTFail() }
        XCTAssertEqual(ids, [10, 11, 12, 999])
    }

    func testControlTimeSyncRoundtrip() throws {
        let encoded = HealthControlCodec.encode(.timeSync(epochMs: 1_728_000_000_123))
        let decoded = try HealthControlCodec.decode(encoded)
        guard case .timeSync(let epochMs) = decoded else { return XCTFail() }
        XCTAssertEqual(epochMs, 1_728_000_000_123)
    }

    func testControlPingPongRoundtrip() throws {
        let ping = try HealthControlCodec.decode(HealthControlCodec.encode(.ping))
        guard case .ping = ping else { return XCTFail("expected ping") }
        let pong = try HealthControlCodec.decode(HealthControlCodec.encode(.pong))
        guard case .pong = pong else { return XCTFail("expected pong") }
    }

    func testControlBadMessageThrows() {
        XCTAssertThrowsError(try HealthControlCodec.decode(Data([0xFF])))
    }

    // MARK: - Remote trigger control messages

    func testTriggerListGoldenBytes() throws {
        let triggers = [
            RemoteTrigger(index: 0, kind: 0, payload: "com.spotify.music"),
            RemoteTrigger(index: 1, kind: 1, payload: "babydaybook://log/feeding")
        ]
        let encoded = HealthControlCodec.encode(.triggerList(triggers: triggers))

        var expected = TestWriter()
        expected.u8(0x06)
        expected.u8(2)
        expected.u8(0); expected.u8(0)
        let pkg = Array("com.spotify.music".utf8)
        expected.u16(UInt16(pkg.count)); expected.data.append(contentsOf: pkg)
        expected.u8(1); expected.u8(1)
        let uri = Array("babydaybook://log/feeding".utf8)
        expected.u16(UInt16(uri.count)); expected.data.append(contentsOf: uri)
        XCTAssertEqual(encoded, expected.data)

        guard case .triggerList(let decoded) = try HealthControlCodec.decode(encoded) else {
            return XCTFail("expected triggerList")
        }
        XCTAssertEqual(decoded, triggers)
    }

    func testTriggerFireAndResultGoldenBytes() throws {
        let fire = HealthControlCodec.encode(.triggerFire(index: 1))
        XCTAssertEqual(fire, Data([0x07, 1]))
        if case .triggerFire(let index) = try HealthControlCodec.decode(fire) {
            XCTAssertEqual(index, 1)
        } else {
            XCTFail("expected triggerFire")
        }

        let result = HealthControlCodec.encode(.triggerResult(index: 1, result: 3))
        XCTAssertEqual(result, Data([0x08, 1, 3]))
        if case .triggerResult(let index, let code) = try HealthControlCodec.decode(result) {
            XCTAssertEqual(index, 1)
            XCTAssertEqual(code, 3)
        } else {
            XCTFail("expected triggerResult")
        }
    }

    func testRejectsTruncatedTriggerList() {
        let encoded = HealthControlCodec.encode(
            .triggerList(triggers: [RemoteTrigger(index: 0, kind: 0, payload: "com.x")])
        )
        let truncated = encoded.prefix(encoded.count - 2)
        XCTAssertThrowsError(try HealthControlCodec.decode(truncated))
    }

    // MARK: - Watch app list control messages

    func testAppListSingleChunkGoldenBytes() throws {
        let apps = [
            RemoteAppInfo(packageName: "com.spotify.music", label: "Spotify", standalone: true),
            RemoteAppInfo(packageName: "com.drillyapps.babydaybook", label: "Baby Daybook", standalone: false)
        ]
        let encoded = HealthControlCodec.encode(.appList(chunkIndex: 0, isFinal: true, entries: apps))

        var expected = TestWriter()
        expected.u8(0x0A)
        expected.u8(0)
        expected.u8(1)
        let pkg = Array("com.spotify.music".utf8)
        expected.u16(UInt16(pkg.count)); expected.data.append(contentsOf: pkg)
        let label = Array("Spotify".utf8)
        expected.u16(UInt16(label.count)); expected.data.append(contentsOf: label)
        expected.u8(1) // standalone
        let bdb = Array("com.drillyapps.babydaybook".utf8)
        expected.u16(UInt16(bdb.count)); expected.data.append(contentsOf: bdb)
        let bdbLabel = Array("Baby Daybook".utf8)
        expected.u16(UInt16(bdbLabel.count)); expected.data.append(contentsOf: bdbLabel)
        expected.u8(0) // not standalone
        XCTAssertEqual(encoded, expected.data)

        guard case .appList(let chunkIndex, let isFinal, let decoded) = try HealthControlCodec.decode(encoded) else {
            return XCTFail("expected appList")
        }
        XCTAssertEqual(chunkIndex, 0)
        XCTAssertTrue(isFinal)
        XCTAssertEqual(decoded, apps)
        XCTAssertTrue(decoded[0].standalone)
        XCTAssertFalse(decoded[1].standalone)
    }

    func testAppListAssemblerReassemblyAndReset() {
        var assembler = AppListAssembler()
        let a = RemoteAppInfo(packageName: "com.a", label: "A")
        let b = RemoteAppInfo(packageName: "com.b", label: "B")
        let c = RemoteAppInfo(packageName: "com.c", label: "C")

        // Fresh assembler expects chunk 0; a mid-sequence chunk resets.
        XCTAssertEqual(assembler.feed(chunkIndex: 1, isFinal: false, entries: [a]), .reset)

        // Normal reassembly: 0 (partial) → 1 (final).
        XCTAssertEqual(assembler.feed(chunkIndex: 0, isFinal: false, entries: [a, b]), .accumulated)
        XCTAssertEqual(assembler.feed(chunkIndex: 1, isFinal: true, entries: [c]), .complete([a, b, c]))

        // A new list can start again from 0 after completion.
        XCTAssertEqual(assembler.feed(chunkIndex: 0, isFinal: true, entries: [a]), .complete([a]))

        // Sequence break mid-assembly discards the partial list.
        XCTAssertEqual(assembler.feed(chunkIndex: 0, isFinal: false, entries: [a, b]), .accumulated)
        XCTAssertEqual(assembler.feed(chunkIndex: 5, isFinal: false, entries: [c]), .reset)
        XCTAssertEqual(assembler.feed(chunkIndex: 0, isFinal: true, entries: [c]), .complete([c]))
    }

    func testRejectsMalformedAppList() throws {
        // Truncated entry: cut inside the label bytes
        let encoded = HealthControlCodec.encode(
            .appList(chunkIndex: 0, isFinal: true,
                     entries: [RemoteAppInfo(packageName: "com.spotify.music", label: "Spotify", standalone: true)])
        )
        let truncated = encoded.prefix(encoded.count - 3)
        XCTAssertThrowsError(try HealthControlCodec.decode(truncated))

        // The standalone byte is REQUIRED: an old-format entry (no trailing byte) is malformed
        var oldFormat = TestWriter()
        oldFormat.u8(0x0A)
        oldFormat.u8(0)
        oldFormat.u8(1)
        let pkg = Array("com.spotify.music".utf8)
        oldFormat.u16(UInt16(pkg.count)); oldFormat.data.append(contentsOf: pkg)
        let label = Array("Spotify".utf8)
        oldFormat.u16(UInt16(label.count)); oldFormat.data.append(contentsOf: label)
        XCTAssertThrowsError(try HealthControlCodec.decode(oldFormat.data))

        // APP_LIST_REQ must have an empty body
        let req = HealthControlCodec.encode(.appListReq)
        XCTAssertEqual(req, Data([0x09]))
        XCTAssertThrowsError(try HealthControlCodec.decode(Data([0x09, 0x00])))
        guard case .appListReq = try HealthControlCodec.decode(req) else {
            return XCTFail("expected appListReq")
        }
    }
}

/// Persisted ACK state keyed by installation nonce and record ID.
final class AckedRecordsStoreTests: XCTestCase {

    private func tempDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("acked-store-tests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: url)
        }
        return url
    }

    func testNothingContainedInFreshStore() {
        let store = AckedRecordsStore(directory: tempDirectory())
        XCTAssertFalse(store.contains(1234, for: 1))
    }

    func testPersistenceFailureDoesNotAcknowledgeInMemory() throws {
        let dir = tempDirectory()
        try Data([1]).write(to: dir) // a file cannot contain the ACK state file
        let store = AckedRecordsStore(directory: dir)
        XCTAssertFalse(store.record([100, 102], for: 3))
        XCTAssertFalse(store.contains(100, for: 3))
    }

    func testRecordedIdsPersistAcrossInstances() {
        let dir = tempDirectory()
        let store = AckedRecordsStore(directory: dir)
        XCTAssertTrue(store.record([10, 11], for: 5))
        XCTAssertTrue(store.contains(10, for: 5))
        XCTAssertTrue(store.contains(11, for: 5))

        let reloaded = AckedRecordsStore(directory: dir)
        XCTAssertTrue(reloaded.contains(10, for: 5))
        XCTAssertTrue(reloaded.contains(11, for: 5))
        XCTAssertFalse(reloaded.contains(12, for: 5))
    }

    func testExactIdArrayMigrationPreservesGapsAndInstallScope() throws {
        let dir = tempDirectory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("health-saved-record-ids.json")
        try Data(#"{"1":[100,102],"2":[101]}"#.utf8).write(to: url)
        let store = AckedRecordsStore(directory: dir)
        XCTAssertTrue(store.contains(102, for: 1))
        XCTAssertFalse(store.contains(101, for: 1))
        XCTAssertTrue(store.contains(101, for: 2))
        let migrated = try JSONDecoder().decode([UInt32: IndexSet].self, from: Data(contentsOf: url))
        XCTAssertEqual(migrated[1], IndexSet([100, 102]))
        XCTAssertEqual(migrated[2], IndexSet([101]))
    }

    /// Replay: a batch re-sent after an ACK was lost must be detectable.
    func testReplayedIdsAreDetected() {
        let store = AckedRecordsStore(directory: tempDirectory())
        XCTAssertTrue(store.record([1, 2, 3], for: 7))
        XCTAssertTrue(store.contains(2, for: 7))
        XCTAssertFalse(store.contains(4, for: 7))
    }

    /// Ids are never inferred from a neighbouring id: only explicitly recorded
    /// ids count as acked.
    func testUnrecordedGapIsNotAcked() {
        let store = AckedRecordsStore(directory: tempDirectory())
        XCTAssertTrue(store.record([1, 3], for: 7))
        XCTAssertFalse(store.contains(2, for: 7))
    }

    /// Reinstall: IDs restart at 1 under a new nonce, so they must not be
    /// suppressed by the old install's records.
    func testInstallNonceIsolation() {
        let dir = tempDirectory()
        let store = AckedRecordsStore(directory: dir)
        XCTAssertTrue(store.record([1, 2], for: 1))
        XCTAssertFalse(store.contains(1, for: 2))
        XCTAssertTrue(store.record([1], for: 2))

        let reloaded = AckedRecordsStore(directory: dir)
        XCTAssertTrue(reloaded.contains(1, for: 1))
        XCTAssertTrue(reloaded.contains(2, for: 1))
        XCTAssertTrue(reloaded.contains(1, for: 2))
        XCTAssertFalse(reloaded.contains(2, for: 2))
    }
}

/// Metadata and unit conversion contract for HealthKitWriter.
final class HealthKitWriterMappingTests: XCTestCase {
    func testRouteRetryReusesCommittedWorkout() async throws {
        enum RouteError: Error { case interrupted, permissionRevoked }
        var canCreate = true
        var committed: Int?
        var creations = 0
        var attempts = 0
        func attempt() async throws {
            try await HealthKitWriter.commitWorkout(existing: { committed }, create: {
                guard canCreate else { throw RouteError.permissionRevoked }
                creations += 1
                committed = 7
                return 7
            }, finishRoute: { workout in
                XCTAssertEqual(workout, 7)
                attempts += 1
                if attempts == 1 { throw RouteError.interrupted }
            })
        }
        do { try await attempt(); XCTFail("Route failure must leave workout unacknowledged") }
        catch RouteError.interrupted { }
        canCreate = false // HR or energy access revoked before retrying just the route
        try await attempt()
        XCTAssertEqual(creations, 1)
        XCTAssertEqual(attempts, 2)
    }

    func testCentimetersConvertToMeters() {
        XCTAssertEqual(HealthKitWriter.meters(fromCentimeters: 12_345), 123.45, accuracy: 1e-9)
        XCTAssertEqual(HealthKitWriter.meters(fromCentimeters: 0), 0, accuracy: 1e-9)
        XCTAssertEqual(HealthKitWriter.meters(fromCentimeters: 3), 0.03, accuracy: 1e-9)
    }

    func testSyncIdentifierDiffersAcrossInstallsForSameRecordId() {
        let a = HealthKitWriter.metadata(for: 7, nonce: 0x0000_0001)[HKMetadataKeySyncIdentifier] as? String
        let b = HealthKitWriter.metadata(for: 7, nonce: 0x0000_0002)[HKMetadataKeySyncIdentifier] as? String
        XCTAssertNotNil(a)
        XCTAssertNotNil(b)
        XCTAssertNotEqual(a, b, "reinstall must not collide with previous install's IDs")
    }

    func testSyncIdentifierStableForSameInstallAndRecord() {
        let a = HealthKitWriter.metadata(for: 7, nonce: 42)[HKMetadataKeySyncIdentifier] as? String
        let b = HealthKitWriter.metadata(for: 7, nonce: 42)[HKMetadataKeySyncIdentifier] as? String
        XCTAssertNotNil(a)
        XCTAssertEqual(a, b, "a replayed record must map to the same identifier")
    }

    func testSyncVersionPresentAndStableOnReplay() {
        let first = HealthKitWriter.metadata(for: 7, nonce: 42)[HKMetadataKeySyncVersion] as? NSNumber
        let replay = HealthKitWriter.metadata(for: 7, nonce: 42)[HKMetadataKeySyncVersion] as? NSNumber
        XCTAssertNotNil(first)
        XCTAssertEqual(first, replay)
    }

    func testSuffixSeparatesCompanionSamplesFromSameRecord() {
        let base = HealthKitWriter.metadata(for: 7, nonce: 42)[HKMetadataKeySyncIdentifier] as? String
        let suffixed = HealthKitWriter.metadata(for: 7, nonce: 42, suffix: "-hr")[HKMetadataKeySyncIdentifier] as? String
        XCTAssertNotEqual(base, suffixed)
    }
}

/// All saves and authorization responses are synthetic.
final class MockHealthKitWriter: HealthKitWriter {
    var authorizationGranted = true
    var denied: Set<HealthMetric> = []
    /// Record IDs whose mocked save reports failure (other records succeed).
    var failingRecordIds: Set<Int64> = []
    var holdNextSave: ((@escaping (Bool) -> Void) -> Void)?
    private(set) var saved: [(kind: String, recordId: Int64)] = []
    private(set) var distanceCountsCm: [UInt32] = []
    private(set) var floorCounts: [UInt32] = []
    private(set) var workouts: [(recordId: Int64, hrSamples: Int)] = []

    override func isAuthorized(_ metric: HealthMetric) -> Bool {
        authorizationGranted && !denied.contains(metric)
    }

    override func requestAuthorization(_ completion: @escaping (Bool) -> Void) {
        completion(authorizationGranted)
    }

    override func writeHeartRate(bpm: UInt16, startMs: Int64, recordId: Int64, nonce: UInt32,
                                 completion: @escaping (Bool) -> Void) {
        mockSave("hr", recordId, completion)
    }

    override func writeSteps(count: UInt32, startMs: Int64, endMs: Int64, recordId: Int64, nonce: UInt32,
                             completion: @escaping (Bool) -> Void) {
        mockSave("steps", recordId, completion)
    }

    override func writeFloors(count: UInt32, startMs: Int64, endMs: Int64, recordId: Int64, nonce: UInt32,
                              completion: @escaping (Bool) -> Void) {
        floorCounts.append(count)
        mockSave("floors", recordId, completion)
    }

    override func writeDistanceCm(count: UInt32, startMs: Int64, endMs: Int64, recordId: Int64, nonce: UInt32,
                                  completion: @escaping (Bool) -> Void) {
        distanceCountsCm.append(count)
        mockSave("distance", recordId, completion)
    }

    override func writeSleep(stage: UInt8, startMs: Int64, endMs: Int64, recordId: Int64, nonce: UInt32,
                             completion: @escaping (Bool) -> Void) {
        mockSave("sleep", recordId, completion)
    }

    override func writeDetectedSleep(startMs: Int64, endMs: Int64, recordId: Int64, nonce: UInt32,
                                     completion: @escaping (Bool) -> Void) {
        mockSave("detectedSleep", recordId, completion)
    }

    override func writeWorkout(header: WorkoutHeader, hrSamples: [(timestampMs: Int64, bpm: UInt16)],
                               gpsPoints: [GpsPoint], recordId: Int64, nonce: UInt32,
                               completion: @escaping (Bool) -> Void) {
        workouts.append((recordId, hrSamples.count))
        mockSave("workout", recordId, completion)
    }

    private func mockSave(_ kind: String, _ recordId: Int64, _ completion: @escaping (Bool) -> Void) {
        saved.append((kind, recordId))
        if let hold = holdNextSave {
            holdNextSave = nil
            hold(completion)
            return
        }
        completion(!failingRecordIds.contains(recordId))
    }
}

/// HealthSyncManager end-to-end with a mocked HealthKit writer and a captured
/// control channel. Covers ACK gating, replay, install separation, flights,
/// distance, and workout completion.
final class HealthSyncManagerMockedSaveTests: XCTestCase {

    private final class CapturingChannel: HealthControlChannel {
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
    }

    private var writer: MockHealthKitWriter!
    private var channel: CapturingChannel!
    private var store: AckedRecordsStore!
    private var manager: HealthSyncManager!

    override func setUp() {
        super.setUp()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sync-tests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        writer = MockHealthKitWriter()
        channel = CapturingChannel()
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

    // MARK: Synthetic wire builders (independent of HealthTLVDecoder)

    private func le(_ v: UInt64, _ n: Int) -> [UInt8] {
        (0..<n).map { UInt8((v >> (8 * UInt64($0))) & 0xFF) }
    }

    private func record(_ type: UInt8, id: Int64, body: [UInt8]) -> [UInt8] {
        let payload = le(UInt64(bitPattern: id), 8) + body
        return [type] + le(UInt64(payload.count), 2) + payload
    }

    private func batch(_ records: [[UInt8]]) -> Data {
        Data([UInt8(records.count)] + records.flatMap { $0 })
    }

    private func steps(id: Int64, count: UInt32, start: UInt64, end: UInt64) -> [UInt8] {
        record(2, id: id, body: le(UInt64(count), 4) + le(start, 8) + le(end, 8))
    }

    private func floors(id: Int64, count: UInt32) -> [UInt8] {
        record(9, id: id, body: le(UInt64(count), 4) + le(100, 8) + le(200, 8))
    }

    private func distance(id: Int64, cm: UInt32) -> [UInt8] {
        record(10, id: id, body: le(UInt64(cm), 4) + le(100, 8) + le(200, 8))
    }

    private func workoutHeader(id: Int64, hrRecords: UInt16, gpsRecords: UInt16) -> [UInt8] {
        var body: [UInt8] = [0]
        body += le(1_000, 8) + le(1_900_000, 8) + le(30, 4)
        body += [UInt8](repeating: 0, count: 10)
        body += le(UInt64(hrRecords), 2) + le(UInt64(gpsRecords), 2)
        return record(5, id: id, body: body)
    }

    private func hrStream(id: Int64, samples: [(UInt64, UInt64)]) -> [UInt8] {
        var body: [UInt8] = [UInt8(samples.count)]
        for (ts, bpm) in samples { body += le(ts, 8) + le(bpm, 2) }
        return record(6, id: id, body: body)
    }

    private func hello(nonce: UInt32) {
        manager.handleControlWrite(HealthControlCodec.encode(
            .hello(installNonce: nonce, typeBitmap: 0xFF, cursorRecordId: 0)
        ))
    }

    private func send(_ data: Data) {
        let ack = expectation(description: "Persisted ACK")
        channel.onAck = { ack.fulfill() }
        manager.handleDataWrite(data)
        wait(for: [ack], timeout: 3)
        channel.onAck = nil
    }

    // MARK: Tests

    func testAckOnlyAfterHealthKitSaves() {
        hello(nonce: 1)
        send(batch([
            record(1, id: 1, body: le(72, 2) + le(1_000, 8)),
            steps(id: 2, count: 500, start: 0, end: 10),
        ]))
        XCTAssertEqual(channel.ackBatches, [[1, 2]])
        XCTAssertEqual(writer.saved.map(\.kind), ["hr", "steps"])
        XCTAssertTrue(store.contains(2, for: 1))
    }

    func testFailedSaveLeavesRetryableGap() {
        writer.failingRecordIds = [101]
        hello(nonce: 1)
        let payload = batch([floors(id: 100, count: 3), steps(id: 101, count: 50, start: 0, end: 10),
                             distance(id: 102, cm: 12345)])
        send(payload)
        XCTAssertEqual(channel.ackBatches, [[100, 102]])
        XCTAssertFalse(store.contains(101, for: 1))
        writer.failingRecordIds = []
        send(payload)
        XCTAssertEqual(channel.ackBatches.last, [100, 101, 102])
        XCTAssertEqual(writer.saved.map(\.recordId), [100, 101, 102, 101])
    }

    func testDeniedStepsDoNotBlockDistance() {
        writer.denied = [.steps]
        hello(nonce: 1)
        send(batch([steps(id: 101, count: 50, start: 0, end: 10), distance(id: 102, cm: 12345)]))
        XCTAssertEqual(writer.saved.map(\.recordId), [102])
        XCTAssertEqual(channel.ackBatches, [[102]])
    }

    func testReplayedBatchIsReackedWithoutRewrite() {
        hello(nonce: 9)
        let payload = batch([steps(id: 1, count: 100, start: 0, end: 5), steps(id: 2, count: 200, start: 5, end: 9)])
        send(payload)
        send(payload)
        XCTAssertEqual(channel.ackBatches, [[1, 2], [1, 2]])
        XCTAssertEqual(writer.saved.count, 2, "replayed ids must not create duplicate HealthKit samples")
    }

    func testRepeatedIdsWithinOneBatchAreSavedOnce() {
        hello(nonce: 42)
        let metric = floors(id: 7, count: 3)
        send(batch([metric, metric]))
        XCTAssertEqual(writer.floorCounts, [3])
        XCTAssertEqual(channel.ackBatches, [[7]])
    }

    func testReinstallNonceDoesNotSuppressReusedIds() {
        hello(nonce: 1)
        send(batch([steps(id: 1, count: 100, start: 0, end: 5)]))

        hello(nonce: 2)
        send(batch([steps(id: 1, count: 300, start: 0, end: 5)]))
        XCTAssertEqual(writer.saved.map(\.recordId), [1, 1])
    }

    func testLateSaveCannotAcknowledgeNewSubscription() throws {
        let started = expectation(description: "Original save started")
        var release: ((Bool) -> Void)?
        writer.holdNextSave = { completion in
            release = completion
            started.fulfill()
        }
        hello(nonce: 1)
        manager.handleDataWrite(batch([floors(id: 7, count: 3)]))
        wait(for: [started], timeout: 3)
        XCTAssertTrue(channel.ackBatches.isEmpty)
        manager.resetLink()
        hello(nonce: 2)
        try XCTUnwrap(release)(true)
        send(batch([floors(id: 8, count: 1)]))
        XCTAssertEqual(channel.ackBatches, [[8]])
        XCTAssertTrue(store.contains(7, for: 1))
        XCTAssertFalse(store.contains(7, for: 2))
    }

    func testFlightsStayWholeThroughWriter() {
        hello(nonce: 1)
        send(batch([floors(id: 4, count: 3)]))
        XCTAssertEqual(writer.floorCounts, [3])
        XCTAssertEqual(channel.ackBatches, [[4]])
    }

    func testDistanceCentimetersPassRawToWriter() {
        hello(nonce: 1)
        send(batch([distance(id: 7, cm: 12_345)]))
        XCTAssertEqual(writer.distanceCountsCm, [12_345])
    }

    /// Declared HR records (2 chunks) gate completion: 3 + 1 samples arrive in
    /// two chunks. Nothing is acked until the second chunk completes the set.
    func testWorkoutWaitsForDeclaredHrChunksThenAcksAll() {
        hello(nonce: 1)
        manager.handleDataWrite(batch([workoutHeader(id: 1, hrRecords: 2, gpsRecords: 0)]))
        manager.handleDataWrite(batch([hrStream(id: 2, samples: [(100, 120), (200, 121), (300, 122)])]))
        manager.handleDataWrite(batch([hrStream(id: 2, samples: [(100, 120), (200, 121), (300, 122)])]))
        // Battery ACK is a barrier for the preceding chunks.
        send(batch([record(8, id: 99, body: [50] + le(400, 8))]))
        XCTAssertEqual(channel.ackBatches, [[99]])
        XCTAssertTrue(writer.workouts.isEmpty)

        send(batch([hrStream(id: 3, samples: [(400, 123)])]))
        XCTAssertEqual(channel.ackBatches, [[99], [1, 2, 3]])
        XCTAssertEqual(writer.workouts.map(\.hrSamples), [4])
    }

    /// Header declaring zero stream records is already complete, so it must be
    /// written and acked on arrival.
    func testHeaderOnlyWorkoutWritesAndAcksImmediately() {
        hello(nonce: 1)
        send(batch([workoutHeader(id: 1, hrRecords: 0, gpsRecords: 0)]))
        XCTAssertEqual(channel.ackBatches, [[1]])
        XCTAssertEqual(writer.workouts.map(\.hrSamples), [0])
    }
}

// MARK: - Shared wire fixtures (docs/health/fixtures/wire-v2.json)

/// Loader for the shared cross-platform wire fixtures. Mirrors
/// wearos-app/app/src/test/.../health/WireFixtures.kt.
enum WireFixtures {

    struct Vector: Decodable {
        let name: String
        let hex: String
        let valid: Bool
        let kind: String
        // Valid caps/capsReply vectors
        let version: UInt16?
        let recordCaps: UInt32?
        let featureCaps: UInt32?
        // Valid hello vectors
        let installNonce: UInt32?
        let typeBitmap: UInt8?
        let cursorRecordId: Int64?
    }

    /// Repo root from this file's location: ios-app/AncsBridgeTests/HealthTLVTests.swift.
    static let repoRoot: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    static let relativePath = "docs/health/fixtures/wire-v2.json"

    static func load() throws -> [Vector] {
        let url = repoRoot.appendingPathComponent(relativePath)
        return try JSONDecoder().decode([Vector].self, from: Data(contentsOf: url))
    }

    static func bytes(hex: String) -> Data {
        var out = Data()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            out.append(UInt8(hex[index..<next], radix: 16)!)
            index = next
        }
        return out
    }
}

/// Fixture-driven HELLO / CAPS / CAPS_REPLY codec checks. Expectations come from
/// docs/health/fixtures/wire-v2.json (shared with HealthCapsFixtureTest.kt).
///
/// Contract: CAPS = 0x0B, CAPS_REPLY = 0x0C, exactly 11 bytes:
/// [cmd][u16 LE version][u32 LE recordCaps][u32 LE featureCaps].
final class HealthCapsFixtureTests: XCTestCase {

    private func vectors() throws -> [WireFixtures.Vector] {
        try WireFixtures.load()
    }

    func testFixtureFileCoversEveryKind() throws {
        let all = try vectors()
        let kinds = Set(all.map(\.kind))
        XCTAssertTrue(kinds.contains("hello"))
        XCTAssertTrue(kinds.contains("caps"))
        XCTAssertTrue(kinds.contains("capsReply"))
        XCTAssertTrue(all.contains { !$0.valid }, "fixtures must include invalid vectors")
    }

    func testValidVectorsDecodeToDocumentedFields() throws {
        for v in try vectors() where v.valid {
            let decoded = try HealthControlCodec.decode(WireFixtures.bytes(hex: v.hex))
            switch (v.kind, decoded) {
            case ("hello", .hello(let nonce, let bitmap, let cursor)):
                XCTAssertEqual(nonce, v.installNonce, v.name)
                XCTAssertEqual(bitmap, v.typeBitmap, v.name)
                XCTAssertEqual(cursor, v.cursorRecordId, v.name)
            case ("caps", .caps(let version, let recordCaps, let featureCaps)):
                XCTAssertEqual(version, v.version, v.name)
                XCTAssertEqual(recordCaps, v.recordCaps, v.name)
                XCTAssertEqual(featureCaps, v.featureCaps, v.name)
            case ("capsReply", .capsReply(let version, let recordCaps, let featureCaps)):
                XCTAssertEqual(version, v.version, v.name)
                XCTAssertEqual(recordCaps, v.recordCaps, v.name)
                XCTAssertEqual(featureCaps, v.featureCaps, v.name)
            default:
                XCTFail("\(v.name): decoded \(decoded) for kind \(v.kind)")
            }
        }
    }

    func testValidVectorsReencodeByteForByte() throws {
        for v in try vectors() where v.valid {
            let expected = WireFixtures.bytes(hex: v.hex)
            let encoded: Data
            switch v.kind {
            case "hello":
                encoded = HealthControlCodec.encode(.hello(installNonce: v.installNonce!,
                                                           typeBitmap: v.typeBitmap!,
                                                           cursorRecordId: v.cursorRecordId!))
            case "caps":
                encoded = HealthControlCodec.encode(.caps(version: v.version!, recordCaps: v.recordCaps!,
                                                          featureCaps: v.featureCaps!))
            case "capsReply":
                encoded = HealthControlCodec.encode(.capsReply(version: v.version!, recordCaps: v.recordCaps!,
                                                               featureCaps: v.featureCaps!))
            default:
                XCTFail("unknown kind \(v.kind) in \(v.name)")
                continue
            }
            XCTAssertEqual(encoded, expected, v.name)
        }
    }

    func testInvalidVectorsAreRejected() throws {
        for v in try vectors() where !v.valid {
            XCTAssertThrowsError(try HealthControlCodec.decode(WireFixtures.bytes(hex: v.hex)), v.name)
        }
    }

    // MARK: Independent golden bytes (derived from the contract, not the encoder)

    func testCapsGoldenBytesAreElevenLittleEndian() {
        // version 2 -> 02 00; recordCaps 0x3F7 -> F7 03 00 00; featureCaps 0 -> 00 00 00 00
        let expected = Data([0x0B, 0x02, 0x00, 0xF7, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        XCTAssertEqual(expected.count, 11)
        XCTAssertEqual(HealthControlCodec.encode(.caps(version: 2, recordCaps: 0x3F7, featureCaps: 0)), expected)
    }

    func testCapsReplyGoldenBytesAreElevenLittleEndian() {
        let expected = Data([0x0C, 0x02, 0x00, 0xF7, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        XCTAssertEqual(HealthControlCodec.encode(.capsReply(version: 2, recordCaps: 0x3F7, featureCaps: 0)), expected)
    }

    func testSupportedMaskExcludesTagFourAndIncludesTagEleven() {
        // Bit n = record tag n+1: tag 4 (bit 3) is never supported; tags 1-3, 5-11 are.
        let recordCaps = HealthCapabilities.supportedRecordCaps
        XCTAssertEqual((recordCaps >> 3) & 1, 0)
        for tag in [1, 2, 3, 5, 6, 7, 8, 9, 10, 11] as [UInt32] {
            XCTAssertEqual((recordCaps >> (tag - 1)) & 1, 1, "tag \(tag)")
        }
    }

    func testCapsRejectsWrongLengths() {
        let full = Data([0x0B, 0x02, 0x00, 0xF7, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        XCTAssertThrowsError(try HealthControlCodec.decode(full.dropLast()))
        XCTAssertThrowsError(try HealthControlCodec.decode(full + Data([0])))
    }
}

/// Mixed-version sync against the fixture peers: CAPS offers get a matching
/// CAPS_REPLY, legacy HELLO without CAPS still admits tags 9/10, and an
/// unsupported CAPS version gets no reply. HealthKit saves are mocked.
final class HealthSyncManagerMixedCapsTests: XCTestCase {

    private final class CapsChannel: HealthControlChannel {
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
        var capsReplies: [(version: UInt16, recordCaps: UInt32, featureCaps: UInt32)] {
            sent.compactMap { data in
                if case .capsReply(let v, let r, let f)? = try? HealthControlCodec.decode(data) { return (v, r, f) }
                return nil
            }
        }
    }

    private var writer: MockHealthKitWriter!
    private var channel: CapsChannel!
    private var manager: HealthSyncManager!

    override func setUp() {
        super.setUp()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mixed-caps-tests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        writer = MockHealthKitWriter()
        channel = CapsChannel()
        manager = HealthSyncManager(writer: writer, ackedStore: AckedRecordsStore(directory: dir))
        manager.channel = channel
    }

    override func tearDown() {
        manager = nil
        channel = nil
        writer = nil
        super.tearDown()
    }

    private func le(_ v: UInt64, _ n: Int) -> [UInt8] {
        (0..<n).map { UInt8((v >> (8 * UInt64($0))) & 0xFF) }
    }

    /// Synthetic whole-flight (tag 9) or distance (tag 10) record, 31 B on the wire.
    private func countRecord(type: UInt8, id: Int64, count: UInt32) -> [UInt8] {
        let payload = le(UInt64(bitPattern: id), 8) + le(UInt64(count), 4) + le(100, 8) + le(200, 8)
        return [type] + le(UInt64(payload.count), 2) + payload
    }

    private func batch(_ records: [[UInt8]]) -> Data {
        Data([UInt8(records.count)] + records.flatMap { $0 })
    }

    private func send(_ data: Data) {
        let ack = expectation(description: "Persisted ACK")
        channel.onAck = { ack.fulfill() }
        manager.handleDataWrite(data)
        wait(for: [ack], timeout: 3)
        channel.onAck = nil
    }

    func testWatchOfferFixtureGetsMatchingCapsReply() throws {
        let offer = try XCTUnwrap(WireFixtures.load().first { $0.name == "2.1 watch offer" })
        manager.handleControlWrite(WireFixtures.bytes(hex: offer.hex))
        XCTAssertTrue(channel.capsReplies.isEmpty)
        manager.handleControlWrite(WireFixtures.bytes(hex: "01ddccbbaaff0807060504030201"))
        manager.handleControlWrite(WireFixtures.bytes(hex: offer.hex))
        XCTAssertEqual(channel.capsReplies.count, 1)
        XCTAssertEqual(channel.capsReplies.first?.version, 2)
        XCTAssertEqual(channel.capsReplies.first?.recordCaps, 1015)
        XCTAssertEqual(channel.capsReplies.first?.featureCaps, 0)
    }

    func testCapsVersionMismatchGetsNoReply() {
        manager.handleControlWrite(WireFixtures.bytes(hex: "01ddccbbaaff0807060504030201"))
        // version 1 caps: 0B 01 00 F7 03 00 00 00 00 00 00
        let unsupported = Data([0x0B, 0x01, 0x00, 0xF7, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        manager.handleControlWrite(unsupported)
        XCTAssertTrue(channel.capsReplies.isEmpty)
    }

    func testDifferentSubscriberNeedsItsOwnHello() {
        let first = UUID(), second = UUID()
        let hello = WireFixtures.bytes(hex: "01ddccbbaaff0807060504030201")
        let caps = HealthControlCodec.encode(.caps(version: 2, recordCaps: 1, featureCaps: 0))
        manager.handleControlWrite(hello, from: first)
        manager.handleControlWrite(caps, from: second)
        XCTAssertTrue(channel.capsReplies.isEmpty)
        manager.handleControlWrite(hello, from: second)
        manager.handleControlWrite(caps, from: second)
        XCTAssertEqual(channel.capsReplies.count, 1)
    }

    func testBatteryReplayPreservesLatestReadingAndAcksExactIDs() {
        let hello = HealthControlCodec.encode(.hello(installNonce: 1, typeBitmap: 255, cursorRecordId: 1))
        manager.handleControlWrite(hello)
        func battery(_ id: UInt64, _ percent: UInt8, _ time: UInt64) -> [UInt8] {
            [8, 17, 0] + le(id, 8) + [percent] + le(time, 8)
        }
        send(batch([battery(1, 22, 3000), battery(2, 12, 2000), battery(3, 92, UInt64(Int64.max))]))
        XCTAssertEqual(channel.ackBatches, [[1, 2, 3]])
        XCTAssertEqual(manager.lastBatteryPercent, 22)
        XCTAssertEqual(manager.lastBatteryDate, Date(timeIntervalSince1970: 3))
        XCTAssertNil(manager.lastSync, "Display-only battery ACKs cannot indicate a HealthKit save")
        XCTAssertEqual(manager.recordsWritten, 0)
        manager.resetLink()
        XCTAssertEqual(manager.lastBatteryPercent, 22)
        manager.handleControlWrite(hello)
        XCTAssertEqual(manager.lastBatteryPercent, 22)
        manager.handleControlWrite(HealthControlCodec.encode(.hello(installNonce: 2, typeBitmap: 255, cursorRecordId: 1)))
        XCTAssertNil(manager.lastBatteryPercent)
        XCTAssertNil(manager.lastBatteryDate)
    }

    func testTriggerAndAppCachesFollowInstallAcrossRestart() throws {
        let suite = "caps-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = RemoteAppInfo(packageName: "example.test", label: "Synthetic", standalone: true)
        defaults.set(try JSONEncoder().encode([app]), forKey: "watchApps")
        let store = SettingsStore(defaults: defaults)
        store.selectInstall(.max)
        XCTAssertTrue(store.watchApps.isEmpty)
        store.addRemoteTrigger(kind: 0, payload: app.packageName)
        store.selectInstall(2)
        store.setWatchApps([app], fetchedAt: Date(timeIntervalSince1970: 1), for: .max)
        XCTAssertTrue(store.remoteTriggers.isEmpty)
        XCTAssertTrue(store.watchApps.isEmpty)
        let restored = SettingsStore(defaults: defaults)
        XCTAssertEqual(restored.selectedInstallNonce, 2)
        XCTAssertTrue(restored.remoteTriggers.isEmpty)
        restored.selectInstall(.max)
        XCTAssertEqual(restored.watchApps, [app])
        XCTAssertEqual(restored.remoteTriggers.map(\.payload), [app.packageName])
        XCTAssertEqual(restored.watchAppsFetchedAt, Date(timeIntervalSince1970: 1))
    }

    func testLegacyHelloWithoutCapsAdmitsFlightsAndDistance() {
        // Legacy watch: HELLO only, no CAPS. Tags 9 and 10 still save and ACK.
        let legacyHello = WireFixtures.bytes(hex: "01ddccbbaaff0807060504030201")
        manager.handleControlWrite(legacyHello)
        XCTAssertTrue(channel.capsReplies.isEmpty)
        send(batch([countRecord(type: 9, id: 7, count: 3), countRecord(type: 10, id: 8, count: 12_345)]))
        XCTAssertEqual(writer.floorCounts, [3])
        XCTAssertEqual(writer.distanceCountsCm, [12_345])
        XCTAssertEqual(channel.ackBatches, [[7, 8]])
    }

    func testCapsThenFlightsSyncAcksAfterReply() throws {
        manager.handleControlWrite(WireFixtures.bytes(hex: "01ddccbbaaff0807060504030201"))
        let offer = try XCTUnwrap(WireFixtures.load().first { $0.name == "2.1 watch offer" })
        manager.handleControlWrite(WireFixtures.bytes(hex: offer.hex))
        XCTAssertTrue(channel.ackBatches.isEmpty, "a CAPS reply is not an ACK")
        send(batch([countRecord(type: 9, id: 11, count: 2)]))
        XCTAssertEqual(channel.ackBatches, [[11]])
        XCTAssertEqual(writer.floorCounts, [2])
        let saved = try XCTUnwrap(manager.lastSync)
        send(batch([countRecord(type: 9, id: 11, count: 2)]))
        XCTAssertEqual(manager.lastSync, saved, "A replay ACK is not a new save")
        XCTAssertEqual(manager.recordsWritten, 1)
    }

    func testPartialWorkoutAndExcludedFlightsAreDroppedUntilNextHello() {
        let hello = WireFixtures.bytes(hex: "01ddccbbaaff0807060504030201")
        manager.handleControlWrite(hello)
        manager.handleControlWrite(HealthControlCodec.encode(.caps(version: 2, recordCaps: 0x218, featureCaps: 1)))
        XCTAssertEqual(channel.capsReplies.first?.recordCaps, 0x200)
        XCTAssertEqual(channel.capsReplies.first?.featureCaps, 0)
        let flights = countRecord(type: 9, id: 7, count: 3)
        send(batch([flights, countRecord(type: 10, id: 8, count: 12_345)]))
        XCTAssertTrue(writer.floorCounts.isEmpty)
        XCTAssertEqual(channel.ackBatches, [[8]])
        manager.handleControlWrite(hello)
        send(batch([flights]))
        XCTAssertEqual(channel.ackBatches, [[8], [7]])
    }
}

/// Pure watch battery alert policy: <=20% alerts once per crossing, re-arms at >=25%.
/// Rejects future, stale (>30 min), invalid (>100%) and out-of-order samples without
/// changing state. Expectations are derived from the contract, not from the implementation.
final class WatchBatteryAlertPolicyTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func at(_ secondsBeforeNow: TimeInterval) -> Date {
        now.addingTimeInterval(-secondsBeforeNow)
    }

    func testLowBatteryAlertsOncePerCrossing() {
        var policy = WatchBatteryAlertPolicy()
        XCTAssertTrue(policy.accept(percent: 20, date: now, now: now))
        XCTAssertFalse(policy.accept(percent: 19, date: now, now: now))
        XCTAssertFalse(policy.accept(percent: 20, date: now, now: now))
    }

    func testAboveThresholdNeverAlerts() {
        var policy = WatchBatteryAlertPolicy()
        XCTAssertFalse(policy.accept(percent: 21, date: now, now: now))
        XCTAssertFalse(policy.accept(percent: 100, date: now, now: now))
    }

    func testRecoveryAtTwentyFiveRearmsAlert() {
        var policy = WatchBatteryAlertPolicy()
        XCTAssertTrue(policy.accept(percent: 20, date: at(10), now: now))
        XCTAssertFalse(policy.accept(percent: 24, date: at(8), now: now), "24% is not a re-arm")
        XCTAssertFalse(policy.accept(percent: 20, date: at(7), now: now), "still the same crossing")
        XCTAssertFalse(policy.accept(percent: 25, date: at(6), now: now))
        XCTAssertTrue(policy.accept(percent: 20, date: at(5), now: now), "new crossing alerts again")
    }

    func testFutureSampleIsRejectedWithoutConsumingAlert() {
        var policy = WatchBatteryAlertPolicy()
        XCTAssertFalse(policy.accept(percent: 15, date: now.addingTimeInterval(1), now: now))
        XCTAssertTrue(policy.accept(percent: 15, date: now, now: now))
    }

    func testStaleSampleBoundaryIsThirtyMinutes() {
        var policy = WatchBatteryAlertPolicy()
        XCTAssertFalse(policy.accept(percent: 15, date: at(1_801), now: now), "over 30 min is stale")
        XCTAssertTrue(policy.accept(percent: 15, date: at(1_800), now: now), "exactly 30 min is fresh")
    }

    func testStaleRejectionDoesNotConsumeAlert() {
        var policy = WatchBatteryAlertPolicy()
        XCTAssertFalse(policy.accept(percent: 15, date: at(3_600), now: now))
        XCTAssertTrue(policy.accept(percent: 15, date: now, now: now))
    }

    func testInvalidPercentAboveOneHundredIsRejected() {
        var policy = WatchBatteryAlertPolicy()
        XCTAssertFalse(policy.accept(percent: 101, date: now, now: now))
        XCTAssertTrue(policy.accept(percent: 20, date: now, now: now), "invalid sample left state untouched")
    }

    func testOutOfOrderSampleCannotRearmAlert() {
        var policy = WatchBatteryAlertPolicy()
        XCTAssertTrue(policy.accept(percent: 20, date: at(10), now: now))
        // Older reading claims recovery; it must not re-arm the alert.
        XCTAssertFalse(policy.accept(percent: 25, date: at(20), now: now))
        XCTAssertFalse(policy.accept(percent: 20, date: at(5), now: now))
    }
}
