import XCTest
@testable import AncsBridge

/// Companion tools v1 (B7) codec and per-connection command ordering.
/// Byte fixtures match docs/companion-protocol.md and the watch ToolFrameTest.kt
/// (wearos-app/app/src/test/.../tools/ToolFrameTest.kt) exactly.
final class ToolFrameTests: XCTestCase {

    private func bytes(_ hex: String) -> Data {
        Data(hex.split(separator: " ").map { UInt8($0, radix: 16)! })
    }

    private func frame(_ op: UInt8, _ id: UInt32, _ payload: [UInt8] = []) -> ToolFrame {
        ToolFrame(op: op, id: id, payload: payload)
    }

    // MARK: shared fixtures

    func testDocumentedCaptureFixtureEncodes() {
        XCTAssertEqual(frame(4, 0x1234_5678, [3, 3]).data, bytes("01 04 78 56 34 12 03 03"))
    }

    func testDocumentedCompletedResultFixtureEncodes() {
        XCTAssertEqual(frame(3, 0x1234_5678, [0]).data, bytes("01 03 78 56 34 12 00"))
    }

    func testDocumentedCaptureFixtureDecodes() {
        XCTAssertEqual(ToolFrame.decode(bytes("01 04 78 56 34 12 03 03")),
                       frame(4, 0x1234_5678, [3, 3]))
    }

    func testStateMaskFixtureUsesLittleEndianId() {
        XCTAssertEqual(frame(2, 1, [5]).data, bytes("01 02 01 00 00 00 05"))
    }

    func testMaximumContactFrameIsTwentyBytesAndRoundTrips() {
        let chunk = Array("Synth 00001!".utf8) // 12 bytes of synthetic data
        let value = frame(9, 1, [0, 1] + chunk)

        XCTAssertEqual(value.data.count, 20)
        XCTAssertEqual(ToolFrame.decode(value.data), value)
    }

    func testMaximumRequestIdRoundTrips() {
        XCTAssertEqual(frame(1, 0xFFFF_FFFF).data, bytes("01 01 ff ff ff ff"))
        XCTAssertEqual(ToolFrame.decode(bytes("01 01 ff ff ff ff"))?.id, 0xFFFF_FFFF)
    }

    func testEveryLegalOpcodeRoundTrips() {
        let legal: [ToolFrame] = [
            frame(1, 1),
            frame(2, 2, [31]),
            frame(3, 3, [4]),
            frame(4, 4, [10, 3]),
            frame(5, 5),
            frame(6, 6),
            frame(7, 7),
            frame(8, 8),
            frame(9, 9, [0, 1, 0x41]),
            frame(10, 10),
            frame(126, 1)
        ]
        for value in legal {
            XCTAssertEqual(ToolFrame.decode(value.data), value, "op \(value.op)")
        }
    }

    func testBoundaryPayloadsDecode() {
        XCTAssertNotNil(ToolFrame.decode(bytes("01 02 01 00 00 00 00")))
        XCTAssertNotNil(ToolFrame.decode(bytes("01 02 01 00 00 00 1f")))
        XCTAssertNotNil(ToolFrame.decode(bytes("01 03 01 00 00 00 04")))
        XCTAssertNotNil(ToolFrame.decode(bytes("01 04 01 00 00 00 00 01")))
        XCTAssertNotNil(ToolFrame.decode(bytes("01 04 01 00 00 00 0a 03")))
        XCTAssertNotNil(ToolFrame.decode(bytes("01 09 01 00 00 00 00 01 41")))
        XCTAssertNotNil(ToolFrame.decode(bytes("01 09 01 00 00 00 0f 10 41")))
    }

    // MARK: invalid decode inputs

    func testLengthOutsideSixToTwentyIsRejected() {
        XCTAssertNil(ToolFrame.decode(Data()))
        XCTAssertNil(ToolFrame.decode(bytes("01 01 01 00 00")))
        XCTAssertNil(ToolFrame.decode(Data(repeating: 1, count: 21)))
    }

    func testWrongVersionIsRejected() {
        XCTAssertNil(ToolFrame.decode(bytes("02 01 01 00 00 00")))
        XCTAssertNil(ToolFrame.decode(bytes("00 01 01 00 00 00")))
    }

    func testZeroRequestIdIsRejected() {
        XCTAssertNil(ToolFrame.decode(bytes("01 01 00 00 00 00")))
    }

    func testUnknownAndHighOpcodesAreRejected() {
        XCTAssertNil(ToolFrame.decode(bytes("01 00 01 00 00 00")))
        XCTAssertNil(ToolFrame.decode(bytes("01 0b 01 00 00 00")))
        XCTAssertNil(ToolFrame.decode(bytes("01 80 01 00 00 00")))
        XCTAssertNil(ToolFrame.decode(bytes("01 ff 01 00 00 00")))
    }

    func testEmptyPayloadOpcodesRejectPayloads() {
        XCTAssertNil(ToolFrame.decode(bytes("01 01 01 00 00 00 00")))
        XCTAssertNil(ToolFrame.decode(bytes("01 05 01 00 00 00 00")))
        XCTAssertNil(ToolFrame.decode(bytes("01 06 01 00 00 00 00")))
        XCTAssertNil(ToolFrame.decode(bytes("01 0a 01 00 00 00 00")))
    }

    func testStateMaskAboveThirtyOneAndWrongSizeAreRejected() {
        XCTAssertNil(ToolFrame.decode(bytes("01 02 01 00 00 00")))
        XCTAssertNil(ToolFrame.decode(bytes("01 02 01 00 00 00 20")))
        XCTAssertNil(ToolFrame.decode(bytes("01 02 01 00 00 00 00 00")))
    }

    func testResultStatusAboveFourAndWrongSizeAreRejected() {
        XCTAssertNil(ToolFrame.decode(bytes("01 03 01 00 00 00")))
        XCTAssertNil(ToolFrame.decode(bytes("01 03 01 00 00 00 05")))
    }

    func testCaptureDelayAndCountOutsideEnumAreRejected() {
        XCTAssertNil(ToolFrame.decode(bytes("01 04 01 00 00 00 05 01")))
        XCTAssertNil(ToolFrame.decode(bytes("01 04 01 00 00 00 03 02")))
        XCTAssertNil(ToolFrame.decode(bytes("01 04 01 00 00 00 03")))
        XCTAssertNil(ToolFrame.decode(bytes("01 04 01 00 00 00 03 03 00")))
    }

    func testContactIndexAndTotalBoundsAreEnforced() {
        XCTAssertNil(ToolFrame.decode(bytes("01 09 01 00 00 00 00 01")))
        XCTAssertNil(ToolFrame.decode(bytes("01 09 01 00 00 00 01 01 41")))
        XCTAssertNil(ToolFrame.decode(bytes("01 09 01 00 00 00 00 00 41")))
        XCTAssertNil(ToolFrame.decode(bytes("01 09 01 00 00 00 00 11 41")))
    }

    func testContactPayloadAboveTwelveDataBytesIsRejected() {
        let data = bytes("01 09 01 00 00 00 00 01") + Data(repeating: 0x41, count: 13)

        XCTAssertNil(ToolFrame.decode(data))
    }

    // MARK: camera extension ops 16..21 (decimal). B7 v1 layout unchanged.

    func testCameraExtensionOpcodesMapToNamedCases() {
        XCTAssertEqual(ToolOp(rawValue: 16), .cameraState)
        XCTAssertEqual(ToolOp(rawValue: 17), .countdown)
        XCTAssertEqual(ToolOp(rawValue: 18), .zoom)
        XCTAssertEqual(ToolOp(rawValue: 19), .flash)
        XCTAssertEqual(ToolOp(rawValue: 20), .videoStart)
        XCTAssertEqual(ToolOp(rawValue: 21), .videoStop)
        XCTAssertNil(ToolOp(rawValue: 15))
        XCTAssertNil(ToolOp(rawValue: 22))
    }

    func testCameraExtensionFixturesEncode() {
        XCTAssertEqual(frame(16, 1, [31, 5, 5]).data, bytes("01 10 01 00 00 00 1f 05 05"))
        XCTAssertEqual(frame(17, 7, [10]).data, bytes("01 11 07 00 00 00 0a"))
        XCTAssertEqual(frame(18, 2, [3]).data, bytes("01 12 02 00 00 00 03"))
        XCTAssertEqual(frame(19, 3, [1]).data, bytes("01 13 03 00 00 00 01"))
        XCTAssertEqual(frame(20, 4).data, bytes("01 14 04 00 00 00"))
        XCTAssertEqual(frame(21, 5).data, bytes("01 15 05 00 00 00"))
    }

    func testCameraExtensionFixturesDecode() {
        XCTAssertEqual(ToolFrame.decode(bytes("01 10 01 00 00 00 1f 05 05")), frame(16, 1, [31, 5, 5]))
        XCTAssertEqual(ToolFrame.decode(bytes("01 11 07 00 00 00 0a")), frame(17, 7, [10]))
        XCTAssertEqual(ToolFrame.decode(bytes("01 12 02 00 00 00 03")), frame(18, 2, [3]))
        XCTAssertEqual(ToolFrame.decode(bytes("01 13 03 00 00 00 01")), frame(19, 3, [1]))
        XCTAssertEqual(ToolFrame.decode(bytes("01 14 04 00 00 00")), frame(20, 4))
        XCTAssertEqual(ToolFrame.decode(bytes("01 15 05 00 00 00")), frame(21, 5))
    }

    func testCameraExtensionBoundaryPayloadsDecode() {
        XCTAssertNotNil(ToolFrame.decode(bytes("01 10 01 00 00 00 00 01 01")))
        XCTAssertNotNil(ToolFrame.decode(bytes("01 10 01 00 00 00 1f 05 01")))
        XCTAssertNotNil(ToolFrame.decode(bytes("01 11 01 00 00 00 00")))
        XCTAssertNotNil(ToolFrame.decode(bytes("01 11 01 00 00 00 0a")))
        XCTAssertNotNil(ToolFrame.decode(bytes("01 12 01 00 00 00 01")))
        XCTAssertNotNil(ToolFrame.decode(bytes("01 12 01 00 00 00 05")))
        XCTAssertNotNil(ToolFrame.decode(bytes("01 13 01 00 00 00 00")))
        XCTAssertNotNil(ToolFrame.decode(bytes("01 13 01 00 00 00 01")))
    }

    func testCameraStateOutsideFlagsZoomBoundsOrSizeIsRejected() {
        XCTAssertNil(ToolFrame.decode(bytes("01 10 01 00 00 00 20 05 05"))) // flags > 31
        XCTAssertNil(ToolFrame.decode(bytes("01 10 01 00 00 00 00 00 00"))) // maxZoom 0
        XCTAssertNil(ToolFrame.decode(bytes("01 10 01 00 00 00 00 06 01"))) // maxZoom 6
        XCTAssertNil(ToolFrame.decode(bytes("01 10 01 00 00 00 00 05 00"))) // zoom 0
        XCTAssertNil(ToolFrame.decode(bytes("01 10 01 00 00 00 00 03 04"))) // zoom > maxZoom
        XCTAssertNil(ToolFrame.decode(bytes("01 10 01 00 00 00 00 05"))) // short
        XCTAssertNil(ToolFrame.decode(bytes("01 10 01 00 00 00 00 05 05 00"))) // long
    }

    func testCountdownZoomFlashAndVideoInvalidPayloadsAreRejected() {
        XCTAssertNil(ToolFrame.decode(bytes("01 11 01 00 00 00 0b"))) // countdown 11
        XCTAssertNil(ToolFrame.decode(bytes("01 11 01 00 00 00 ff")))
        XCTAssertNil(ToolFrame.decode(bytes("01 11 01 00 00 00")))
        XCTAssertNil(ToolFrame.decode(bytes("01 11 01 00 00 00 0a 0a")))
        XCTAssertNil(ToolFrame.decode(bytes("01 12 01 00 00 00 00"))) // zoom 0
        XCTAssertNil(ToolFrame.decode(bytes("01 12 01 00 00 00 06"))) // zoom 6
        XCTAssertNil(ToolFrame.decode(bytes("01 12 01 00 00 00")))
        XCTAssertNil(ToolFrame.decode(bytes("01 12 01 00 00 00 01 01")))
        XCTAssertNil(ToolFrame.decode(bytes("01 13 01 00 00 00 02"))) // flash 2
        XCTAssertNil(ToolFrame.decode(bytes("01 13 01 00 00 00")))
        XCTAssertNil(ToolFrame.decode(bytes("01 14 01 00 00 00 00"))) // video start: no payload
        XCTAssertNil(ToolFrame.decode(bytes("01 15 01 00 00 00 00"))) // video stop: no payload
    }
}

/// Per-connection ordering: first command must be HELLO, then strictly increasing IDs.
/// RESULT frames are not commands and never advance the session.
final class ToolSessionTests: XCTestCase {

    private func frame(_ op: UInt8, _ id: UInt32, _ payload: [UInt8] = []) -> ToolFrame {
        ToolFrame(op: op, id: id, payload: payload)
    }

    func testFirstFrameMustBeHello() {
        var session = ToolSession()

        XCTAssertFalse(session.accept(frame(4, 1, [3, 1])))
        XCTAssertFalse(session.accept(frame(7, 1)))
        XCTAssertTrue(session.accept(frame(1, 1)))
    }

    func testIncreasingIdsAreAccepted() {
        var session = ToolSession()

        XCTAssertTrue(session.accept(frame(1, 1)))
        XCTAssertTrue(session.accept(frame(4, 2, [0, 1])))
        XCTAssertTrue(session.accept(frame(6, 3)))
    }

    func testGapsInIdsAreAccepted() {
        var session = ToolSession()

        XCTAssertTrue(session.accept(frame(1, 10)))
        XCTAssertTrue(session.accept(frame(4, 500, [0, 1])))
    }

    func testDuplicateCommandIdIsRejected() {
        var session = ToolSession()
        XCTAssertTrue(session.accept(frame(1, 1)))
        XCTAssertTrue(session.accept(frame(4, 2, [0, 1])))

        // Still rejected while a capture is pending on the phone.
        XCTAssertFalse(session.accept(frame(4, 2, [0, 1])))
        XCTAssertFalse(session.accept(frame(6, 2)))
    }

    func testOlderIdIsRejectedAndDoesNotMoveTheWindow() {
        var session = ToolSession()
        XCTAssertTrue(session.accept(frame(1, 5)))
        XCTAssertFalse(session.accept(frame(4, 4, [0, 1])))
        XCTAssertFalse(session.accept(frame(4, 5, [0, 1])))
        XCTAssertTrue(session.accept(frame(4, 6, [0, 1])))
    }

    func testSecondHelloIsRejected() {
        var session = ToolSession()
        XCTAssertTrue(session.accept(frame(1, 1)))

        XCTAssertFalse(session.accept(frame(1, 2)))
        XCTAssertTrue(session.accept(frame(4, 2, [0, 1])))
    }

    func testResultsAreAlwaysAcceptedAndDoNotAdvanceOrdering() {
        var session = ToolSession()
        XCTAssertTrue(session.accept(frame(1, 1)))

        XCTAssertTrue(session.accept(frame(3, 1, [0])))
        XCTAssertTrue(session.accept(frame(3, 999, [2])))
        XCTAssertTrue(session.accept(frame(4, 2, [0, 1])))
    }

    func testPhoneOnlyOpcodesAreRejectedFromWatch() {
        var session = ToolSession()
        XCTAssertTrue(session.accept(frame(1, 1)))

        XCTAssertFalse(session.accept(frame(2, 2, [5])))
        XCTAssertFalse(session.accept(frame(9, 2, [0, 1, 0x41])))
        XCTAssertFalse(session.accept(frame(10, 2)))
        XCTAssertTrue(session.accept(frame(7, 2)))
        XCTAssertTrue(session.accept(frame(8, 3)))
    }

    func testRejectedFrameDoesNotChangeState() {
        var session = ToolSession()
        XCTAssertTrue(session.accept(frame(1, 1)))
        XCTAssertFalse(session.accept(frame(9, 50, [0, 1, 0x41])))

        XCTAssertTrue(session.accept(frame(5, 2)))
    }

    func testMaximumIdLeavesNoRoomForFurtherCommands() {
        var session = ToolSession()
        XCTAssertTrue(session.accept(frame(1, 1)))
        XCTAssertTrue(session.accept(frame(6, 0xFFFF_FFFF)))

        XCTAssertFalse(session.accept(frame(6, 0xFFFF_FFFF)))
        XCTAssertFalse(session.accept(frame(6, 1)))
    }

    func testNewSessionAcceptsHelloAgainWithoutReplayOfPriorIds() {
        var first = ToolSession()
        XCTAssertTrue(first.accept(frame(1, 1)))
        XCTAssertTrue(first.accept(frame(4, 7, [0, 1])))

        var second = ToolSession()
        XCTAssertTrue(second.accept(frame(1, 1)))
        XCTAssertTrue(second.accept(frame(4, 2, [0, 1])))
    }

    func testCameraExtensionOpsAcceptedFromWatchAfterHello() {
        var session = ToolSession()
        XCTAssertTrue(session.accept(frame(1, 1)))

        XCTAssertTrue(session.accept(frame(18, 2, [3])))
        XCTAssertTrue(session.accept(frame(19, 3, [1])))
        XCTAssertTrue(session.accept(frame(20, 4)))
        XCTAssertTrue(session.accept(frame(21, 5)))
    }

    func testCameraExtensionIdsMustIncreaseAndDuplicatesAreRejected() {
        var session = ToolSession()
        XCTAssertTrue(session.accept(frame(1, 1)))
        XCTAssertTrue(session.accept(frame(20, 4)))

        XCTAssertFalse(session.accept(frame(21, 4)))
        XCTAssertFalse(session.accept(frame(18, 3, [1])))
        XCTAssertTrue(session.accept(frame(21, 5)))
    }

    func testPhoneOnlyCameraOpsAreRejectedFromWatchWithoutAdvancing() {
        var session = ToolSession()
        XCTAssertTrue(session.accept(frame(1, 1)))

        XCTAssertFalse(session.accept(frame(16, 2, [31, 5, 5])))
        XCTAssertFalse(session.accept(frame(17, 2, [10])))
        XCTAssertTrue(session.accept(frame(18, 2, [1])))
    }

    func testCameraExtensionOpsBeforeHelloAreRejected() {
        var session = ToolSession()

        XCTAssertFalse(session.accept(frame(18, 1, [2])))
        XCTAssertFalse(session.accept(frame(20, 1)))
        XCTAssertTrue(session.accept(frame(1, 1)))
    }
}

/// Camera extension commands (ZOOM 18, FLASH 19, VIDEO_START 20, VIDEO_STOP 21) from the watch.
/// Phone-only ops 16 and 17 never reach handlers. Main actor, isolated defaults, no hardware.
@MainActor
final class CompanionToolsCameraExtensionTests: XCTestCase {

    private var suiteName = ""
    private var defaults: UserDefaults!
    private var sent: [ToolFrame] = []

    private let peerA = UUID(uuidString: "00000000-0000-0000-0000-0000000000A4")!
    private let peerB = UUID(uuidString: "00000000-0000-0000-0000-0000000000B4")!

    override func setUp() {
        super.setUp()
        suiteName = "CompanionToolsCameraExtensionTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        sent = []
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    private func makeTools(trusted: UUID? = nil, grants: ToolGrants = .none) -> CompanionTools {
        let store = ToolTrustStore(defaults: defaults)
        store.trustedPeer = trusted
        store.grants = grants
        let tools = CompanionTools(store: store)
        tools.send = { [unowned self] frame in self.sent.append(frame) }
        return tools
    }

    private func connect(_ tools: CompanionTools, _ peer: UUID, helloID: UInt32 = 1) {
        tools.receive(ToolFrame(op: ToolOp.hello.rawValue, id: helloID, payload: []), peer: peer)
    }

    private func command(_ tools: CompanionTools, _ op: ToolOp, _ id: UInt32,
                         _ payload: [UInt8] = [], from peer: UUID) {
        tools.receive(ToolFrame(op: op.rawValue, id: id, payload: payload), peer: peer)
    }

    private func results() -> [ToolFrame] {
        sent.filter { $0.op == ToolOp.result.rawValue }
    }

    private func resultCodes() -> [UInt8] {
        results().compactMap { $0.payload.first }
    }

    func testExtensionsWithoutGrantAreDenied() {
        let tools = makeTools(trusted: peerA)
        connect(tools, peerA)

        command(tools, .zoom, 2, [2], from: peerA)
        command(tools, .flash, 3, [1], from: peerA)
        command(tools, .videoStart, 4, from: peerA)
        command(tools, .videoStop, 5, from: peerA)

        XCTAssertEqual(results().map(\.id), [2, 3, 4, 5])
        XCTAssertEqual(resultCodes(), [1, 1, 1, 1]) // denied
        XCTAssertFalse(tools.captureActive)
    }

    func testGrantedButClosedExtensionsAreUnavailable() {
        let tools = makeTools(trusted: peerA, grants: ToolGrants(camera: true))
        connect(tools, peerA)

        command(tools, .zoom, 2, [2], from: peerA)
        command(tools, .flash, 3, [1], from: peerA)
        command(tools, .videoStart, 4, from: peerA)
        command(tools, .videoStop, 5, from: peerA)

        XCTAssertEqual(resultCodes(), [2, 2, 2, 2]) // unavailable
    }

    func testClosedPreviewCannotArmOrCapture() {
        let camera = ToolCameraController()
        camera.setVideoArmed(true)
        XCTAssertFalse(camera.videoArmed)
        XCTAssertFalse(camera.isRecording)
        XCTAssertFalse(camera.isReady)
        var results: [ToolResultCode] = []
        camera.startVideo { results.append($0) }
        camera.stopVideo { results.append($0) }
        camera.setZoom(2) { results.append($0) }
        camera.capture(delay: 3, count: 1) { results.append($0) }
        XCTAssertEqual(camera.setFlash(true), .unavailable)
        camera.close()
        XCTAssertEqual(results, Array(repeating: .unavailable, count: 4))
        XCTAssertFalse(camera.isBusy)
        XCTAssertEqual(camera.countdownSeconds, 0)
    }

    func testInvalidatedCaptureCannotBeReactivatedByNewRequest() {
        let first = CameraCapturePermit()
        XCTAssertTrue(first.isValid)
        first.invalidate()
        let second = CameraCapturePermit()
        XCTAssertFalse(first.isValid)
        XCTAssertTrue(second.isValid)
    }

    func testMalformedExtensionPayloadsFailBeforeGrantCheck() {
        let tools = makeTools(trusted: peerA, grants: ToolGrants(camera: true))
        connect(tools, peerA)

        command(tools, .zoom, 2, [0], from: peerA)
        command(tools, .zoom, 3, [6], from: peerA)
        command(tools, .flash, 4, [2], from: peerA)
        command(tools, .videoStart, 5, [0], from: peerA)

        XCTAssertEqual(resultCodes(), [3, 3, 3, 3]) // failed
    }

    func testPhoneOnlyExtensionOpsFromWatchAreIgnoredWithoutAdvancing() {
        let tools = makeTools(trusted: peerA, grants: ToolGrants(camera: true))
        connect(tools, peerA)

        command(tools, .cameraState, 2, [31, 5, 5], from: peerA)
        command(tools, .countdown, 3, [5], from: peerA)
        XCTAssertTrue(results().isEmpty)
        XCTAssertFalse(tools.captureActive)

        command(tools, .zoom, 2, [2], from: peerA)
        XCTAssertEqual(resultCodes(), [2]) // unavailable, ID 2 still usable
    }

    func testDuplicateAndOlderExtensionIdsAreIgnored() {
        let tools = makeTools(trusted: peerA, grants: ToolGrants(camera: true))
        connect(tools, peerA, helloID: 1)

        command(tools, .zoom, 4, [2], from: peerA)
        command(tools, .zoom, 4, [3], from: peerA)
        command(tools, .flash, 3, [1], from: peerA)

        XCTAssertEqual(results().map(\.id), [4])
    }

    func testExtensionsFromNonConnectedPeerAreIgnored() {
        let tools = makeTools(trusted: peerA, grants: ToolGrants(camera: true))
        connect(tools, peerA, helloID: 1)

        command(tools, .videoStart, 2, from: peerB)

        XCTAssertTrue(results().isEmpty)
    }
}

/// Contact chunk framing and bounds. Pure: no controller, no hardware.
final class ToolContactChunkerTests: XCTestCase {

    private func frames(_ name: String, _ number: String) -> [ToolFrame]? {
        ToolContactChunker.frames(name: name, number: number, id: 7)
    }

    /// Concatenates chunk bytes in index order after checking framing invariants.
    private func reassemble(_ chunks: [ToolFrame]) -> [UInt8] {
        var total: [UInt8] = []
        for (position, chunk) in chunks.enumerated() {
            XCTAssertEqual(chunk.op, ToolOp.contact.rawValue)
            XCTAssertEqual(chunk.id, 7)
            XCTAssertEqual(chunk.payload[0], UInt8(position))
            XCTAssertEqual(chunk.payload[1], UInt8(chunks.count))
            total += chunk.payload.dropFirst(2)
        }
        return total
    }

    func testTwelveByteContactFitsOneChunk() throws {
        // "AAAAAA" + NUL + "BBBBB" = 12 bytes
        let chunks = try XCTUnwrap(frames("AAAAAA", "BBBBB"))

        XCTAssertEqual(chunks.count, 1)
        XCTAssertEqual(chunks[0].payload, [0, 1] + Array("AAAAAA".utf8) + [0] + Array("BBBBB".utf8))
        XCTAssertEqual(chunks[0].payload.count, 14)
    }

    func testThirteenByteContactSplitsIntoTwoChunks() throws {
        // "AAAAAA" + NUL + "BBBBBC" = 13 bytes
        let chunks = try XCTUnwrap(frames("AAAAAA", "BBBBBC"))

        XCTAssertEqual(chunks.count, 2)
        XCTAssertEqual(chunks[0].payload.count, 14)
        XCTAssertEqual(chunks[1].payload, [1, 2, 0x43])
        XCTAssertEqual(reassemble(chunks), Array("AAAAAA".utf8) + [0] + Array("BBBBBC".utf8))
    }

    func testSixteenChunksAcceptedSeventeenRejected() throws {
        // 95 + NUL + 96 = 192 bytes = exactly 16 chunks
        let sixteen = try XCTUnwrap(frames(String(repeating: "A", count: 95),
                                           String(repeating: "1", count: 96)))
        XCTAssertEqual(sixteen.count, 16)
        XCTAssertEqual(sixteen.last?.payload[0], 15)
        XCTAssertEqual(sixteen.last?.payload[1], 16)

        // 96 + NUL + 96 = 193 bytes = 17 chunks, over the limit
        XCTAssertNil(frames(String(repeating: "A", count: 96), String(repeating: "1", count: 96)))
    }

    func testEmptyNulAndNilFieldsAreRejected() {
        XCTAssertNil(frames("", "555"))
        XCTAssertNil(frames("Ann", ""))
        XCTAssertNil(frames("A\0B", "555"))
        XCTAssertNil(frames("Ann", "55\05"))
    }

    func testMultibyteUTF8SurvivesChunkSplitting() throws {
        let name = "Zoë Ünï"
        let number = "+1 555 0100"
        let chunks = try XCTUnwrap(frames(name, number))

        XCTAssertEqual(reassemble(chunks), Array(name.utf8) + [0] + Array(number.utf8))
    }

    func testEveryChunkIsAValidCodecFrame() throws {
        let chunks = try XCTUnwrap(frames("Synthetic Ann", "+15550100"))

        for chunk in chunks {
            let data = chunk.data
            XCTAssertLessThanOrEqual(data.count, 20)
            XCTAssertEqual(ToolFrame.decode(data), chunk)
        }
    }
}

/// Status string mapping for the Live Activity content state. Pure value tests.
final class WatchStatusContentStateTests: XCTestCase {

    func testDisconnectedIgnoresStaleFlag() {
        let state = WatchStatusAttributes.ContentState(connected: false, battery: nil, lastSync: nil)

        XCTAssertEqual(state.status(stale: false), "Disconnected")
        XCTAssertEqual(state.status(stale: true), "Disconnected")
    }

    func testConnectedReportsStaleness() {
        let state = WatchStatusAttributes.ContentState(connected: true, battery: 80, lastSync: Date(timeIntervalSince1970: 1_800_000_000))

        XCTAssertEqual(state.status(stale: false), "Connected")
        XCTAssertEqual(state.status(stale: true), "Status out of date")
    }

    func testContentStateRoundTripsThroughCodable() throws {
        let state = WatchStatusAttributes.ContentState(connected: true, battery: 42,
                                                       lastSync: Date(timeIntervalSince1970: 1_800_000_000))

        let decoded = try JSONDecoder().decode(WatchStatusAttributes.ContentState.self,
                                               from: JSONEncoder().encode(state))

        XCTAssertEqual(decoded, state)
    }
}

/// CompanionTools controller behaviour. Main actor. Isolated UserDefaults suite per test.
/// Never calls ring.start() or camera capture/flip with a grant, so no hardware or permission prompts.
@MainActor
final class CompanionToolsTests: XCTestCase {

    private var suiteName = ""
    private var defaults: UserDefaults!
    private var sent: [ToolFrame] = []

    private let peerA = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
    private let peerB = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!

    override func setUp() {
        super.setUp()
        suiteName = "CompanionToolsTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        sent = []
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    // MARK: helpers

    private func makeTools(trusted: UUID? = nil, grants: ToolGrants = .none) -> CompanionTools {
        let store = ToolTrustStore(defaults: defaults)
        store.trustedPeer = trusted
        store.grants = grants
        let tools = CompanionTools(store: store)
        tools.send = { [unowned self] frame in self.sent.append(frame) }
        return tools
    }

    private func connect(_ tools: CompanionTools, _ peer: UUID, helloID: UInt32 = 1) {
        tools.receive(ToolFrame(op: ToolOp.hello.rawValue, id: helloID, payload: []), peer: peer)
    }

    private func command(_ tools: CompanionTools, _ op: ToolOp, _ id: UInt32,
                         _ payload: [UInt8] = [], from peer: UUID) {
        tools.receive(ToolFrame(op: op.rawValue, id: id, payload: payload), peer: peer)
    }

    private func results() -> [ToolFrame] {
        sent.filter { $0.op == ToolOp.result.rawValue }
    }

    private func resultCodes() -> [UInt8] {
        results().compactMap { $0.payload.first }
    }

    private func lastState() -> ToolFrame? {
        sent.last(where: { $0.op == ToolOp.state.rawValue })
    }

    private func contactFrames() -> [ToolFrame] {
        sent.filter { $0.op == ToolOp.contact.rawValue }
    }

    // MARK: trust confirmation

    func testUntrustedHelloShowsDecimalHelloIDCode() {
        let tools = makeTools()

        connect(tools, peerA, helloID: 0x1234_5678)

        XCTAssertEqual(tools.pendingPeer, peerA)
        XCTAssertEqual(tools.pendingCode, String(UInt32(0x1234_5678))) // decimal "305419896"
        XCTAssertNil(tools.trustedPeer)
        XCTAssertFalse(tools.sessionTrusted)
        XCTAssertFalse(tools.pendingReplacesTrust)
        XCTAssertEqual(tools.statusText, "Confirm the code on both devices")
        XCTAssertEqual(lastState()?.id, 0x1234_5678)
        XCTAssertEqual(lastState()?.payload, [0]) // untrusted mask is 0
    }

    func testConfirmPersistsPeerOnlyAfterConfirmation() {
        let tools = makeTools()
        connect(tools, peerA)
        XCTAssertNil(ToolTrustStore(defaults: defaults).trustedPeer)

        tools.confirmPendingPeer()

        XCTAssertEqual(tools.trustedPeer, peerA)
        XCTAssertEqual(ToolTrustStore(defaults: defaults).trustedPeer, peerA)
        XCTAssertNil(tools.pendingPeer)
        XCTAssertNil(tools.pendingCode)
        XCTAssertTrue(tools.sessionTrusted)
        // Mask without the environment-dependent camera-ready bit (4).
        XCTAssertEqual((lastState()?.payload.first ?? 0) & 0x1B, 0x01) // trusted, no grants
    }

    func testRejectPendingLeavesTrustUntouched() {
        let tools = makeTools()
        connect(tools, peerA)

        tools.rejectPendingPeer()

        XCTAssertNil(tools.pendingPeer)
        XCTAssertNil(tools.pendingCode)
        XCTAssertNil(tools.trustedPeer)
        XCTAssertNil(ToolTrustStore(defaults: defaults).trustedPeer)
        XCTAssertFalse(tools.sessionTrusted)
    }

    func testReplacingTrustFlagsAndResetsGrantsOnConfirm() {
        let tools = makeTools(trusted: peerA, grants: ToolGrants(camera: true, ring: true))
        connect(tools, peerB, helloID: 4)

        XCTAssertTrue(tools.pendingReplacesTrust)
        XCTAssertEqual(tools.pendingCode, String(UInt32(4)))

        tools.confirmPendingPeer()

        XCTAssertEqual(tools.trustedPeer, peerB)
        XCTAssertEqual(tools.grants, .none)
        XCTAssertEqual(ToolTrustStore(defaults: defaults).grants, .none)
        XCTAssertFalse(tools.pendingReplacesTrust)
    }

    func testSecondHelloFromOtherPeerDoesNotReplacePendingCode() {
        let tools = makeTools()
        connect(tools, peerA, helloID: 1)

        connect(tools, peerB, helloID: 2)

        XCTAssertEqual(tools.pendingPeer, peerA)
        XCTAssertEqual(tools.pendingCode, String(UInt32(1)))
    }

    // MARK: consent toggles

    func testGrantTogglesIgnoredWithoutTrustedPeer() {
        let tools = makeTools()

        tools.setGrant(.camera, true)
        tools.setGrant(.ring, true)
        tools.setGrant(.contacts, true)

        XCTAssertEqual(tools.grants, .none)
        XCTAssertEqual(ToolTrustStore(defaults: defaults).grants, .none)
        XCTAssertTrue(sent.isEmpty)
    }

    func testGrantTogglesPersistAndUpdateStateMask() {
        let tools = makeTools(trusted: peerA)
        connect(tools, peerA)

        tools.setGrant(.camera, true)
        XCTAssertEqual(ToolTrustStore(defaults: defaults).grants.bits, 1)
        XCTAssertEqual((lastState()?.payload.first ?? 0) & 0x1B, 0x03) // trusted | camera allowed

        tools.setGrant(.ring, true)
        XCTAssertEqual(ToolTrustStore(defaults: defaults).grants.bits, 3)
        XCTAssertEqual((lastState()?.payload.first ?? 0) & 0x1B, 0x0B) // + ring allowed

        tools.setGrant(.contacts, true)
        XCTAssertEqual(ToolTrustStore(defaults: defaults).grants.bits, 7)
        XCTAssertEqual((lastState()?.payload.first ?? 0) & 0x1B, 0x1B) // + contacts allowed
    }

    func testStoredGrantsRestoreOnNewController() {
        _ = makeTools(trusted: peerA, grants: ToolGrants(camera: true, ring: false, contacts: true))

        let restored = makeTools(trusted: peerA, grants: ToolGrants(camera: true, ring: false, contacts: true))

        XCTAssertEqual(restored.grants, ToolGrants(camera: true, ring: false, contacts: true))
    }

    func testDisablingCameraClearsAllowedBitInState() {
        let tools = makeTools(trusted: peerA, grants: ToolGrants(camera: true))
        connect(tools, peerA)

        tools.setGrant(.camera, false)

        XCTAssertFalse(tools.grants.camera)
        XCTAssertEqual(ToolTrustStore(defaults: defaults).grants.bits, 0)
        XCTAssertEqual((lastState()?.payload.first ?? 0) & 0x1B, 0x01) // trusted only
    }

    func testDisablingContactsClearsSelectionAndWatchCopy() {
        let tools = makeTools(trusted: peerA, grants: ToolGrants(contacts: true))
        connect(tools, peerA)
        XCTAssertTrue(tools.addContact(name: "Synthetic Ann", number: "+15550100"))
        sent.removeAll()

        tools.setGrant(.contacts, false)

        XCTAssertTrue(tools.selectedContacts.isEmpty)
        XCTAssertEqual(sent.first?.op, ToolOp.clear.rawValue)
    }

    // MARK: denied and untrusted commands

    func testUntrustedSessionDeniesCommandsWithoutEffect() {
        let tools = makeTools()
        connect(tools, peerA, helloID: 1)

        command(tools, .capture, 2, [3, 1], from: peerA)
        command(tools, .flip, 3, from: peerA)
        command(tools, .ring, 4, from: peerA)

        XCTAssertEqual(results().map(\.id), [2, 3, 4])
        XCTAssertEqual(resultCodes(), [1, 1, 1]) // denied
        XCTAssertFalse(tools.ringing)
        XCTAssertFalse(tools.captureActive)
    }

    func testMalformedCaptureFailsBeforeGrantCheck() {
        let tools = makeTools(trusted: peerA)
        connect(tools, peerA)

        command(tools, .capture, 2, [5, 1], from: peerA) // delay 5 is not allowed
        command(tools, .capture, 3, [3, 2], from: peerA) // count 2 is not allowed

        XCTAssertEqual(resultCodes(), [3, 3]) // failed
    }

    func testTrustedCommandsWithoutGrantAreDenied() {
        let tools = makeTools(trusted: peerA)
        connect(tools, peerA)

        command(tools, .capture, 2, [3, 1], from: peerA)
        command(tools, .flip, 3, from: peerA)
        command(tools, .ring, 4, from: peerA)

        XCTAssertEqual(resultCodes(), [1, 1, 1])
        XCTAssertFalse(tools.ringing)
    }

    func testCancelWhenIdleIsUnavailable() {
        let tools = makeTools(trusted: peerA)
        connect(tools, peerA)

        command(tools, .cancel, 2, from: peerA)

        XCTAssertEqual(resultCodes(), [2]) // unavailable
    }

    func testDuplicateOldAndZeroCommandIdsAreIgnoredSilently() {
        let tools = makeTools(trusted: peerA)
        connect(tools, peerA, helloID: 1)

        command(tools, .cancel, 5, from: peerA)
        command(tools, .cancel, 5, from: peerA)
        command(tools, .cancel, 4, from: peerA)
        command(tools, .cancel, 0, from: peerA)

        XCTAssertEqual(results().map(\.id), [5])
    }

    func testStopIsSafeWithoutActiveFind() {
        let tools = makeTools(trusted: peerA)
        connect(tools, peerA)

        command(tools, .stop, 2, from: peerA)

        XCTAssertEqual(resultCodes(), [0])
        XCTAssertFalse(tools.findingWatch)
        XCTAssertFalse(tools.ringing)
    }

    // MARK: wrong peer

    func testCommandsFromNonConnectedPeerAreIgnored() {
        let tools = makeTools(trusted: peerA)
        connect(tools, peerA, helloID: 1)

        command(tools, .cancel, 2, from: peerB)

        XCTAssertTrue(results().isEmpty)
    }

    func testSecondWatchHelloDoesNotReplaceSession() {
        let tools = makeTools(trusted: peerA)
        connect(tools, peerA, helloID: 1)

        connect(tools, peerB, helloID: 9)
        command(tools, .cancel, 2, from: peerA)

        XCTAssertTrue(tools.sessionTrusted)
        XCTAssertEqual(tools.connectedPeer, peerA)
        XCTAssertNil(tools.pendingPeer)
        XCTAssertEqual(resultCodes(), [2])
    }

    func testFindResultFromWrongPeerDoesNotEndFind() {
        let tools = makeTools(trusted: peerA, grants: ToolGrants(ring: true))
        connect(tools, peerA, helloID: 1)
        tools.findWatch()
        let findID = sent.last(where: { $0.op == ToolOp.ring.rawValue })!.id
        XCTAssertTrue(tools.findingWatch)

        tools.receive(ToolFrame(op: ToolOp.result.rawValue, id: findID, payload: [3]), peer: peerB)
        XCTAssertTrue(tools.findingWatch)

        tools.receive(ToolFrame(op: ToolOp.result.rawValue, id: findID, payload: [3]), peer: peerA)
        XCTAssertFalse(tools.findingWatch)

        tools.disconnect() // invalidates the find timer
    }

    // MARK: disconnect and revoke

    func testDisconnectDropsPendingTrust() {
        let tools = makeTools()
        connect(tools, peerA)

        tools.disconnect()

        XCTAssertNil(tools.connectedPeer)
        XCTAssertNil(tools.pendingPeer)
        XCTAssertNil(tools.pendingCode)
        XCTAssertNil(tools.trustedPeer)
        XCTAssertEqual(tools.statusText, "No trusted watch")
    }

    func testDisconnectKeepsTrustButClearsSessionAndContacts() {
        let tools = makeTools(trusted: peerA, grants: ToolGrants(contacts: true))
        connect(tools, peerA)
        XCTAssertTrue(tools.addContact(name: "Synthetic Ann", number: "+15550100"))

        tools.disconnect()

        XCTAssertEqual(tools.trustedPeer, peerA)
        XCTAssertFalse(tools.sessionTrusted)
        XCTAssertTrue(tools.selectedContacts.isEmpty)
        XCTAssertEqual(tools.statusText, "Watch not connected")
    }

    func testReconnectAcceptsNewSessionIDsAfterDisconnect() {
        let tools = makeTools(trusted: peerA)
        connect(tools, peerA, helloID: 9)
        command(tools, .cancel, 10, from: peerA)

        tools.disconnect()
        connect(tools, peerA, helloID: 1)
        command(tools, .cancel, 2, from: peerA)

        XCTAssertEqual(results().map(\.id), [10, 2])
    }

    func testRevokeSendsClearThenZeroStateAndForgetsPeer() {
        let tools = makeTools(trusted: peerA, grants: ToolGrants(camera: true, ring: true, contacts: true))
        connect(tools, peerA, helloID: 3)
        XCTAssertTrue(tools.addContact(name: "Synthetic Ann", number: "+15550100"))
        sent.removeAll()

        tools.revokeTrust()

        XCTAssertEqual(sent.first?.op, ToolOp.clear.rawValue)
        XCTAssertEqual(sent.last?.op, ToolOp.state.rawValue)
        XCTAssertEqual(sent.last?.id, 3)
        XCTAssertEqual(sent.last?.payload, [0])
        XCTAssertNil(tools.trustedPeer)
        XCTAssertEqual(tools.grants, .none)
        XCTAssertTrue(tools.selectedContacts.isEmpty)
        XCTAssertFalse(tools.sessionTrusted)
        XCTAssertNil(ToolTrustStore(defaults: defaults).trustedPeer)
        XCTAssertEqual(ToolTrustStore(defaults: defaults).grants.bits, 0)
    }

    func testRevokeWhileDisconnectedSendsNothing() {
        let tools = makeTools(trusted: peerA, grants: ToolGrants(contacts: true))

        tools.revokeTrust()

        XCTAssertTrue(sent.isEmpty)
        XCTAssertNil(tools.trustedPeer)
        XCTAssertNil(ToolTrustStore(defaults: defaults).trustedPeer)
    }

    func testRevokedPeerReturnsAsUntrusted() {
        let tools = makeTools(trusted: peerA)
        tools.revokeTrust()

        connect(tools, peerA, helloID: 5)

        XCTAssertEqual(tools.pendingPeer, peerA)
        XCTAssertFalse(tools.sessionTrusted)
        XCTAssertEqual(lastState()?.payload, [0])
    }

    // MARK: contacts

    func testAddContactRequiresTrustAndContactsGrant() {
        let tools = makeTools(trusted: peerA, grants: ToolGrants(camera: true))
        connect(tools, peerA)

        XCTAssertFalse(tools.addContact(name: "Synthetic Ann", number: "+15550100"))
        XCTAssertTrue(tools.selectedContacts.isEmpty)
        XCTAssertTrue(contactFrames().isEmpty)
    }

    func testAddContactWhileUntrustedSendsNothing() {
        let tools = makeTools(grants: ToolGrants(contacts: true))
        connect(tools, peerA)

        XCTAssertFalse(tools.addContact(name: "Synthetic Ann", number: "+15550100"))
        XCTAssertTrue(contactFrames().isEmpty)
    }

    func testAddContactSendsChunksThatReassembleToTrimmedFields() {
        let tools = makeTools(trusted: peerA, grants: ToolGrants(contacts: true))
        connect(tools, peerA)

        XCTAssertTrue(tools.addContact(name: "  Synthetic Ann  ", number: " +15550100 "))

        let chunks = contactFrames()
        XCTAssertEqual(chunks.count, 2) // 13 + NUL + 9 = 23 bytes
        XCTAssertEqual(Set(chunks.map(\.id)).count, 1)
        XCTAssertEqual(chunks.map { $0.payload[0] }, [0, 1])
        XCTAssertEqual(chunks.map { $0.payload[1] }, [2, 2])
        let joined = chunks.flatMap { $0.payload.dropFirst(2) }
        XCTAssertEqual(joined, Array("Synthetic Ann".utf8) + [0] + Array("+15550100".utf8))
        XCTAssertTrue(tools.selectedContacts.isEmpty)
        command(tools, .result, chunks[0].id, [0], from: peerA)
        XCTAssertEqual(tools.selectedContacts.map(\.name), ["Synthetic Ann"])
        XCTAssertEqual(tools.selectedContacts.map(\.number), ["+15550100"])
    }

    func testContactSelectionIsCappedAtFive() {
        let tools = makeTools(trusted: peerA, grants: ToolGrants(contacts: true))
        connect(tools, peerA)

        for index in 0..<CompanionTools.maxSelectedContacts {
            XCTAssertTrue(tools.addContact(name: "Ann \(index)", number: "+1555010\(index)"))
            command(tools, .result, contactFrames().last!.id, [0], from: peerA)
        }
        XCTAssertFalse(tools.addContact(name: "Extra", number: "+15550199"))
        XCTAssertEqual(tools.selectedContacts.count, 5)
    }

    func testContactFailureAndRevocationDoNotConsumeSlots() {
        let tools = makeTools(trusted: peerA, grants: ToolGrants(contacts: true))
        connect(tools, peerA)
        let picker = tools.contactSession
        var discarded: [UInt32] = []
        tools.discardContact = { discarded.append($0) }
        XCTAssertTrue(tools.addContact(name: "Test", number: "1"))
        let first = contactFrames().last!.id
        command(tools, .result, first, [3], from: peerA)
        XCTAssertTrue(tools.selectedContacts.isEmpty)
        XCTAssertTrue(tools.addContact(name: "Test", number: "1"))
        let retry = contactFrames().last!.id
        tools.setGrant(.contacts, false)
        XCTAssertNotEqual(picker, tools.contactSession)
        XCTAssertEqual(discarded, [first, retry])
        command(tools, .result, retry, [0], from: peerA)
        XCTAssertTrue(tools.selectedContacts.isEmpty)
    }

    func testCameraGrantWithoutPreviewCannotActivateShutter() {
        let tools = makeTools(trusted: peerA, grants: ToolGrants(camera: true))
        connect(tools, peerA)
        command(tools, .capture, 2, [0, 1], from: peerA)
        XCTAssertEqual(resultCodes(), [ToolResultCode.unavailable.rawValue])
        XCTAssertFalse(tools.captureActive)
        XCTAssertFalse(tools.cameraReady)
    }

    func testBlankOrNulContactFieldsAreRejectedBeforeSending() {
        let tools = makeTools(trusted: peerA, grants: ToolGrants(contacts: true))
        connect(tools, peerA)

        XCTAssertFalse(tools.addContact(name: "   ", number: "+15550100"))
        XCTAssertFalse(tools.addContact(name: "Ann", number: ""))
        XCTAssertFalse(tools.addContact(name: "A\0B", number: "+15550100"))
        XCTAssertTrue(contactFrames().isEmpty)
        XCTAssertTrue(tools.selectedContacts.isEmpty)
    }
}

/// Per-watch consent in ToolTrustStore. Selection never grants trust: only the `trustedPeer`
/// setter confirms a peer. Isolated UserDefaults suite per test; synthetic UUIDs only.
final class ToolTrustStoreWatchTests: XCTestCase {

    private var suiteName = ""
    private var defaults: UserDefaults!

    private let peerA = UUID(uuidString: "00000000-0000-0000-0000-0000000000A2")!
    private let peerB = UUID(uuidString: "00000000-0000-0000-0000-0000000000B2")!
    private let peerC = UUID(uuidString: "00000000-0000-0000-0000-0000000000C2")!

    private let legacyPeerKey = "companionTools.trustedPeer.v1"
    private let legacyGrantsKey = "companionTools.grants.v1"

    override func setUp() {
        super.setUp()
        suiteName = "ToolTrustStoreWatchTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    /// Confirms `peer` the way the UI does: select, then persist trust.
    private func confirm(_ store: ToolTrustStore, _ peer: UUID, grants: ToolGrants = .none) {
        store.selectWatch(peer)
        store.trustedPeer = peer
        store.grants = grants
    }

    // MARK: selection does not trust

    func testSelectingUnconfirmedWatchDoesNotTrust() {
        let store = ToolTrustStore(defaults: defaults)

        store.selectWatch(peerA)

        XCTAssertEqual(store.selectedPeer, peerA)
        XCTAssertNil(store.trustedPeer)
        XCTAssertEqual(store.grants, .none)
        XCTAssertNil(ToolTrustStore(defaults: defaults).trustedPeer)
    }

    func testGrantsWithoutConfirmationAreNotStored() {
        let store = ToolTrustStore(defaults: defaults)
        store.selectWatch(peerA)

        store.grants = ToolGrants(camera: true, ring: true, contacts: true)

        XCTAssertEqual(store.grants, .none)
        XCTAssertNil(ToolTrustStore(defaults: defaults).trustedPeer)
        XCTAssertEqual(defaults.dictionary(forKey: "companionTools.peerTrust.v2") as? [String: Int] ?? [:], [:])
    }

    func testConfirmationRequiresSetterAfterSelect() {
        let store = ToolTrustStore(defaults: defaults)
        store.selectWatch(peerA)
        XCTAssertNil(store.trustedPeer)

        store.trustedPeer = peerA
        store.grants = ToolGrants(camera: true)

        XCTAssertEqual(store.trustedPeer, peerA)
        XCTAssertEqual(store.grants, ToolGrants(camera: true))
    }

    func testSelectWatchSwitchesTrustedPeerAndNilClearsIt() {
        let store = ToolTrustStore(defaults: defaults)
        confirm(store, peerA)
        confirm(store, peerB)
        XCTAssertEqual(store.trustedPeer, peerB)

        store.selectWatch(peerA)
        XCTAssertEqual(store.trustedPeer, peerA)

        store.selectWatch(nil)
        XCTAssertNil(store.selectedPeer)
        XCTAssertNil(store.trustedPeer)
        XCTAssertEqual(store.grants, .none)
    }

    func testGrantsAreScopedToSelectedWatch() {
        let store = ToolTrustStore(defaults: defaults)
        confirm(store, peerA, grants: ToolGrants(camera: true))
        confirm(store, peerB, grants: ToolGrants(ring: true))

        store.selectWatch(peerA)
        XCTAssertEqual(store.grants, ToolGrants(camera: true))
        store.selectWatch(peerB)
        XCTAssertEqual(store.grants, ToolGrants(ring: true))
    }

    // MARK: restart and persisted selection

    func testRestartWithTwoWatchesDoesNotTrustUntilSelected() {
        let store = ToolTrustStore(defaults: defaults)
        confirm(store, peerA, grants: ToolGrants(contacts: true))
        confirm(store, peerB)

        let restored = ToolTrustStore(defaults: defaults)

        XCTAssertNil(restored.selectedPeer)
        XCTAssertNil(restored.trustedPeer)
        XCTAssertFalse(restored.selectionIsExplicit)
    }

    func testRestartAppliesPersistedSelectionOnlyAfterSelectWatch() {
        let store = ToolTrustStore(defaults: defaults)
        confirm(store, peerA, grants: ToolGrants(contacts: true))
        confirm(store, peerB, grants: ToolGrants(ring: true))
        store.selectWatch(peerA)

        let restored = ToolTrustStore(defaults: defaults)
        restored.selectWatch(peerA)

        XCTAssertTrue(restored.selectionIsExplicit)
        XCTAssertEqual(restored.trustedPeer, peerA)
        XCTAssertEqual(restored.grants, ToolGrants(contacts: true))
    }

    // MARK: forget

    func testForgetInactiveWatchKeepsActiveSelectionAndGrants() {
        let store = ToolTrustStore(defaults: defaults)
        confirm(store, peerA, grants: ToolGrants(camera: true))
        confirm(store, peerB, grants: ToolGrants(ring: true))

        store.forgetWatch(peerA)

        XCTAssertEqual(store.trustedPeer, peerB)
        XCTAssertEqual(store.grants, ToolGrants(ring: true))
    }

    func testForgetActiveWatchClearsSelectionWithoutAutoSelection() {
        let store = ToolTrustStore(defaults: defaults)
        confirm(store, peerA, grants: ToolGrants(camera: true))
        confirm(store, peerB, grants: ToolGrants(ring: true))

        store.forgetWatch(peerB)

        XCTAssertNil(store.selectedPeer)
        XCTAssertNil(store.trustedPeer)
        XCTAssertEqual(store.grants, .none)
        XCTAssertNil(ToolTrustStore(defaults: defaults).trustedPeer)
    }

    func testForgottenWatchDoesNotRevokeGrantsOnReselect() {
        let store = ToolTrustStore(defaults: defaults)
        confirm(store, peerA, grants: ToolGrants(camera: true, contacts: true))
        store.forgetWatch(peerA)

        store.selectWatch(peerA)

        XCTAssertNil(store.trustedPeer)
        XCTAssertEqual(store.grants, .none)
    }

    // MARK: clear

    func testClearAffectsCurrentWatchOnly() {
        let store = ToolTrustStore(defaults: defaults)
        confirm(store, peerA, grants: ToolGrants(camera: true))
        confirm(store, peerB, grants: ToolGrants(ring: true))

        store.clear()

        XCTAssertNil(store.trustedPeer)
        XCTAssertEqual(store.grants, .none)

        store.selectWatch(peerA)
        XCTAssertEqual(store.grants, ToolGrants(camera: true))
    }

    // MARK: legacy migration

    func testLegacySingleWatchMigratesOnceAndRemovesLegacyKeys() {
        defaults.set(peerA.uuidString, forKey: legacyPeerKey)
        defaults.set(ToolGrants(camera: true, contacts: true).bits, forKey: legacyGrantsKey)

        let store = ToolTrustStore(defaults: defaults)
        store.selectWatch(peerA)

        XCTAssertEqual(store.trustedPeer, peerA)
        XCTAssertEqual(store.grants, ToolGrants(camera: true, contacts: true))
        XCTAssertNil(defaults.object(forKey: legacyPeerKey))
        XCTAssertNil(defaults.object(forKey: legacyGrantsKey))
    }

    func testLegacyMigrationDoesNotGiveOtherWatchesGrants() {
        defaults.set(peerA.uuidString, forKey: legacyPeerKey)
        defaults.set(ToolGrants(ring: true).bits, forKey: legacyGrantsKey)
        _ = ToolTrustStore(defaults: defaults)

        let store = ToolTrustStore(defaults: defaults)
        confirm(store, peerB)

        store.selectWatch(peerB)
        XCTAssertEqual(store.grants, .none)
        store.selectWatch(peerA)
        XCTAssertEqual(store.grants, ToolGrants(ring: true))
    }

    func testMigrationIsIdempotentAndExistingRecordWins() {
        defaults.set(peerA.uuidString, forKey: legacyPeerKey)
        defaults.set(ToolGrants(camera: true).bits, forKey: legacyGrantsKey)
        let first = ToolTrustStore(defaults: defaults)
        confirm(first, peerA, grants: ToolGrants(contacts: true))

        defaults.set(peerA.uuidString, forKey: legacyPeerKey)
        defaults.set(ToolGrants(camera: true).bits, forKey: legacyGrantsKey)
        let second = ToolTrustStore(defaults: defaults)
        second.selectWatch(peerA)

        XCTAssertEqual(second.grants, ToolGrants(contacts: true))
        XCTAssertNil(defaults.object(forKey: legacyPeerKey))
        XCTAssertNil(defaults.object(forKey: legacyGrantsKey))
    }

    func testLegacyGrantsWithoutPeerAreDroppedWithoutTrust() {
        defaults.set(ToolGrants(camera: true).bits, forKey: legacyGrantsKey)

        let store = ToolTrustStore(defaults: defaults)
        store.selectWatch(peerC)

        XCTAssertNil(store.trustedPeer)
        XCTAssertEqual(store.grants, .none)
        XCTAssertNil(defaults.object(forKey: legacyGrantsKey))
    }

    // MARK: isolation

    func testNoGrantLeaksAcrossSuites() throws {
        let otherSuite = "ToolTrustStoreWatchTests.other.\(UUID().uuidString)"
        let other = try XCTUnwrap(UserDefaults(suiteName: otherSuite))
        defer { other.removePersistentDomain(forName: otherSuite) }
        confirm(ToolTrustStore(defaults: defaults), peerA, grants: ToolGrants(camera: true, ring: true, contacts: true))

        let fresh = ToolTrustStore(defaults: other)
        fresh.selectWatch(peerA)

        XCTAssertNil(fresh.trustedPeer)
        XCTAssertEqual(fresh.grants, .none)
    }
}

/// CompanionTools with explicit selection: other peers are rejected, switching clears transient state,
/// and selecting an unconfirmed watch never trusts it. Main actor. Isolated UserDefaults per test.
/// Never calls ring.start() or camera capture, so no hardware or permission prompts.
@MainActor
final class CompanionToolsSelectionTests: XCTestCase {

    private var suiteName = ""
    private var defaults: UserDefaults!
    private var sent: [ToolFrame] = []
    private var discarded: [UInt32] = []

    private let peerA = UUID(uuidString: "00000000-0000-0000-0000-0000000000A3")!
    private let peerB = UUID(uuidString: "00000000-0000-0000-0000-0000000000B3")!

    override func setUp() {
        super.setUp()
        suiteName = "CompanionToolsSelectionTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        sent = []
        discarded = []
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    private func makeTools(_ store: ToolTrustStore? = nil) -> CompanionTools {
        let tools = CompanionTools(store: store ?? ToolTrustStore(defaults: defaults))
        tools.send = { [unowned self] frame in self.sent.append(frame) }
        tools.discardContact = { [unowned self] id in self.discarded.append(id) }
        return tools
    }

    private func connect(_ tools: CompanionTools, _ peer: UUID, helloID: UInt32 = 1) {
        tools.receive(ToolFrame(op: ToolOp.hello.rawValue, id: helloID, payload: []), peer: peer)
    }

    private func command(_ tools: CompanionTools, _ op: ToolOp, _ id: UInt32,
                         _ payload: [UInt8] = [], from peer: UUID) {
        tools.receive(ToolFrame(op: op.rawValue, id: id, payload: payload), peer: peer)
    }

    private func results() -> [ToolFrame] {
        sent.filter { $0.op == ToolOp.result.rawValue }
    }

    /// Persists trust for both peers through the store, as the confirmation UI would.
    private func trustBoth(grantsA: ToolGrants = .none, grantsB: ToolGrants = .none) {
        let store = ToolTrustStore(defaults: defaults)
        store.selectWatch(peerA)
        store.trustedPeer = peerA
        store.grants = grantsA
        store.selectWatch(peerB)
        store.trustedPeer = peerB
        store.grants = grantsB
    }

    // MARK: selection never trusts

    func testSelectingUnconfirmedWatchShowsConfirmationNotTrust() {
        let tools = makeTools()
        tools.selectWatch(peerA)

        connect(tools, peerA, helloID: 0x42)

        XCTAssertEqual(tools.pendingPeer, peerA)
        XCTAssertFalse(tools.sessionTrusted)
        XCTAssertNil(tools.trustedPeer)
        XCTAssertEqual(tools.grants, .none)
    }

    func testGrantToggleBeforeConfirmationIsIgnored() {
        let tools = makeTools()
        tools.selectWatch(peerA)
        connect(tools, peerA)

        tools.setGrant(.camera, true)
        tools.setGrant(.contacts, true)

        XCTAssertEqual(tools.grants, .none)
        XCTAssertEqual(ToolTrustStore(defaults: defaults).grants, .none)
        XCTAssertNil(ToolTrustStore(defaults: defaults).trustedPeer)
    }

    func testConfirmThenGrantPersistsForSelectedWatchOnly() {
        let tools = makeTools()
        tools.selectWatch(peerA)
        connect(tools, peerA)
        tools.confirmPendingPeer()

        tools.setGrant(.contacts, true)

        XCTAssertEqual(tools.trustedPeer, peerA)
        XCTAssertEqual(tools.grants, ToolGrants(contacts: true))
        XCTAssertEqual(ToolTrustStore(defaults: defaults).trustedPeer, peerA)
    }

    // MARK: explicit selection rejects other peers

    func testExplicitSelectionRejectsHelloFromOtherPeer() {
        trustBoth()
        let tools = makeTools()
        tools.selectWatch(peerA)

        connect(tools, peerB, helloID: 3)

        XCTAssertNil(tools.connectedPeer)
        XCTAssertNil(tools.pendingPeer)
        XCTAssertFalse(tools.sessionTrusted)
        XCTAssertTrue(sent.isEmpty)
    }

    func testExplicitSelectionRejectsCommandsFromOtherPeer() {
        trustBoth(grantsA: ToolGrants(ring: true))
        let tools = makeTools()
        tools.selectWatch(peerA)
        connect(tools, peerA, helloID: 1)
        sent.removeAll()

        command(tools, .cancel, 2, from: peerB)
        command(tools, .stop, 3, from: peerB)

        XCTAssertTrue(results().isEmpty)
        XCTAssertEqual(tools.connectedPeer, peerA)
    }

    func testSelectingNilRejectsEveryPeer() {
        trustBoth()
        let tools = makeTools()
        tools.selectWatch(nil)

        connect(tools, peerA)
        connect(tools, peerB, helloID: 2)

        XCTAssertNil(tools.connectedPeer)
        XCTAssertNil(tools.pendingPeer)
        XCTAssertNil(tools.trustedPeer)
        XCTAssertEqual(tools.statusText, "No trusted watch")
    }

    // MARK: switching clears transient state

    func testSwitchingWatchClearsContactTransferAndSelection() {
        trustBoth(grantsA: ToolGrants(contacts: true))
        let tools = makeTools()
        tools.selectWatch(peerA)
        connect(tools, peerA)
        XCTAssertTrue(tools.addContact(name: "Synthetic Ann", number: "+15550100"))
        let transfer = sent.last(where: { $0.op == ToolOp.contact.rawValue })!.id
        let picker = tools.contactSession

        tools.selectWatch(peerB)

        XCTAssertTrue(tools.selectedContacts.isEmpty)
        XCTAssertNil(tools.contactStatus)
        XCTAssertNotEqual(picker, tools.contactSession)
        XCTAssertTrue(discarded.contains(transfer))
        XCTAssertNil(tools.connectedPeer)
        XCTAssertFalse(tools.sessionTrusted)
    }

    func testSwitchingWatchDropsPendingConfirmation() {
        let tools = makeTools()
        tools.selectWatch(peerA)
        connect(tools, peerA)
        XCTAssertEqual(tools.pendingPeer, peerA)

        tools.selectWatch(peerB)

        XCTAssertNil(tools.pendingPeer)
        XCTAssertNil(tools.pendingCode)
        XCTAssertFalse(tools.pendingReplacesTrust)
    }

    func testOldWatchCannotSendResultsAfterSwitch() {
        trustBoth(grantsA: ToolGrants(contacts: true))
        let tools = makeTools()
        tools.selectWatch(peerA)
        connect(tools, peerA)
        XCTAssertTrue(tools.addContact(name: "Synthetic Ann", number: "+15550100"))
        let transfer = sent.last(where: { $0.op == ToolOp.contact.rawValue })!.id

        tools.selectWatch(peerB)
        tools.receive(ToolFrame(op: ToolOp.result.rawValue, id: transfer, payload: [0]), peer: peerA)

        XCTAssertTrue(tools.selectedContacts.isEmpty)
    }

    func testSwitchingToTrustedWatchStartsWithItsOwnGrants() {
        trustBoth(grantsA: ToolGrants(contacts: true), grantsB: ToolGrants(camera: true))
        let tools = makeTools()

        tools.selectWatch(peerA)
        XCTAssertEqual(tools.grants, ToolGrants(contacts: true))
        tools.selectWatch(peerB)
        XCTAssertEqual(tools.grants, ToolGrants(camera: true))
        XCTAssertEqual(tools.trustedPeer, peerB)
    }

    // MARK: restart

    func testRestartDoesNotAdoptTrustUntilSelectWatch() {
        trustBoth(grantsA: ToolGrants(contacts: true))

        let tools = makeTools()
        XCTAssertNil(tools.trustedPeer)

        tools.selectWatch(peerA)
        XCTAssertEqual(tools.trustedPeer, peerA)
        XCTAssertEqual(tools.grants, ToolGrants(contacts: true))
    }
}
