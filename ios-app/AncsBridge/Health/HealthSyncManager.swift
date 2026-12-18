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

    /// Supplies the current remote-trigger list (owned by SettingsStore);
    /// pushed to the watch after every HELLO and on edits.
    var triggersProvider: (() -> [RemoteTrigger])?

    /// Persists fetched watch-app lists (owned by SettingsStore) so the
    /// trigger picker works offline with the last-known list.
    var appListPersister: (([RemoteAppInfo]) -> Void)?

    @Published private(set) var isHealthKitAuthorized = false
    @Published private(set) var deniedMetrics: [HealthMetric] = []
    @Published private(set) var lastSync: Date?
    @Published private(set) var recordsWritten = 0
    @Published private(set) var perTypeCounts: [String: Int] = [:]
    @Published private(set) var pendingWorkout = false
    @Published private(set) var lastBatteryPercent: UInt8?
    @Published private(set) var lastError: String?
    @Published private(set) var lastTriggerOutcome: TriggerOutcome?
    @Published private(set) var watchApps: [RemoteAppInfo] = []
    @Published private(set) var isFetchingWatchApps = false
    @Published private(set) var watchAppsFetchedAt: Date?

    struct TriggerOutcome: Equatable {
        let index: UInt8
        let result: UInt8
        let at: Date
    }

    /// Main-queue mirror of the current session identity, used to gate ACK sends.
    private var liveSession: UInt64 = 0
    private var liveNonce: UInt32?

    /// APP_LIST chunk reassembly (protocol §Watch app list).
    private var appListAssembler = AppListAssembler()
    private var appListTimeout: DispatchWorkItem?

    private static let appListTimeoutSeconds: TimeInterval = 5

    // MARK: stateQueue-owned state

    private var installNonce: UInt32?
    /// Bumped on every HELLO and resetLink(). Work from an older session is dropped.
    private var session: UInt64 = 0
    private var batchQueue: [QueuedBatch] = []
    private var isProcessing = false
    private var pending: PendingWorkout?

    private struct QueuedBatch {
        let session: UInt64
        let nonce: UInt32
        let records: [HealthRecord]
    }

    /// Progress through one batch. `saved` collects IDs to persist and ACK.
    private struct BatchRun {
        let session: UInt64
        let nonce: UInt32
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
        beginSession(nonce: nil)
        appListTimeout?.cancel()
        appListAssembler = AppListAssembler()
        isFetchingWatchApps = false
    }

    /// Invalidate queued notifications immediately on the BLE delegate queue.
    /// An in-flight save still owns the writer until its completion runs.
    private func beginSession(nonce: UInt32?) {
        liveSession += 1
        liveNonce = nonce
        let next = liveSession
        stateQueue.async {
            self.session = next
            self.installNonce = nonce
            self.batchQueue.removeAll()
            self.abandonPendingWorkout(reason: "session change")
        }
    }

    // MARK: - Control characteristic (B5) writes from the watch

    func handleControlWrite(_ data: Data) {
        do {
            switch try HealthControlCodec.decode(data) {
            case .hello(let nonce, _, _):
                logger.info("Health HELLO received")
                beginSession(nonce: nonce)
                sendControl(HealthControlCodec.encode(.timeSync(epochMs: currentEpochMs())))
                pushTriggerList()
            case .ping:
                logger.debug("Health PING")
                sendControl(HealthControlCodec.encode(.pong))
            case .triggerResult(let index, let result):
                logger.info("Trigger result: index \(index) result \(result)")
                DispatchQueue.main.async {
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

    // MARK: - Remote triggers

    /// Sends the current trigger list to the watch (full replacement). An empty
    /// list is sent too, so the watch clears its stored triggers.
    func pushTriggerList() {
        let triggers = triggersProvider?() ?? []
        let encoded = HealthControlCodec.encode(.triggerList(triggers: triggers))
        guard encoded.count <= 500 else {
            reportError("Trigger list too large (\(encoded.count) B > 500) — remove some triggers")
            return
        }
        sendControl(encoded)
    }

    /// Fires a stored trigger on the watch; feedback arrives via lastTriggerOutcome.
    func fireTrigger(_ index: UInt8) {
        sendControl(HealthControlCodec.encode(.triggerFire(index: index)))
    }

    // MARK: - Watch app list (picker source)

    /// Asks the watch for its launchable apps; the answer streams back as
    /// APP_LIST chunks and lands in `watchApps`. Aborts after ~5 s.
    func requestAppList() {
        guard channel != nil else {
            reportError("Cannot request the app list — not connected")
            return
        }
        isFetchingWatchApps = true
        appListAssembler = AppListAssembler()
        sendControl(HealthControlCodec.encode(.appListReq))
        let timeout = DispatchWorkItem { [weak self] in
            guard let self = self, self.isFetchingWatchApps else { return }
            self.isFetchingWatchApps = false
            self.appListAssembler = AppListAssembler()
            self.reportError("App list timed out — is the watch connected and the app open?")
        }
        appListTimeout?.cancel()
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
            DispatchQueue.main.async { self.isFetchingWatchApps = false }
            reportError("App list chunks arrived out of order — tap refresh to retry")
        case .complete(let apps):
            appListTimeout?.cancel()
            appListTimeout = nil
            logger.info("App list complete: \(apps.count) apps")
            DispatchQueue.main.async {
                self.appListPersister?(apps)
                self.watchApps = apps
                self.watchAppsFetchedAt = Date()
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
            self.batchQueue.append(QueuedBatch(session: self.session, nonce: nonce, records: records))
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
        step(BatchRun(session: next.session, nonce: next.nonce, records: next.records, index: 0, saved: []))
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
        if run.saved.contains(id) {
            advance(run)
            return
        }

        // Contiguity: anything other than workout parts or battery breaks an open workout.
        if pending != nil {
            switch record.payload {
            case .workoutHeader, .workoutHrStream, .workoutGps, .battery:
                break
            default:
                abandonPendingWorkout(reason: "interrupted by \(record.type)")
            }
        }

        switch record.payload {
        case .battery(let percent, _):
            DispatchQueue.main.async { self.lastBatteryPercent = percent }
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
                    self.countWritten(key: "\(record.type)")
                    self.advance(run, saving: [id])
                } else {
                    self.reportError("HealthKit write failed for record \(id) — retained, continuing")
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
                    self.countWritten(key: "workout")
                    self.advance(run, saving: open.ids)
                } else {
                    self.reportError("Workout write failed — watch will resend the whole workout")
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
            } else {
                reportError("Could not persist saved IDs — not acked; watch will resend")
            }
        }
        if ackable && !run.saved.isEmpty {
            DispatchQueue.main.async { self.lastSync = Date() }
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
        DispatchQueue.main.async { self.pendingWorkout = isOpen }
    }

    private func countWritten(key: String) {
        DispatchQueue.main.async {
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
        case .sleep: return .sleep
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
        DispatchQueue.main.async { self.lastError = message }
    }
}
