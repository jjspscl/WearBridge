import XCTest
import CoreBluetooth
@testable import AncsBridge

final class AncsBridgeTests: XCTestCase {

    func testDiscoveryPersistsOnlyNewOrRenamedWatches() {
        let first = UUID(), second = UUID(), unrelated = UUID()
        var list = WatchDiscovery(saved: [])
        XCTAssertFalse(list.merge([unrelated: "Synthetic speaker"]))
        XCTAssertTrue(list.rows.isEmpty)
        XCTAssertTrue(list.merge([first: "Pixel Watch", second: "Galaxy Watch"]))
        XCTAssertEqual(list.rows.map(\.id), [second, first])
        let rows = list.rows
        for _ in 0..<60 {
            XCTAssertFalse(list.merge([second: "Galaxy Watch", first: "Pixel Watch"]))
            XCTAssertEqual(list.rows, rows)
        }
        XCTAssertFalse(list.merge([first: "Pixel Watch"]))
        XCTAssertEqual(list.rows.map(\.id), [first, second])
        XCTAssertEqual(list.rows.map(\.isConnected), [true, false])
        XCTAssertTrue(list.merge([first: "Renamed"]))
        XCTAssertEqual(list.saved.count, 2)
        XCTAssertEqual(list.rows.first?.name, "Renamed")
        XCTAssertFalse(list.merge([:]))
        XCTAssertFalse(list.rows.contains(where: \.isConnected))
    }

    func testDiscoveryRestoresOfflineListWithoutRewriting() {
        let id = UUID()
        let now = Date(timeIntervalSince1970: 200_000)
        var list = WatchDiscovery(saved: [PersistedWatch(id: id.uuidString, name: "Saved", lastSeen: now)])
        XCTAssertFalse(list.merge([:], now: now))
        XCTAssertEqual(list.rows, [DiscoveredWatch(id: id, name: "Saved", isConnected: false)])
        XCTAssertFalse(list.merge([id: "Saved"], now: now.addingTimeInterval(60)))
        XCTAssertEqual(list.rows, [DiscoveredWatch(id: id, name: "Saved", isConnected: true)])
        XCTAssertFalse(list.merge([id: "", UUID(): ""], now: now.addingTimeInterval(120)))
        XCTAssertEqual(list.rows, [DiscoveredWatch(id: id, name: "Saved", isConnected: true)])
    }

    func testLastSeenUpdatesAtMostOncePerDay() {
        let id = UUID()
        let t0 = Date(timeIntervalSince1970: 300_000)
        var list = WatchDiscovery(saved: [])
        XCTAssertTrue(list.merge([id: "Pixel Watch"], now: t0))
        XCTAssertEqual(list.saved.first?.lastSeen, t0)
        XCTAssertFalse(list.merge([id: "Pixel Watch"], now: t0.addingTimeInterval(3_600)))
        XCTAssertFalse(list.merge([id: "Pixel Watch"], now: t0.addingTimeInterval(86_399)))
        XCTAssertEqual(list.saved.first?.lastSeen, t0)
        XCTAssertTrue(list.merge([id: "Pixel Watch"], now: t0.addingTimeInterval(86_400)))
        XCTAssertEqual(list.saved.first?.lastSeen, t0.addingTimeInterval(86_400))
    }

    func testOfflineWatchLastSeenIsNotRefreshed() {
        let id = UUID()
        let t0 = Date(timeIntervalSince1970: 400_000)
        var list = WatchDiscovery(saved: [PersistedWatch(id: id.uuidString, name: "Saved", lastSeen: t0)])
        XCTAssertFalse(list.merge([:], now: t0.addingTimeInterval(2 * 86_400)))
        XCTAssertEqual(list.saved.first?.lastSeen, t0)
    }

    func testPriorPersistedDataWithoutLastSeenStillDecodes() throws {
        let id = UUID()
        let json = Data("[{\"id\":\"\(id.uuidString)\",\"name\":\"Saved\"}]".utf8)
        let decoded = try JSONDecoder().decode([PersistedWatch].self, from: json)
        XCTAssertEqual(decoded, [PersistedWatch(id: id.uuidString, name: "Saved")])
        XCTAssertNil(decoded.first?.lastSeen)
        var list = WatchDiscovery(saved: decoded)
        XCTAssertTrue(list.merge([id: "Saved"], now: Date(timeIntervalSince1970: 500_000)))
        XCTAssertNotNil(list.saved.first?.lastSeen)
    }

    func testForgetOfflineRemovesOnlyListedOfflineWatches() {
        let online = UUID(), offline = UUID(), other = UUID()
        var list = WatchDiscovery(saved: [])
        XCTAssertTrue(list.merge([online: "Pixel Watch", offline: "Galaxy Watch", other: "Ticwatch"]))
        XCTAssertFalse(list.merge([online: "Pixel Watch", other: "Ticwatch"]), "Link changes alone require no persistence")

        XCTAssertTrue(list.forgetOffline([offline, online]))

        XCTAssertEqual(Set(list.saved.map(\.id)), [online.uuidString, other.uuidString])
        XCTAssertEqual(list.rows.map(\.id).sorted { $0.uuidString < $1.uuidString },
                       [online, other].sorted { $0.uuidString < $1.uuidString })
        XCTAssertFalse(list.rows.contains { $0.id == offline })
    }

    func testForgetOfflineWithNothingToRemoveReturnsFalse() {
        let id = UUID()
        var list = WatchDiscovery(saved: [PersistedWatch(id: id.uuidString, name: "Saved")])
        XCTAssertFalse(list.forgetOffline([UUID()]))
        XCTAssertFalse(list.forgetOffline([]))
        XCTAssertEqual(list.saved.map(\.id), [id.uuidString])
    }

    func testCleanupExcludesReconnectedWatchAndUnknownAge() {
        let old = UUID(), online = UUID(), legacy = UUID()
        let now = Date(timeIntervalSince1970: 5_000_000)
        var list = WatchDiscovery(saved: [.init(id: legacy.uuidString, name: "Legacy")])
        XCTAssertTrue(list.merge([old: "Galaxy Watch", online: "Pixel Watch"], now: now.addingTimeInterval(-31 * 86400)))
        XCTAssertTrue(list.merge([online: "Pixel Watch"], now: now))
        XCTAssertEqual(list.unusedIDs(now: now), [old])
        XCTAssertTrue(list.merge([old: "Galaxy Watch"], now: now))
        XCTAssertFalse(list.forgetOffline([old]))
    }

    func testSubscriptionNeedsRecentHandshakeToShowConnected() {
        let now = Date(timeIntervalSince1970: 10_000)
        XCTAssertEqual(BridgeState.current(bluetooth: .poweredOff, subscribed: true, signal: now, now: now), .off)
        XCTAssertEqual(BridgeState.current(bluetooth: .poweredOn, subscribed: false, signal: now, now: now), .offline)
        XCTAssertEqual(BridgeState.current(bluetooth: .poweredOn, subscribed: true, signal: nil, now: now), .waiting)
        XCTAssertEqual(BridgeState.current(bluetooth: .poweredOn, subscribed: true, signal: now, now: now), .connected)
        XCTAssertEqual(BridgeState.current(bluetooth: .poweredOn, subscribed: true, signal: now.addingTimeInterval(-361), now: now), .stale)
    }

    func testConnectionHistoryIsBoundedLocalAndExportsOnlyCounts() throws {
        let suite = "history-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = ConnectionHistory(defaults: defaults)
        history.record(.bluetoothOff)
        for i in 1...30 { history.record(.ready, at: Date(timeIntervalSince1970: Double(i))) }
        let restored = ConnectionHistory(defaults: defaults)
        XCTAssertEqual(restored.entries.count, 30)
        XCTAssertEqual(restored.entries.first?.date, Date(timeIntervalSince1970: 30))
        XCTAssertEqual(restored.report, """
        WearBridge connection diagnostics
        Most recent events: 30
        Watch subscribed: 0
        Watch disconnected: 0
        Bridge handshake received: 30
        Repair requested: 0
        Bluetooth off: 0
        Bluetooth on: 0
        Bluetooth access denied: 0
        """)
        restored.clear()
        XCTAssertTrue(ConnectionHistory(defaults: defaults).entries.isEmpty)
    }

    // MARK: - Quick reply URL

    func testQuickReplyURLEncodesQuerySeparators() throws {
        let url = try XCTUnwrap(QuickReplyLauncher.shortcutURL(for: "Mom & Dad|On my way = 5 min + traffic?"))
        XCTAssertEqual(url.absoluteString,
                       "shortcuts://run-shortcut?name=WearBridge%20Reply&input=text&text=Mom%20%26%20Dad%7COn%20my%20way%20%3D%205%20min%20%2B%20traffic%3F")
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(items.map(\.name), ["name", "input", "text"])
        XCTAssertEqual(items.last?.value, "Mom & Dad|On my way = 5 min + traffic?")
    }

    func testQuickReplyURLKeepsUnicode() throws {
        let url = try XCTUnwrap(QuickReplyLauncher.shortcutURL(for: "Léa|J'arrive 🚗"))
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(items.last?.value, "Léa|J'arrive 🚗")
    }

    // MARK: - Call state

    private let ringing = CallStateObserver.CallInfo(isOutgoing: false, hasConnected: false, hasEnded: false)
    private let answered = CallStateObserver.CallInfo(isOutgoing: false, hasConnected: true, hasEnded: false)
    private let ended = CallStateObserver.CallInfo(isOutgoing: false, hasConnected: true, hasEnded: true)
    private let outgoing = CallStateObserver.CallInfo(isOutgoing: true, hasConnected: true, hasEnded: false)

    func testIncomingCallLifecycle() {
        let idle = BLEConstants.callStateIdle
        XCTAssertEqual(CallStateObserver.state(of: [ringing], previous: idle), BLEConstants.callStateRinging)
        XCTAssertEqual(CallStateObserver.state(of: [answered], previous: BLEConstants.callStateRinging), BLEConstants.callStateActive)
        XCTAssertEqual(CallStateObserver.state(of: [ended], previous: BLEConstants.callStateActive), BLEConstants.callStateEnded)
        XCTAssertEqual(CallStateObserver.state(of: [], previous: BLEConstants.callStateEnded), BLEConstants.callStateEnded)
    }

    func testCallWaitingKeepsTheRingingCall() {
        // Ending the active call while a second one rings must not dismiss the ringing one.
        XCTAssertEqual(CallStateObserver.state(of: [ended, ringing], previous: BLEConstants.callStateRinging),
                       BLEConstants.callStateRinging)
        XCTAssertEqual(CallStateObserver.state(of: [answered, ringing], previous: BLEConstants.callStateActive),
                       BLEConstants.callStateRinging)
        // Declining the waiting call goes back to the active one.
        XCTAssertEqual(CallStateObserver.state(of: [answered, ended], previous: BLEConstants.callStateRinging),
                       BLEConstants.callStateActive)
    }

    func testOutgoingCallsAreIgnored() {
        XCTAssertEqual(CallStateObserver.state(of: [outgoing], previous: BLEConstants.callStateIdle), BLEConstants.callStateIdle)
        XCTAssertEqual(CallStateObserver.state(of: [outgoing, ringing], previous: BLEConstants.callStateIdle),
                       BLEConstants.callStateRinging)
        XCTAssertEqual(CallStateObserver.state(of: [outgoing, ended], previous: BLEConstants.callStateRinging),
                       BLEConstants.callStateEnded)
    }
}

/// Multi-watch directory for companion tools. Isolated UserDefaults suite per test; synthetic UUIDs only.
final class WatchDirectoryTests: XCTestCase {

    private var suiteName = ""
    private var defaults: UserDefaults!

    private let peerA = UUID(uuidString: "00000000-0000-0000-0000-0000000000A1")!
    private let peerB = UUID(uuidString: "00000000-0000-0000-0000-0000000000B1")!
    private let peerC = UUID(uuidString: "00000000-0000-0000-0000-0000000000C1")!

    override func setUp() {
        super.setUp()
        suiteName = "WatchDirectoryTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    private func ids(_ directory: WatchDirectory) -> Set<UUID> {
        Set(directory.watches.map(\.id))
    }

    // MARK: observe

    func testFreshObserveSelectsOnlyInitialPeer() {
        let directory = WatchDirectory(defaults: defaults)

        directory.observe(peerA)

        XCTAssertEqual(directory.active, peerA)
        XCTAssertEqual(directory.watches.map(\.id), [peerA])
        XCTAssertTrue(directory.allows(peerA))
    }

    func testLaterObserveDoesNotListOrSelectExtraPeer() {
        let directory = WatchDirectory(defaults: defaults)
        directory.observe(peerA)

        directory.observe(peerB)

        XCTAssertEqual(directory.active, peerA)
        XCTAssertEqual(ids(directory), [peerA])
        XCTAssertFalse(directory.allows(peerB))
    }

    // MARK: select and switch

    func testSelectAddsAndSwitchesActiveWithoutDuplicates() {
        let directory = WatchDirectory(defaults: defaults)

        directory.select(peerA)
        directory.select(peerB)
        XCTAssertEqual(directory.active, peerB)
        XCTAssertEqual(ids(directory), [peerA, peerB])
        XCTAssertFalse(directory.allows(peerA))
        XCTAssertTrue(directory.allows(peerB))

        directory.select(peerA)
        XCTAssertEqual(directory.active, peerA)
        XCTAssertEqual(directory.watches.count, 2)
    }

    func testWatchNumbersAreDistinctAndStableAcrossSwitches() {
        let directory = WatchDirectory(defaults: defaults)
        directory.select(peerA)
        directory.select(peerB)
        let before = Dictionary(uniqueKeysWithValues: directory.watches.map { ($0.id, $0.number) })

        directory.select(peerA)

        XCTAssertEqual(Set(before.values).count, 2)
        for watch in directory.watches {
            XCTAssertEqual(watch.number, before[watch.id])
        }
    }

    // MARK: bind and nonce

    func testBindPermitsOnlyActivePeer() {
        let directory = WatchDirectory(defaults: defaults)
        directory.select(peerA)
        directory.select(peerB)

        XCTAssertFalse(directory.bind(7, to: peerA))
        XCTAssertNil(directory.nonce(for: peerA))

        XCTAssertTrue(directory.bind(7, to: peerB))
        XCTAssertEqual(directory.nonce(for: peerB), 7)
        XCTAssertTrue(directory.bind(7, to: peerB)) // same owner is idempotent
    }

    func testCallSharingDoesNotFollowSelectionOrRemoval() {
        let directory = WatchDirectory(defaults: defaults)
        directory.select(peerA)
        directory.setLiveCalls(true)
        directory.select(peerB)
        XCTAssertEqual(directory.selected?.liveCalls, false)
        let restored = WatchDirectory(defaults: defaults)
        restored.select(peerA)
        XCTAssertEqual(restored.selected?.liveCalls, true)
        restored.remove(peerA)
        restored.select(peerA)
        XCTAssertEqual(restored.selected?.liveCalls, false)
    }

    func testUnownedTriggerCacheCannotBeClaimedByMatchingNonce() {
        let settings = SettingsStore(defaults: defaults)
        settings.selectInstall(123)
        settings.addRemoteTrigger(kind: 0, payload: "example.old")
        let directory = WatchDirectory(defaults: defaults)
        directory.observe(peerA)
        settings.quarantineUnownedCaches(directory: directory)
        XCTAssertNil(settings.selectedInstallNonce)
        XCTAssertTrue(directory.bind(123, to: peerA))
        settings.selectInstall(123)
        XCTAssertTrue(settings.remoteTriggers.isEmpty)
        settings.addRemoteTrigger(kind: 0, payload: "example.current")
        settings.clearUnassignedCaches()
        let restored = SettingsStore(defaults: defaults)
        restored.quarantineUnownedCaches(directory: directory)
        XCTAssertEqual(restored.remoteTriggers.map(\.payload), ["example.current"])
    }

    func testBindRefusesNonceKnownToOtherPeer() {
        let directory = WatchDirectory(defaults: defaults)
        directory.select(peerA)
        XCTAssertTrue(directory.bind(7, to: peerA))

        directory.select(peerB)

        XCTAssertFalse(directory.bind(7, to: peerB))
        XCTAssertNil(directory.nonce(for: peerB))
        XCTAssertEqual(directory.nonce(for: peerA), 7)
    }

    func testBindRefusesNonceKnownToRemovedPeer() {
        let directory = WatchDirectory(defaults: defaults)
        directory.select(peerA)
        XCTAssertTrue(directory.bind(7, to: peerA))
        directory.remove(peerA)

        directory.select(peerB)

        XCTAssertFalse(directory.bind(7, to: peerB))
        XCTAssertNil(directory.nonce(for: peerB))
    }

    func testRemovalClearsAllInstallsOfOneWatchOnly() {
        let directory = WatchDirectory(defaults: defaults)
        let settings = SettingsStore(defaults: defaults)
        for (peer, nonce) in [(peerA, UInt32(1)), (peerA, 2), (peerB, 3)] {
            directory.select(peer)
            XCTAssertTrue(directory.bind(nonce, to: peer))
            settings.selectInstall(nonce)
            settings.addRemoteTrigger(kind: 0, payload: "example.test")
            settings.setWatchApps([RemoteAppInfo(packageName: "example.test", label: "Sample", standalone: true)],
                                  fetchedAt: Date(), for: nonce)
        }
        let installs = directory.installs(for: peerA)
        XCTAssertEqual(installs, [1, 2])
        settings.forgetInstalls(installs)
        directory.remove(peerA)
        let restored = SettingsStore(defaults: defaults)
        XCTAssertEqual(restored.selectedInstallNonce, 3)
        XCTAssertEqual(restored.watchApps.count, 1)
        XCTAssertEqual(restored.remoteTriggers.count, 1)
        for nonce in installs {
            restored.selectInstall(nonce)
            XCTAssertTrue(restored.remoteTriggers.isEmpty)
            XCTAssertTrue(restored.watchApps.isEmpty)
            XCTAssertNil(restored.watchAppsFetchedAt)
        }
    }

    // MARK: remove

    func testRemoveInactiveWatchKeepsActive() {
        let directory = WatchDirectory(defaults: defaults)
        directory.select(peerA)
        directory.select(peerB)

        directory.remove(peerA)

        XCTAssertEqual(directory.active, peerB)
        XCTAssertEqual(ids(directory), [peerB])
        XCTAssertTrue(directory.allows(peerB))
    }

    func testRemoveActiveWatchClearsActiveWithoutAutoSelection() {
        let directory = WatchDirectory(defaults: defaults)
        directory.select(peerA)
        directory.select(peerB)

        directory.remove(peerB)

        XCTAssertNil(directory.active)
        XCTAssertEqual(ids(directory), [peerA])
        XCTAssertFalse(directory.allows(peerA))
        XCTAssertFalse(directory.allows(peerB))
    }

    func testExplicitSelectReAddsRemovedWatch() {
        let directory = WatchDirectory(defaults: defaults)
        directory.select(peerA)
        directory.remove(peerA)
        XCTAssertNil(directory.active)

        directory.select(peerA)

        XCTAssertEqual(directory.active, peerA)
        XCTAssertEqual(ids(directory), [peerA])
        XCTAssertTrue(directory.allows(peerA))
    }

    // MARK: persistence and isolation

    func testStateRestoresOnNewInstance() {
        let directory = WatchDirectory(defaults: defaults)
        directory.select(peerA)
        directory.select(peerB)
        XCTAssertTrue(directory.bind(7, to: peerB))

        let restored = WatchDirectory(defaults: defaults)

        XCTAssertEqual(restored.active, peerB)
        XCTAssertEqual(ids(restored), [peerA, peerB])
        XCTAssertTrue(restored.allows(peerB))
        XCTAssertEqual(restored.nonce(for: peerB), 7)
        XCTAssertFalse(restored.bind(7, to: peerA))
    }

    func testRemovalPersistsAcrossInstances() {
        let directory = WatchDirectory(defaults: defaults)
        directory.select(peerA)
        directory.select(peerB)
        directory.remove(peerB)

        let restored = WatchDirectory(defaults: defaults)

        XCTAssertNil(restored.active)
        XCTAssertEqual(ids(restored), [peerA])
    }

    func testDirectoryDoesNotLeakAcrossSuites() throws {
        let otherSuite = "WatchDirectoryTests.other.\(UUID().uuidString)"
        let other = try XCTUnwrap(UserDefaults(suiteName: otherSuite))
        defer { other.removePersistentDomain(forName: otherSuite) }
        WatchDirectory(defaults: defaults).select(peerC)

        let fresh = WatchDirectory(defaults: other)

        XCTAssertNil(fresh.active)
        XCTAssertTrue(fresh.watches.isEmpty)
        XCTAssertFalse(fresh.allows(peerC))
    }

    // MARK: nickname and last connected

    func testRenameSetsNicknameAndKeepsSlotIdentity() {
        let directory = WatchDirectory(defaults: defaults)
        directory.select(peerA)
        directory.select(peerB)

        directory.rename(peerA, to: "Synthetic wrist")

        let renamed = directory.watches.first { $0.id == peerA }
        XCTAssertEqual(renamed?.nickname, "Synthetic wrist")
        XCTAssertEqual(renamed?.number, 1)
        XCTAssertEqual(renamed?.title, "Synthetic wrist")
        XCTAssertNil(directory.watches.first { $0.id == peerB }?.nickname)
        XCTAssertEqual(directory.active, peerB)
    }

    func testRenameTrimsAndLimitsTo24Characters() {
        let directory = WatchDirectory(defaults: defaults)
        directory.select(peerA)

        directory.rename(peerA, to: "  \(String(repeating: "a", count: 24))  ")
        XCTAssertEqual(directory.watches.first?.nickname, String(repeating: "a", count: 24))

        directory.rename(peerA, to: String(repeating: "b", count: 30))
        XCTAssertEqual(directory.watches.first?.nickname, String(repeating: "b", count: 24))

        directory.rename(peerA, to: "é")
        XCTAssertEqual(directory.watches.first?.nickname, "é")
    }

    func testRenameRestoresAfterRelaunch() {
        WatchDirectory(defaults: defaults).select(peerA)
        WatchDirectory(defaults: defaults).rename(peerA, to: "Synthetic")

        let restored = WatchDirectory(defaults: defaults)

        XCTAssertEqual(restored.watches.first { $0.id == peerA }?.nickname, "Synthetic")
    }

    func testRenameUnknownPeerIsNoOp() {
        let directory = WatchDirectory(defaults: defaults)
        directory.select(peerA)
        let before = directory.watches

        directory.rename(peerC, to: "Synthetic")

        XCTAssertEqual(directory.watches, before)
    }

    func testMarkConnectedRecordsDateAndPersists() {
        let directory = WatchDirectory(defaults: defaults)
        directory.select(peerA)
        let when = Date(timeIntervalSince1970: 600_000)

        directory.markConnected(peerA, at: when)

        XCTAssertEqual(directory.watches.first?.lastConnected, when)
        XCTAssertNil(directory.watches.first?.nickname)
        XCTAssertEqual(WatchDirectory(defaults: defaults).watches.first?.lastConnected, when)
    }

    func testMarkConnectedUnknownPeerIsNoOp() {
        let directory = WatchDirectory(defaults: defaults)
        directory.select(peerA)

        directory.markConnected(peerC, at: Date(timeIntervalSince1970: 1))

        XCTAssertNil(directory.watches.first { $0.id == peerA }?.lastConnected)
        XCTAssertEqual(ids(directory), [peerA])
    }

    func testPriorDirectoryDataWithoutNewFieldsStillRestores() {
        let json = """
        {"watches":[{"id":"\(peerA.uuidString)","number":1,"liveCalls":true}],\
        "active":"\(peerA.uuidString)","nextNumber":2,"owners":{}}
        """
        defaults.set(Data(json.utf8), forKey: "bridge.watchDirectory.v1")

        let restored = WatchDirectory(defaults: defaults)

        XCTAssertEqual(restored.active, peerA)
        XCTAssertEqual(restored.watches.map(\.id), [peerA])
        XCTAssertEqual(restored.watches.first?.number, 1)
        XCTAssertEqual(restored.watches.first?.liveCalls, true)
        XCTAssertNil(restored.watches.first?.nickname)
        XCTAssertNil(restored.watches.first?.lastConnected)
    }
}

/// Widget snapshot and deep-link contract. All values are synthetic.
final class BridgeWidgetSnapshotTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 100_000)

    private func snapshot(connected: Bool = true,
                          signal: Date? = nil,
                          battery: UInt8? = nil,
                          batteryDate: Date? = nil,
                          updated: Date? = nil) -> BridgeWidgetSnapshot {
        BridgeWidgetSnapshot(connected: connected,
                             signal: signal,
                             battery: battery,
                             batteryDate: batteryDate,
                             updated: updated ?? now)
    }

    // MARK: status

    func testDisconnectedReportsDisconnected() {
        XCTAssertEqual(snapshot(connected: false, signal: now).status(at: now), "Disconnected")
    }

    func testConnectedWithoutSignalIsWaiting() {
        XCTAssertEqual(snapshot(connected: true, signal: nil).status(at: now), "Waiting")
    }

    func testSignalAgeBoundaryAt360Seconds() {
        XCTAssertEqual(snapshot(signal: now.addingTimeInterval(-359)).status(at: now), "Connected")
        XCTAssertEqual(snapshot(signal: now.addingTimeInterval(-360)).status(at: now), "Stale")
    }

    func testFutureSignalIsStale() {
        XCTAssertEqual(snapshot(signal: now.addingTimeInterval(5)).status(at: now), "Stale")
    }

    func testUpdatedAgeBoundaryAt900SecondsIsStale() {
        let fresh = snapshot(signal: now, updated: now.addingTimeInterval(-899))
        XCTAssertEqual(fresh.status(at: now), "Connected")
        let old = snapshot(signal: now, updated: now.addingTimeInterval(-900))
        XCTAssertEqual(old.status(at: now), "Stale")
    }

    func testFutureUpdatedIsStale() {
        let future = snapshot(signal: now, updated: now.addingTimeInterval(1))
        XCTAssertEqual(future.status(at: now), "Stale")
    }

    // MARK: charge

    func testChargeReturnsFreshBatteryWithinWindow() {
        let s = snapshot(battery: 80, batteryDate: now.addingTimeInterval(-1799))
        XCTAssertEqual(s.charge(at: now), 80)
    }

    func testChargeExpiresAt1800Seconds() {
        let s = snapshot(battery: 80, batteryDate: now.addingTimeInterval(-1800))
        XCTAssertNil(s.charge(at: now))
    }

    func testBatteryAgeDoesNotExpireLiveConnection() {
        let s = snapshot(signal: now, battery: 65, batteryDate: now.addingTimeInterval(-1799))
        let later = now.addingTimeInterval(30)
        XCTAssertEqual(s.linkExpiry, now.addingTimeInterval(360))
        XCTAssertEqual(s.status(at: later), "Connected")
        XCTAssertNil(s.charge(at: later))
        XCTAssertEqual(s.lastCharge(at: later), 65)
        XCTAssertNil(snapshot(connected: false, signal: now).linkExpiry)
        XCTAssertNil(snapshot(battery: 255, batteryDate: now).lastCharge(at: later))
    }

    func testChargeRejectsFutureBatteryDate() {
        let s = snapshot(battery: 80, batteryDate: now.addingTimeInterval(10))
        XCTAssertNil(s.charge(at: now))
    }

    func testChargeRejectsValuesAbove100() {
        XCTAssertEqual(snapshot(battery: 100, batteryDate: now).charge(at: now), 100)
        XCTAssertNil(snapshot(battery: 101, batteryDate: now).charge(at: now))
        XCTAssertNil(snapshot(battery: 255, batteryDate: now).charge(at: now))
    }

    func testChargeIsIndependentOfConnection() {
        let s = snapshot(connected: false, battery: 42, batteryDate: now)
        XCTAssertEqual(s.charge(at: now), 42)
    }

    func testFutureUpdatedInvalidatesCharge() {
        let s = snapshot(battery: 42, batteryDate: now, updated: now.addingTimeInterval(1))
        XCTAssertNil(s.charge(at: now))
    }

    // MARK: refresh dates

    func testRefreshDatesAreFutureExpiriesSortedAndUnique() {
        let s = snapshot(connected: true,
                         signal: now.addingTimeInterval(-100),   // expiry now+260
                         battery: 50,
                         batteryDate: now.addingTimeInterval(-100), // expiry now+1700
                         updated: now.addingTimeInterval(-100))     // expiry now+800
        XCTAssertEqual(s.refreshDates(after: now), [
            now.addingTimeInterval(260),
            now.addingTimeInterval(800),
            now.addingTimeInterval(1700)
        ])
    }

    func testRefreshDatesOmitSignalWhenDisconnectedAndDeduplicate() {
        let shared = now.addingTimeInterval(500)
        let s = snapshot(connected: false,
                         signal: shared.addingTimeInterval(-360), // would expire at shared, but disconnected
                         battery: 50,
                         batteryDate: shared.addingTimeInterval(-1800),
                         updated: shared.addingTimeInterval(-900))
        XCTAssertEqual(s.refreshDates(after: now), [shared])
    }

    func testRefreshDatesExcludePastExpiries() {
        let s = snapshot(connected: true, signal: now.addingTimeInterval(-400), updated: now)
        XCTAssertEqual(s.refreshDates(after: now), [now.addingTimeInterval(900)])
    }

    // MARK: payload

    func testPayloadCarriesOnlyWidgetFields() throws {
        let s = snapshot(signal: now, battery: 77, batteryDate: now)
        let data = try JSONEncoder().encode(s)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let allowed: Set<String> = ["connected", "signal", "battery", "batteryDate", "updated"]
        XCTAssertTrue(Set(object.keys).isSubset(of: allowed))
        XCTAssertFalse(object.keys.contains { $0.lowercased().contains("id") })
        let decoded = try JSONDecoder().decode(BridgeWidgetSnapshot.self, from: data)
        XCTAssertEqual(decoded.battery, 77)
        XCTAssertEqual(decoded.updated, now)
    }
}

/// Deep-link destinations. Only wearbridge://<name> with a known name is accepted.
final class BridgeDestinationTests: XCTestCase {

    func testAcceptsKnownDestinations() throws {
        XCTAssertEqual(BridgeDestination(url: try XCTUnwrap(URL(string: "wearbridge://home"))), .home)
        XCTAssertEqual(BridgeDestination(url: try XCTUnwrap(URL(string: "wearbridge://tools"))), .tools)
        XCTAssertEqual(BridgeDestination(url: try XCTUnwrap(URL(string: "wearbridge://camera"))), .camera)
        XCTAssertEqual(BridgeDestination(url: try XCTUnwrap(URL(string: "wearbridge://find"))), .find)
        XCTAssertEqual(BridgeDestination(url: try XCTUnwrap(URL(string: "wearbridge://watches"))), .watches)
    }

    func testRejectsUnknownNames() throws {
        for raw in ["wearbridge://settings", "wearbridge://status", "wearbridge://"] {
            XCTAssertNil(BridgeDestination(url: try XCTUnwrap(URL(string: raw))), raw)
        }
    }

    func testRejectsOtherSchemes() throws {
        for raw in ["https://home", "shortcuts://home", "wearbridge+x://home"] {
            XCTAssertNil(BridgeDestination(url: try XCTUnwrap(URL(string: raw))), raw)
        }
    }

    func testRejectsQueryFragmentPathCredentialsAndPort() throws {
        for raw in [
            "wearbridge://home?x=1",
            "wearbridge://home?",
            "wearbridge://home#frag",
            "wearbridge://home#",
            "wearbridge://home/extra",
            "wearbridge://home/",
            "wearbridge://user@home",
            "wearbridge://user:pw@home",
            "wearbridge://home:8080"
        ] {
            XCTAssertNil(BridgeDestination(url: try XCTUnwrap(URL(string: raw))), raw)
        }
    }
}
