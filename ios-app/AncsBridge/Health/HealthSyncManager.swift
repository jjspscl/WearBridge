import Foundation
import Combine
import os.log

/// Channel the sync manager uses to push control notifications (ACK,
/// TIME_SYNC, PONG) back to the watch. Implemented by PeripheralManager.
/// Callers must invoke it on the main queue (HealthSyncManager guarantees this).
protocol HealthControlChannel: AnyObject {
    @discardableResult func sendHealthControl(_ data: Data) -> Bool
}

/// Orchestrates the health bridge on the iOS side:
/// health-data writes (B6) → decode → per-ID dedupe → HealthKit writes
/// → ACK of saved IDs via health-control (B5).
///
/// Invariants:
/// - Batches run strictly one at a time; each step starts after the previous
///   HealthKit completion (serial, completion-driven).
/// - All state for the link (install nonce, session, queued batches, open
///   workout) lives on `stateQueue`. A HELLO or `resetLink()` starts a new
///   session; work from an older session is never ACKed.
/// - Only record IDs that are saved (or already saved, i.e. duplicates) and
///   battery IDs are ACKed. Failed or denied records are retained by the watch
///   and processing continues with the next record.
/// - Saved IDs are persisted per install nonce BEFORE any ACK goes out.
/// - Every `channel.sendHealthControl` call happens on the main queue. ACKs
///   re-check session and nonce there before sending.
/// - Workouts: header + declared number of HR and GPS chunk records must arrive
///   contiguously. Only a complete workout is written and ACKed as a whole.
///   Incomplete workouts are never partially flushed.
final class HealthSyncManager: ObservableObject {

    private let logger = Logger(subsystem: "com.wearos.ancsbridge", category: "HealthSyncManager")
    private let writer: HealthKitWriter
    private let ackedStore: AckedRecordsStore
    /// Serial queue owning all link/batch state below.
    private let stateQueue = DispatchQueue(label: "com.wearos.ancsbridge.health-sync")

    weak var channel: HealthControlChannel?

    /// Supplies the trigger list stored for one install (SettingsStore). Pushed
    /// to the watch only for the install whose HELLO is bound to the session.
    var triggersProvider: ((UInt32) -> [RemoteTrigger])?

    /// Makes an install the selected watch (SettingsStore) on every HELLO.
    var installSelector: ((UInt32) -> Void)?

    /// Persists a fetched watch-app list for one install (SettingsStore).
    var appListPersister: ((UInt32, Date, [RemoteAppInfo]) -> Void)?

    @Published private(set) var isHealthKitAuthorized = false
    @Published private(set) var deniedMetrics: [HealthMetric] = []
    @Published private(set) var lastSync: Date?
    @Published private(set) var recordsWritten = 0
    @Published private(set) var perTypeCounts: [String: Int] = [:]
    @Published private(set) var pendingWorkout = false
    @Published private(set) var lastBatteryPercent: UInt8?
    /// Watch-reported time of the battery reading shown in `lastBatteryPercent`.
    /// Published after the percent so subscribers can read the matching percent.
    @Published private(set) var lastBatteryDate: Date?
    private var displayedInstall: UInt32?
    @Published private(set) var lastError: String?
    @Published private(set) var lastTriggerOutcome: TriggerOutcome?
    @Published private(set) var isFetchingWatchApps = false

    struct TriggerOutcome: Equatable {
        let index: UInt8
        let result: UInt8
        let at: Date
    }

    /// Main-queue mirror of the current session identity, used to gate ACK sends
    /// and delayed main-queue callbacks. `liveNonce` is nil until a HELLO binds one.
    private var liveSession: UInt64 = 0
    private var liveNonce: UInt32?
    /// Main-queue: BLE peer bound to the current session. A change resets all session state.
    private var activePeer: UUID?

    /// APP_LIST chunk reassembly (protocol §Watch app list). Transient: cleared on every session change.
    private var appListAssembler = AppListAssembler()
    private var appListTimeout: DispatchWorkItem?

    private static let appListTimeoutSeconds: TimeInterval = 5

    // MARK: stateQueue-owned state

    private var installNonce: UInt32?
    /// Bumped on every HELLO and resetLink(). Work from an older session is dropped.
    private var session: UInt64 = 0
    /// Import mask negotiated by CAPS for the current session. nil = legacy peer
    /// (no CAPS): every record type is accepted as before.
    private var negotiatedCaps: UInt32?
    private var batchQueue: [QueuedBatch] = []
    private var isProcessing = false
    private var pending: PendingWorkout?

    private struct QueuedBatch {
        let session: UInt64
        let nonce: UInt32
        let caps: UInt32?
        let records: [HealthRecord]
    }

    /// Progress through one batch. `saved` collects IDs to persist and ACK.
    private struct BatchRun {
        let session: UInt64
        let nonce: UInt32
        let caps: UInt32?
        let records: [HealthRecord]
        var index: Int
        var saved: [Int64]
    }

    /// Workout under construction. `hrSampleCount`/`gpsPointCount` in the header
    /// are RECORD counts (chunks), not sample counts.
    // Mutated only on stateQueue. Retain one buffer across a long workout instead
    // of copying all accumulated samples when appending each subsequent chunk.
    private final class PendingWorkout {
        let header: WorkoutHeader
        let headerId: Int64
        var ids: [Int64]
        var seen: Set<Int64>
        var hrSamples: [(timestampMs: Int64, bpm: UInt16)] = []
        var hrRecords = 0
        var gpsPoints: [GpsPoint] = []
        var gpsRecords = 0

        init(header: WorkoutHeader, headerId: Int64) {
            self.header = header
            self.headerId = headerId
            self.ids = [headerId]
            self.seen = [headerId]
        }

        var isComplete: Bool {
            hrRecords == Int(header.hrSampleCount) && gpsRecords == Int(header.gpsPointCount)
        }
    }

    init(writer: HealthKitWriter = HealthKitWriter(), ackedStore: AckedRecordsStore = AckedRecordsStore()) {
        self.writer = writer
        self.ackedStore = ackedStore
        writer.requestAuthorization { [weak self] _ in
            DispatchQueue.main.async {
                self?.refreshAuthorization()
            }
        }
    }

    func refreshAuthorization() {
        deniedMetrics = HealthMetric.allCases.filter { !writer.isAuthorized($0) }
        isHealthKitAuthorized = deniedMetrics.count < HealthMetric.allCases.count
    }

    // MARK: - Link lifecycle

    /// Called by PeripheralManager when the watch unsubscribes from B5. Drops
    /// the install nonce and all in-flight session state. Nothing is ACKed until
    /// the next HELLO. Outstanding watch records remain unacked.
    func resetLink() {
        activePeer = nil
        beginSession(nonce: nil)
    }

    /// Unlike a transient disconnect, an explicit switch must hide the previous
    /// installation's readings even while the new watch is offline.
    func clearWatchDisplay() {
        displayedInstall = nil
        lastBatteryPercent = nil
        lastBatteryDate = nil
        lastSync = nil
        recordsWritten = 0
        perTypeCounts = [:]
        pendingWorkout = false
        lastError = nil
        lastTriggerOutcome = nil
    }

    /// Invalidate queued notifications immediately on the BLE delegate queue.
    /// An in-flight save still owns the writer until its completion runs.
    /// Main queue only. Clears transient app-list assembly and its timeout.
    private func beginSession(nonce: UInt32?) {
        if let nonce, displayedInstall != nonce {
            clearWatchDisplay()
            displayedInstall = nonce
        }
        if liveNonce != nonce {
            lastTriggerOutcome = nil
        }
        liveSession += 1
        liveNonce = nonce
        appListTimeout?.cancel()
        appListTimeout = nil
        appListAssembler = AppListAssembler()
        isFetchingWatchApps = false
        let next = liveSession
        stateQueue.async {
            self.session = next
            self.installNonce = nonce
            self.negotiatedCaps = nil
            self.batchQueue.removeAll()
            self.abandonPendingWorkout(reason: "session change")
        }
    }

    /// Binds the session to a BLE peer. A different peer resets all session state
    /// so no batch, ACK or capability from the previous peer carries over.
    private func bindPeer(_ peer: UUID?) {
        guard let peer = peer, peer != activePeer else { return }
        if activePeer != nil {
            logger.info("Health peer changed; resetting session")
            beginSession(nonce: nil)
        }
        activePeer = peer
    }

    /// Runs `block` on main only if the session that scheduled it is still current.
    private func onMain(session: UInt64, _ block: @escaping () -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.liveSession == session else { return }
            block()
        }
    }

    // MARK: - Control characteristic (B5) writes from the watch

    /// `peer` is the BLE central that wrote B5. Pass nil only when no peer identity exists.
    func handleControlWrite(_ data: Data, from peer: UUID? = nil) {
        // Unknown command bytes are ignored for forward compatibility.
        guard let first = data.first, HealthControlCommand(rawValue: first) != nil else {
            logger.info("Ignoring unknown health control command")
            return
        }
        bindPeer(peer)
        do {
            switch try HealthControlCodec.decode(data) {
            case .hello(let nonce, _, _):
                logger.info("Health HELLO received")
                beginSession(nonce: nonce)
                installSelector?(nonce)
                sendControl(HealthControlCodec.encode(.timeSync(epochMs: currentEpochMs())))
                pushTriggerList()
            case .caps(let version, let recordCaps, _):
                handleCaps(version: version, recordCaps: recordCaps)
            case .capsReply:
                logger.warning("Unexpected control message from watch (iOS-only command)")
            case .ping:
                logger.debug("Health PING")
                sendControl(HealthControlCodec.encode(.pong))
            case .triggerResult(let index, let result):
                guard liveNonce != nil else { return }
                logger.info("Trigger result: index \(index) result \(result)")
                let session = liveSession
                onMain(session: session) {
                    self.lastTriggerOutcome = TriggerOutcome(index: index, result: result, at: Date())
                }
            case .ack, .timeSync, .pong:
                logger.warning("Unexpected control message from watch (iOS-only command)")
            case .triggerList, .triggerFire, .appListReq:
                logger.warning("Unexpected control message from watch (watch-only command)")
            case .appList(let chunkIndex, let isFinal, let entries):
                handleAppListChunk(chunkIndex: chunkIndex, isFinal: isFinal, entries: entries)
            }
        } catch {
            reportError("Bad control message: \(error)")
        }
    }


    /// CAPS is answered only after a HELLO in the current session, and only for
    /// protocol version 2. The negotiated mask is bound to this session.
    private func handleCaps(version: UInt16, recordCaps: UInt32) {
        guard liveNonce != nil else {
            logger.warning("CAPS before HELLO ignored")
            return
        }
        guard version == HealthCapabilities.protocolVersion else {
            logger.info("CAPS version \(version) not negotiated; legacy import rules apply")
            return
        }
        let mask = HealthCapabilities.negotiate(recordCaps: recordCaps)
        let reply = HealthControlCodec.encode(.capsReply(
            version: HealthCapabilities.protocolVersion,
            recordCaps: mask,
            featureCaps: 0
        ))
        let session = liveSession
        stateQueue.async {
            guard self.session == session else { return }
            self.negotiatedCaps = mask
        }
        sendControl(reply)
    }

    // MARK: - Remote triggers

    /// Sends the trigger list stored for the bound install (full replacement).
    /// An empty list is sent too, so the watch clears its stored triggers.
    /// Nothing is sent without a bound HELLO, so no other install's list can leak.
    func pushTriggerList() {
        guard let nonce = liveNonce else { return }
        let triggers = triggersProvider?(nonce) ?? []
        let encoded = HealthControlCodec.encode(.triggerList(triggers: triggers))
        guard encoded.count <= 500 else {
            reportError("Trigger list too large (\(encoded.count) B > 500) — remove some triggers")
            return
        }
        sendControl(encoded)
    }

    /// Fires a stored trigger on the watch; feedback arrives via lastTriggerOutcome.
    func fireTrigger(_ index: UInt8) {
        guard let nonce = liveNonce, triggersProvider?(nonce).contains(where: { $0.index == index }) == true else { return }
        sendControl(HealthControlCodec.encode(.triggerFire(index: index)))
    }

    // MARK: - Watch app list (picker source)

    /// Asks the bound watch for its launchable apps; the answer streams back as
    /// APP_LIST chunks and is persisted under that install's nonce. Aborts after ~5 s.
    func requestAppList() {
        guard channel != nil, liveNonce != nil else {
            reportError("Cannot request the app list — not connected")
            return
        }
        appListTimeout?.cancel()
        appListAssembler = AppListAssembler()
        isFetchingWatchApps = true
        sendControl(HealthControlCodec.encode(.appListReq))
        let session = liveSession
        let timeout = DispatchWorkItem { [weak self] in
            guard let self = self, self.liveSession == session, self.isFetchingWatchApps else { return }
            self.isFetchingWatchApps = false
            self.appListAssembler = AppListAssembler()
            self.reportError("App list timed out — is the watch connected and the app open?")
        }
        appListTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.appListTimeoutSeconds, execute: timeout)
    }

    private func handleAppListChunk(chunkIndex: UInt8, isFinal: Bool, entries: [RemoteAppInfo]) {
        switch appListAssembler.feed(chunkIndex: chunkIndex, isFinal: isFinal, entries: entries) {
        case .accumulated:
            logger.debug("App list chunk \(chunkIndex): \(entries.count) entries, more to come")
        case .reset:
            appListTimeout?.cancel()
            appListTimeout = nil
            isFetchingWatchApps = false
            reportError("App list chunks arrived out of order — tap refresh to retry")
        case .complete(let apps):
            appListTimeout?.cancel()
            appListTimeout = nil
            logger.info("App list complete: \(apps.count) apps")
            // Assembly began under this session; the nonce is the one bound now.
            guard let nonce = liveNonce else { return }
            let session = liveSession
            onMain(session: session) {
                self.appListPersister?(nonce, Date(), apps)
                self.isFetchingWatchApps = false
            }
        }
    }


    // MARK: - Data characteristic (B6) writes from the watch

    func handleDataWrite(_ data: Data) {
        let records: [HealthRecord]
        do {
            records = try HealthTLVDecoder.decodeBatch(data)
        } catch {
            reportError("Bad health batch: \(error)")
            return
        }
        stateQueue.async { [weak self] in
            guard let self = self else { return }
            guard let nonce = self.installNonce else {
                self.reportError("Health batch before HELLO — not acked; watch will resend")
                return
            }
            self.batchQueue.append(QueuedBatch(session: self.session, nonce: nonce, caps: self.negotiatedCaps, records: records))
            self.startNextBatchIfIdle()
        }
    }

    // MARK: - Record pipeline (stateQueue, serial, completion-driven)

    private func startNextBatchIfIdle() {
        guard !isProcessing, !batchQueue.isEmpty else { return }
        let next = batchQueue.removeFirst()
        guard next.session == session else {
            startNextBatchIfIdle()
            return
        }
        isProcessing = true
        step(BatchRun(session: next.session, nonce: next.nonce, caps: next.caps, records: next.records, index: 0, saved: []))
    }

    /// Processes the record at `run.index`. Caller is on stateQueue.
    private func step(_ run: BatchRun) {
        guard run.session == session else {
            finish(run, ackable: false)
            return
        }
        guard run.index < run.records.count else {
            finish(run, ackable: true)
            return
        }
        let record = run.records[run.index]
        let id = record.recordId
        guard id > 0, id < Int64.max else {
            reportError("Invalid watch record ID")
            advance(run)
            return
        }
        // Negotiated import mask is enforced before dedupe: records outside it are
        // neither saved, ACKed, nor counted, including battery when not negotiated.
        // Without a CAPS agreement the legacy HELLO mask applies (tag 11 excluded).
        let mask = run.caps ?? HealthCapabilities.helloOnlyRecordCaps
        if !HealthCapabilities.allowsImport(record.type, mask: mask) {
            if pending != nil { abandonPendingWorkout(reason: "tag \(record.type) not negotiated") }
            logger.info("Record type \(record.type.rawValue) not negotiated; left queued")
            advance(run)
            return
        }
        if run.saved.contains(id) {
            advance(run)
            return
        }
        if pending != nil {
            switch record.payload {
            case .workoutHeader, .workoutHrStream, .workoutGps, .battery:
                break
            default:
                abandonPendingWorkout(reason: "interrupted by \(record.type)")
            }
        }

        switch record.payload {
        case .battery(let percent, let timestampMs):
            // Display state only: the ACK below is unchanged by the display filter.
            onMain(session: run.session) { self.acceptBatteryForDisplay(percent: percent, timestampMs: timestampMs) }
            advance(run, saving: [id])

        case .workoutHeader(let header):
            // A new header restarts assembly; the watch resends the whole stream.
            abandonPendingWorkout(reason: "new workout header")
            if ackedStore.contains(id, for: run.nonce) {
                advance(run, saving: [id])
                return
            }
            let open = PendingWorkout(header: header, headerId: id)
            if header.hrSampleCount == 0 && header.gpsPointCount == 0 {
                flushWorkout(open, run: run)
            } else {
                setPending(open)
                advance(run)
            }

        case .workoutHrStream(let samples):
            acceptWorkoutChunk(run, recordId: id, hr: samples, gps: nil)

        case .workoutGps(let points):
            acceptWorkoutChunk(run, recordId: id, hr: nil, gps: points)

        case .sleepSummary:
            // No synthesized sleep timeline. Not saved, so not acked.
            reportError("Sleep summary not written (no fabricated timeline); record \(id) retained")
            advance(run)

        default:
            writeSimple(run, record)
        }
    }

    private func acceptWorkoutChunk(_ run: BatchRun, recordId id: Int64,
                                    hr: [(timestampMs: Int64, bpm: UInt16)]?, gps: [GpsPoint]?) {
        if ackedStore.contains(id, for: run.nonce) {
            advance(run, saving: [id])
            return
        }
        guard let open = pending else {
            reportError("Workout chunk \(id) has no open header — not acked")
            advance(run)
            return
        }
        // Resent chunk already counted: ignore, it is acked with the workout.
        if open.seen.contains(id) {
            advance(run)
            return
        }
        if let hr = hr {
            guard open.hrRecords < Int(open.header.hrSampleCount) else {
                abandonPendingWorkout(reason: "unexpected HR chunk")
                advance(run)
                return
            }
            open.hrSamples.append(contentsOf: hr)
            open.hrRecords += 1
        }
        if let gps = gps {
            guard open.gpsRecords < Int(open.header.gpsPointCount) else {
                abandonPendingWorkout(reason: "unexpected GPS chunk")
                advance(run)
                return
            }
            open.gpsPoints.append(contentsOf: gps)
            open.gpsRecords += 1
        }
        open.ids.append(id)
        open.seen.insert(id)
        if open.isComplete {
            flushWorkout(open, run: run)
        } else {
            advance(run)
        }
    }

    private func writeSimple(_ run: BatchRun, _ record: HealthRecord) {
        let id = record.recordId
        if ackedStore.contains(id, for: run.nonce) {
            advance(run, saving: [id])
            return
        }
        guard let metric = HealthSyncManager.metric(for: record.payload) else {
            advance(run)
            return
        }
        guard writer.isAuthorized(metric) else {
            reportError("\(metric.label) not allowed — record \(id) retained, continuing")
            advance(run)
            return
        }

        let done: (Bool) -> Void = { [weak self] ok in
            self?.stateQueue.async {
                guard let self = self else { return }
                if ok {
                    self.countWritten(key: "\(record.type)", nonce: run.nonce)
                    self.advance(run, saving: [id])
                } else {
                    if self.session == run.session { self.reportError("HealthKit write failed for record \(id) — retained, continuing") }
                    self.advance(run)
                }
            }
        }

        switch record.payload {
        case .heartRate(let bpm, let startMs):
            writer.writeHeartRate(bpm: bpm, startMs: startMs, recordId: id, nonce: run.nonce, completion: done)
        case .steps(let count, let startMs, let endMs):
            writer.writeSteps(count: count, startMs: startMs, endMs: endMs, recordId: id, nonce: run.nonce, completion: done)
        case .floors(let count, let startMs, let endMs):
            writer.writeFloors(count: count, startMs: startMs, endMs: endMs, recordId: id, nonce: run.nonce, completion: done)
        case .distanceCm(let count, let startMs, let endMs):
            writer.writeDistanceCm(count: count, startMs: startMs, endMs: endMs, recordId: id, nonce: run.nonce, completion: done)
        case .sleep(let stage, let startMs, let endMs):
            writer.writeSleep(stage: stage, startMs: startMs, endMs: endMs, recordId: id, nonce: run.nonce, completion: done)
        case .detectedSleep(let startMs, let endMs, _):
            writer.writeDetectedSleep(startMs: startMs, endMs: endMs, recordId: id, nonce: run.nonce, completion: done)
        default:
            advance(run)
        }
    }

    /// Writes one complete workout. The open workout is cleared before the write,
    /// so a failure leaves nothing pending; the watch resends the stream.
    private func flushWorkout(_ open: PendingWorkout, run: BatchRun) {
        setPending(nil)
        // The writer checks permissions after determining which parts still need saving.
        writer.writeWorkout(
            header: open.header,
            hrSamples: open.hrSamples,
            gpsPoints: open.gpsPoints,
            recordId: open.headerId,
            nonce: run.nonce
        ) { [weak self] ok in
            self?.stateQueue.async {
                guard let self = self else { return }
                if ok {
                    self.countWritten(key: "workout", nonce: run.nonce)
                    self.advance(run, saving: open.ids)
                } else {
                    if self.session == run.session { self.reportError("Workout write failed — watch will resend the whole workout") }
                    self.advance(run)
                }
            }
        }
    }

    private func advance(_ run: BatchRun, saving ids: [Int64] = []) {
        var next = run
        next.saved.append(contentsOf: ids)
        next.index += 1
        step(next)
    }

    /// Ends a batch. Persists saved IDs first, then ACKs them on main if the
    /// session is still current. Caller is on stateQueue.
    private func finish(_ run: BatchRun, ackable: Bool) {
        if !run.saved.isEmpty {
            if ackedStore.record(run.saved, for: run.nonce) {
                if ackable {
                    sendAcks(run.saved, nonce: run.nonce, session: run.session)
                }
            } else if run.session == session {
                reportError("Could not persist saved IDs — not acked; watch will resend")
            }
        }
        isProcessing = false
        if !batchQueue.isEmpty { stateQueue.async { self.startNextBatchIfIdle() } }
    }

    private func abandonPendingWorkout(reason: String) {
        guard pending != nil else { return }
        logger.warning("Workout abandoned (\(reason, privacy: .public)); watch will resend")
        setPending(nil)
    }

    private func setPending(_ open: PendingWorkout?) {
        pending = open
        let isOpen = open != nil
        onMain(session: session) { self.pendingWorkout = isOpen }
    }

    /// Main queue only. Shows a battery reading only if it is valid, not in the
    /// future and strictly newer than the one already shown (out-of-order or
    /// replayed records are still ACKed by the caller but never displayed).
    private func acceptBatteryForDisplay(percent: UInt8, timestampMs: Int64) {
        guard percent <= 100, timestampMs > 0 else { return }
        let date = Date(timeIntervalSince1970: TimeInterval(timestampMs) / 1000)
        guard date <= Date() else { return }
        if let current = lastBatteryDate, date <= current { return }
        // Percent first, then date: subscribers reading percent on the date emission see the matching pair.
        lastBatteryPercent = percent
        lastBatteryDate = date
    }

    /// Only a successful writer completion advances the Health save time.
    private func countWritten(key: String, nonce: UInt32) {
        DispatchQueue.main.async {
            guard self.displayedInstall == nonce else { return }
            self.lastSync = Date()
            self.recordsWritten += 1
            self.perTypeCounts[key, default: 0] += 1
        }
    }

    private static func metric(for payload: HealthRecordPayload) -> HealthMetric? {
        switch payload {
        case .heartRate: return .heartRate
        case .steps: return .steps
        case .floors: return .floors
        case .distanceCm: return .distanceWalkingRunning
        case .sleep, .detectedSleep: return .sleep
        default: return nil
        }
    }

    // MARK: - Control sends (always main queue)

    /// Sends a control notification on the main queue.
    private func sendControl(_ data: Data) {
        // Called by the BLE delegate and SwiftUI on the main queue.
        _ = channel?.sendHealthControl(data)
    }

    /// Sends ACKs (≤ 20 IDs per message) on the main queue, only if the session
    /// and nonce still match. A stale ACK is dropped; the IDs remain persisted,
    /// so the next session re-ACKs them as duplicates.
    private func sendAcks(_ ids: [Int64], nonce: UInt32, session: UInt64) {
        let messages = HealthControlCodec.encodeAcks(ids)
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            guard self.liveSession == session, self.liveNonce == nonce else {
                self.logger.info("Dropped stale ACK (session changed)")
                return
            }
            for message in messages {
                self.channel?.sendHealthControl(message)
            }
        }
    }

    // MARK: - Helpers

    private func currentEpochMs() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }

    private func reportError(_ message: String) {
        logger.error("\(message, privacy: .private)")
        if Thread.isMainThread { lastError = message }
        else { onMain(session: session) { self.lastError = message } }
    }
}
