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
            if (retryDue || handshake) {
                retryDue = false
                deferred = false
                reset()
            }
            if (handshake) {
                val cursor = oldest(1).firstOrNull()?.recordId ?: 0L
                handshake = !write(AncsConstants.HEALTH_CONTROL_CHARACTERISTIC_UUID, HealthTlv.hello(nonce, cursor))
            }
            while (!handshake) {
                val rows = oldest(HealthTlv.MAX_RECORDS_PER_BATCH)
                if (rows.isEmpty()) break
                val group = mutableListOf<HealthTlv.WireRecord>()
                var bytes = 1
                for (row in rows) {
                    val record = try { HealthRecordMapper.toWire(row) }
                    catch (_: IllegalArgumentException) { null }
                    catch (_: org.json.JSONException) { null }
                    if (record == null || HealthTlv.encodedSize(record) + 1 > batchBytes) {
                        if (record != null) onOversize()
                        // Skip only for this pass. Never send a truncated record or discard the row.
                        Log.w("HealthTransfer", "Deferring malformed or oversized record")
                        mark(listOf(row.recordId))
                        deferred = true
                        continue
                    }
                    bytes += HealthTlv.encodedSize(record)
                    if (bytes > batchBytes) break
                    group += record
                }
                if (group.isEmpty()) continue
                val ids = group.map { it.recordId }
                mark(ids)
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
