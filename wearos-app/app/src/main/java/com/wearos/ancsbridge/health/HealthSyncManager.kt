package com.wearos.ancsbridge.health

import android.content.Context
import android.os.SystemClock
import android.util.Log
import com.wearos.ancsbridge.ble.AncsConstants
import com.wearos.ancsbridge.ble.BleConnectionManager
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import java.security.SecureRandom
import java.util.UUID

/** Main-confined. Each B5 subscription owns one cancellable sender and ACK collector. */
class HealthSyncManager(
    private val context: Context,
    private val dao: HealthDao,
    private val ble: BleConnectionManager,
    private val scope: CoroutineScope,
    private val onMtuBlocked: (Boolean) -> Unit
) {
    private val installNonce by lazy {
        val prefs = context.getSharedPreferences("health_bridge", Context.MODE_PRIVATE)
        prefs.getLong("install_nonce", -1L).takeUnless { it == -1L } ?: run {
            val nonce = SecureRandom().nextInt().toLong() and 0xFFFFFFFFL
            prefs.edit().putLong("install_nonce", nonce).apply()
            nonce
        }
    }

    private var active: HealthTransfer? = null

    fun start() {
        scope.launch {
            ble.healthControlReady.collectLatest { ready ->
                if (!ready) return@collectLatest
                coroutineScope {
                    val transfer = HealthTransfer(
                        scope = this, nonce = installNonce,
                        batchBytes = (ble.negotiatedMtu - 3).coerceIn(20, HealthTlv.DEFAULT_MAX_BATCH_BYTES),
                        reset = dao::clearAllSent, oldest = dao::oldestUnsent,
                        onOversize = { onMtuBlocked(true) },
                        mark = { dao.markSent(it, System.currentTimeMillis()) }, delete = dao::deleteByIds,
                        write = { uuid, bytes ->
                            val result = CompletableDeferred<Boolean>()
                            ble.enqueueWrite(uuid, bytes) { result.complete(it) }
                            result.await()
                        }
                    )
                    active = transfer
                    try {
                        launch {
                            ble.healthControlEvents.collect { data ->
                                val message = try { HealthTlv.decodeControl(data) }
                                catch (_: HealthTlv.CodecException) { return@collect }
                                if (message is HealthTlv.ControlMessage.Ack) transfer.ack(message.recordIds)
                                if (message is HealthTlv.ControlMessage.CapsReply) transfer.capsReply(message)
                            }
                        }
                        transfer.run()
                    } finally {
                        active = null
                        onMtuBlocked(false)
                    }
                }
            }
        }
    }

    fun onRecordsAvailable() {
        scope.launch { active?.signal() }
    }

    /**
     * Manual Sync Now. Only a live, negotiated B5 session can accept it; returns false
     * when no transfer is active so the UI can report offline honestly.
     */
    fun requestSync(): Boolean {
        val transfer = active ?: return false
        transfer.requestSync()
        return true
    }
}

/**
 * One ATT write at a time. A completed write frees the transport, never the Room row.
 * The receiver can defer ACKs for a whole workout, or permanently deny one metric.
 * Sweep new rows once in ID order before retrying remaining rows with bounded backoff.
 */
internal class HealthTransfer(
    private val scope: CoroutineScope,
    private val nonce: Long,
    private val batchBytes: Int,
    private val reset: suspend () -> Unit,
    private val oldest: suspend (Int) -> List<HealthRecordEntity>,
    private val mark: suspend (List<Long>) -> Unit,
    private val delete: suspend (List<Long>) -> Unit,
    private val write: suspend (UUID, ByteArray) -> Boolean,
    private val onOversize: () -> Unit = {}
) {
    private val offered = mutableSetOf<Long>()
    private val wake = Channel<Unit>(Channel.CONFLATED)
    private var retry: Job? = null
    private var flush: Job? = null
    private var signals = 0
    private var firstSignal = 0L
    private var retryDue = false
    private var syncRequested = false
    private var recordCaps = HealthTlv.LEGACY_RECORD_CAPS
    private var legacyUntilReconnect = false
    private var pendingCaps: CompletableDeferred<HealthTlv.ControlMessage.CapsReply>? = null

    /** Main-confined. Completes the pending CAPS wait; late, unsupported-version or unsolicited replies are ignored. */
    fun capsReply(reply: HealthTlv.ControlMessage.CapsReply) {
        if (reply.version != HealthTlv.CAPS_VERSION) return
        pendingCaps?.complete(reply)
    }

    /** HELLO, then CAPS. Returns false only when HELLO itself fails; a CAPS failure falls back to legacy caps. */
    private suspend fun hello(cursor: Long): Boolean {
        if (!write(AncsConstants.HEALTH_CONTROL_CHARACTERISTIC_UUID, HealthTlv.hello(nonce, cursor))) return false
        // CAPS_REPLY has no attempt ID. After a missed reply, opening another
        // wait on this subscription could accept a late reply from the first one.
        if (legacyUntilReconnect) return true
        val reply = CompletableDeferred<HealthTlv.ControlMessage.CapsReply>()
        pendingCaps = reply
        try {
            val sent = write(AncsConstants.HEALTH_CONTROL_CHARACTERISTIC_UUID, HealthTlv.caps())
            val got = if (sent) withTimeoutOrNull(CAPS_TIMEOUT_MS) { reply.await() } else null
            legacyUntilReconnect = got == null
            recordCaps = if (got != null) got.recordCaps and HealthTlv.CAPS_RECORD_CAPS else HealthTlv.LEGACY_RECORD_CAPS
            return true
        } finally {
            pendingCaps = null
        }
    }

    /** Intersection with the peer's record caps. Workout tags 5..7 are all-or-none. */
    private fun supports(type: Int): Boolean {
        if (type in 5..7) return (recordCaps and WORKOUT_MASK) == WORKOUT_MASK
        val bit = type - 1
        return bit in 0..31 && ((recordCaps ushr bit) and 1L) == 1L
    }

    companion object {
        private const val CAPS_TIMEOUT_MS = 5_000L
        private const val WORKOUT_MASK = 0x70L // tags 5..7 → bits 4..6
    }

    /**
     * Main-confined. Manual sweep request: the next sweep resets sent marks, so rows
     * already written but not ACKed are retried. Requests made during a running sweep
     * coalesce into one follow-up sweep; the reset never interrupts the current one.
     * Negotiation is untouched: HELLO/CAPS still run only when a handshake is due.
     */
    fun requestSync() {
        syncRequested = true
        wake.trySend(Unit)
    }

    fun signal() {
        val now = SystemClock.elapsedRealtime()
        if (signals++ == 0) {
            firstSignal = now
            flush = scope.launch {
                delay(120_000)
                wake.trySend(Unit)
            }
        }
        if (PumpPolicy.shouldPump(signals, firstSignal, now, 20, 120_000)) wake.trySend(Unit)
    }

    suspend fun ack(ids: List<Long>) {
        val saved = ids.filter { it in offered }
        if (saved.isEmpty()) return
        delete(saved)
        offered.removeAll(saved.toSet())
    }

    suspend fun run() {
        var handshake = true
        var backoff = 30_000L
        var deferred = false
        while (true) {
            flush?.cancel()
            signals = 0
            if (retryDue || handshake || syncRequested) {
                retryDue = false
                syncRequested = false
                deferred = false
                reset()
            }
            if (handshake) {
                val cursor = oldest(1).firstOrNull()?.recordId ?: 0L
                handshake = !hello(cursor)
            }
            while (!handshake) {
                val rows = oldest(HealthTlv.MAX_RECORDS_PER_BATCH)
                if (rows.isEmpty()) break
                // Skip held rows for this sweep in one Room update. Only a new handshake
                // can enable them, so they must not start a retry timer on their own.
                val (eligible, held) = rows.partition { supports(it.type) }
                val skipped = held.mapTo(mutableListOf()) { it.recordId }
                val group = mutableListOf<HealthTlv.WireRecord>()
                var bytes = 1
                for (row in eligible) {
                    val record = try { HealthRecordMapper.toWire(row) }
                    catch (_: IllegalArgumentException) { null }
                    catch (_: org.json.JSONException) { null }
                    if (record == null || HealthTlv.encodedSize(record) + 1 > batchBytes) {
                        if (record != null) onOversize()
                        // Skip only for this pass. Never send a truncated record or discard the row.
                        Log.w("HealthTransfer", "Deferring malformed or oversized record")
                        skipped += row.recordId
                        deferred = true
                        continue
                    }
                    bytes += HealthTlv.encodedSize(record)
                    if (bytes > batchBytes) break
                    group += record
                }
                // One Room update per selected batch: held, deferred and offered rows leave the unsent set together.
                val ids = group.map { it.recordId }
                val marks = skipped + ids
                if (marks.isEmpty()) continue
                mark(marks)
                if (group.isEmpty()) continue
                offered.addAll(ids) // an ACK may arrive before the write callback
                if (!write(AncsConstants.HEALTH_DATA_CHARACTERISTIC_UUID, HealthTlv.encodeBatch(group))) {
                    handshake = true // restart with HELLO and the full outstanding stream
                    break
                }
                // Give ANCS, calls and media controls an opportunity between queued writes.
                delay(30)
            }
            if (handshake || deferred || offered.isNotEmpty()) {
                if (retry?.isActive != true) {
                    val wait = backoff
                    retry = scope.launch {
                        delay(wait)
                        if (handshake || deferred || offered.isNotEmpty()) {
                            retryDue = true
                            backoff = (wait * 2).coerceAtMost(900_000L)
                            wake.trySend(Unit)
                        } else backoff = 30_000L
                    }
                }
            } else {
                retry?.cancel()
                backoff = 30_000L
            }
            wake.receive()
        }
    }
}
