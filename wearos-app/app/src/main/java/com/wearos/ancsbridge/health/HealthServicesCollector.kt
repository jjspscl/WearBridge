package com.wearos.ancsbridge.health

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.BatteryManager
import android.os.SystemClock
import android.util.Log
import androidx.core.content.ContextCompat
import androidx.health.services.client.HealthServices
import androidx.health.services.client.PassiveListenerCallback
import androidx.health.services.client.data.DataPointContainer
import androidx.health.services.client.data.DataType
import androidx.health.services.client.data.PassiveListenerConfig
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.time.Instant
import java.util.concurrent.Executor
import java.util.concurrent.TimeUnit

/**
 * Battery-conscious collection via Wear OS Health Services passive monitoring,
 * plus battery level changes. Everything lands in Room; HealthSyncManager
 * delivers it to the iPhone.
 *
 * Concurrency: every state change (passive callbacks, minute tick, battery,
 * registration) runs as a task on one serial consumer coroutine. Callbacks
 * only enqueue. No task interleaves with another.
 *
 * Grants, re-evaluated every minute and on registration failure:
 *  - motion (STEPS / FLOORS / DISTANCE): ACTIVITY_RECOGNITION.
 *  - passive HEART_RATE_BPM: BODY_SENSORS AND BODY_SENSORS_BACKGROUND, and the
 *    device must advertise HEART_RATE_BPM. No MeasureClient fallback.
 *  If HR registration fails, the collector re-registers motion-only and blocks
 *  HR until the grants change. Other failures retry on the next tick.
 *
 * Heart rate is gated on sample timestamps (≥ HR_MIN_INTERVAL_MS between
 * accepted samples), so batched and out-of-order samples behave the same as
 * live ones.
 *
 * Steps: interval STEPS is preferred. STEPS_DAILY is used only when interval
 * steps are unsupported. Pending buckets and counter high-water marks are
 * checkpointed in Room and committed atomically with emitted records.
 */
class HealthServicesCollector(
    private val context: Context,
    private val dao: HealthDao,
    private val scope: CoroutineScope,
    private val onRecordsAvailable: () -> Unit
) {

    companion object {
        private const val TAG = "HealthCollector"

        /** Accepted HR samples are at least this far apart, measured on sample timestamps. */
        private const val HR_MIN_INTERVAL_MS = 300_000L

        private const val STEPS_BUCKET_SPAN_MS = 300_000L
        private const val TICK_MS = 60_000L
        private const val CAPABILITY_TIMEOUT_S = 10L
        private const val CLEAR_TIMEOUT_S = 5L

        // Unsent records older than this are dropped so a dead link can't grow the DB forever.
        private const val RECORD_RETENTION_MS = 14L * 24 * 60 * 60 * 1000

        private const val PERM_BODY_SENSORS = "android.permission.BODY_SENSORS"
        private const val PERM_BODY_SENSORS_BACKGROUND = "android.permission.BODY_SENSORS_BACKGROUND"
        private const val PERM_ACTIVITY_RECOGNITION = "android.permission.ACTIVITY_RECOGNITION"

        private const val CP_STEPS_BUCKET = "steps_bucket"
        private const val CP_FLOORS = "floors"
        private const val CP_DISTANCE = "distance"
        private const val CP_STEPS_DAILY = "steps_daily"
    }

    private data class Grants(val motion: Boolean, val hr: Boolean)

    private val healthClient = HealthServices.getClient(context)
    private val passiveClient = healthClient.passiveMonitoringClient
    private val directExecutor = Executor { it.run() }

    private var lastBatteryPercent = -1
    private var lastBatteryRecordMs = 0L

    private val work = Channel<suspend () -> Unit>(Channel.UNLIMITED)
    private var tickJob: Job? = null

    // ---- Confined to the consumer coroutine ----------------------------------
    private val floors = DailyCounter()
    private val distance = DailyCounter()
    private val dailySteps = DailyCounter()
    private val stepsBucket = StepsBucket(STEPS_BUCKET_SPAN_MS)
    private var capabilities: Set<DataType<*, *>>? = null
    private var useDailySteps = false
    private var registeredTypes: Set<DataType<*, *>> = emptySet()
    private var lastGrants: Grants? = null
    private var hrBlocked = false
    private var lastHrTs: Long? = null
    private val pendingRecords = mutableListOf<HealthRecordEntity>()
    private var checkpoints = CheckpointDelta(emptyList())

    private val batteryReceiver = object : BroadcastReceiver() {
        override fun onReceive(ctx: Context, intent: Intent) {
            val percent = intent.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
            val scale = intent.getIntExtra(BatteryManager.EXTRA_SCALE, -1)
            if (percent < 0 || scale <= 0) return
            val pct = percent * 100 / scale
            val now = System.currentTimeMillis()
            if (pct != lastBatteryPercent || now - lastBatteryRecordMs > 3_600_000L) {
                if (pct != lastBatteryPercent) com.wearos.ancsbridge.tools.ToolsPages.refreshStatus(ctx, battery = true)
                lastBatteryPercent = pct
                lastBatteryRecordMs = now
                post {
                    dao.insert(HealthRecordMapper.battery(pct, now))
                    onRecordsAvailable()
                }
            }
        }
    }

    fun start() {
        scope.launch(Dispatchers.Default) {
            for (task in work) {
                try {
                    task()
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    Log.w(TAG, "collector task failed: ${e.javaClass.simpleName}")
                }
            }
        }
        context.registerReceiver(batteryReceiver, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        post {
            restoreCheckpoints()
            val cutoff = System.currentTimeMillis() - RECORD_RETENTION_MS
            val pruned = dao.deleteOlderThan(cutoff)
            if (pruned > 0) Log.i(TAG, "Pruned $pruned health records older than 14 days")
            reconcile()
        }
        tickJob = scope.launch {
            while (true) {
                delay(TICK_MS)
                post { tick() }
            }
        }
    }

    fun stop() {
        tickJob?.cancel()
        tickJob = null
        // The service cancels its scope immediately after stop. Each accepted
        // update checkpoints itself; never enqueue a final write that cannot run.
        runCatching { passiveClient.clearPassiveListenerCallbackAsync() }
            .onFailure { Log.w(TAG, "clearPassiveListenerCallbackAsync failed: ${it.javaClass.simpleName}") }
        work.close()
        try {
            context.unregisterReceiver(batteryReceiver)
        } catch (_: IllegalArgumentException) {
        }
    }

    private fun post(block: suspend () -> Unit) {
        work.trySend(block)
    }

    // ---- Passive callbacks: enqueue only ---------------------------------------

    private val callback = object : PassiveListenerCallback {
        override fun onRegistered() {
            Log.i(TAG, "Passive listener registered")
        }

        override fun onRegistrationFailed(throwable: Throwable) {
            Log.e(TAG, "Passive listener registration failed: ${throwable.javaClass.simpleName}")
            post { onRegistrationFailedTask() }
        }

        override fun onPermissionLost() {
            Log.e(TAG, "Health Services permission lost — re-evaluating grants")
            post { registeredTypes = emptySet() }
        }

        override fun onNewDataPointsReceived(dataPoints: DataPointContainer) {
            val boot = Instant.now().minusMillis(SystemClock.elapsedRealtime())
            post { handlePoints(dataPoints, boot) }
        }
    }

    // ---- Consumer tasks --------------------------------------------------------

    private fun granted(permission: String): Boolean =
        ContextCompat.checkSelfPermission(context, permission) == android.content.pm.PackageManager.PERMISSION_GRANTED

    private fun currentGrants(): Grants = Grants(
        motion = granted(PERM_ACTIVITY_RECOGNITION),
        hr = granted(PERM_BODY_SENSORS) && granted(PERM_BODY_SENSORS_BACKGROUND)
    )

    private suspend fun fetchCapabilities(): Set<DataType<*, *>>? = withContext(Dispatchers.IO) {
        runCatching {
            passiveClient.getCapabilitiesAsync().get(CAPABILITY_TIMEOUT_S, TimeUnit.SECONDS)
                .supportedDataTypesPassiveMonitoring
        }.getOrNull()
    }

    private suspend fun clearRegistration() {
        withContext(Dispatchers.IO) {
            runCatching { passiveClient.clearPassiveListenerCallbackAsync().get(CLEAR_TIMEOUT_S, TimeUnit.SECONDS) }
        }
        registeredTypes = emptySet()
    }

    /** Brings the registration in line with current grants and capabilities. */
    private suspend fun reconcile() {
        val supported = capabilities ?: fetchCapabilities()?.also { capabilities = it }
        val grants = currentGrants()
        if (grants != lastGrants) {
            hrBlocked = false
            lastGrants = grants
        }

        useDailySteps = supported != null && DataType.STEPS !in supported && DataType.STEPS_DAILY in supported
        val types = mutableSetOf<DataType<*, *>>()
        if (grants.motion) {
            if (useDailySteps) types += DataType.STEPS_DAILY
            else if (supported == null || DataType.STEPS in supported) types += DataType.STEPS
            if (supported != null) {
                if (DataType.FLOORS_DAILY in supported) types += DataType.FLOORS_DAILY
                if (DataType.DISTANCE_DAILY in supported) types += DataType.DISTANCE_DAILY
            }
        }
        if (grants.hr && !hrBlocked && supported != null && DataType.HEART_RATE_BPM in supported) {
            types += DataType.HEART_RATE_BPM
        }

        if (types == registeredTypes) return
        if (registeredTypes.isNotEmpty()) clearRegistration()
        if (types.isEmpty()) {
            Log.i(TAG, "No granted passive metrics — not registered")
            return
        }
        try {
            val config = PassiveListenerConfig.builder()
                .setDataTypes(types)
                .setShouldUserActivityInfoBeRequested(false)
                .build()
            passiveClient.setPassiveListenerCallback(config, directExecutor, callback)
            registeredTypes = types
            Log.i(TAG, "Passive registration: motion=${grants.motion} hr=${DataType.HEART_RATE_BPM in types} blocked=$hrBlocked")
        } catch (e: Exception) {
            Log.e(TAG, "Passive registration threw: ${e.javaClass.simpleName}")
            if (DataType.HEART_RATE_BPM in types) {
                hrBlocked = true
                reconcile()
            }
        }
    }

    /** HR-including registration failed: drop HR and register motion-only. Other failures retry on tick. */
    private suspend fun onRegistrationFailedTask() {
        val hrWasRegistered = DataType.HEART_RATE_BPM in registeredTypes
        registeredTypes = emptySet()
        if (hrWasRegistered) {
            hrBlocked = true
            Log.w(TAG, "Passive HR registration failed — falling back to motion-only")
            reconcile()
        }
    }

    private suspend fun tick() {
        val now = System.currentTimeMillis()
        if (stepsBucket.isDue(now)) {
            val entry = stepsBucket.drain()
            val records = if (entry != null) {
                listOf(HealthRecordMapper.steps(entry.totalSteps, entry.startMs, entry.endMs))
            } else {
                emptyList()
            }
            commit(records)
        } else if (pendingRecords.isNotEmpty() || checkpoints.needsRetry) {
            commit(emptyList())
        }
        reconcile()
    }

    private suspend fun restoreCheckpoints() {
        val loaded = dao.loadCheckpoints()
        checkpoints = CheckpointDelta(loaded)
        val rows = loaded.associateBy { it.name }
        rows[CP_STEPS_BUCKET]?.let {
            if (it.pendingTotal > 0) stepsBucket.restore(StepsBucket.Entry(it.pendingTotal, it.pendingStart, it.pendingEnd))
        }
        rows[CP_FLOORS]?.let { floors.restore(DailyCounter.State(it.day, it.high, it.lastTs)) }
        rows[CP_DISTANCE]?.let { distance.restore(DailyCounter.State(it.day, it.high, it.lastTs)) }
        rows[CP_STEPS_DAILY]?.let { dailySteps.restore(DailyCounter.State(it.day, it.high, it.lastTs)) }
    }

    /**
     * Writes outgoing records plus changed checkpoints in one transaction.
     * A pending bucket with no steps is kept; an empty bucket removes its row.
     */
    private suspend fun commit(records: List<HealthRecordEntity>) {
        val upserts = mutableListOf<CollectorCheckpointEntity>()
        val deletes = mutableListOf<String>()
        floors.snapshot()?.let { upserts += counterRow(CP_FLOORS, it) }
        distance.snapshot()?.let { upserts += counterRow(CP_DISTANCE, it) }
        dailySteps.snapshot()?.let { upserts += counterRow(CP_STEPS_DAILY, it) }
        val bucket = stepsBucket.snapshot()
        if (bucket != null) {
            upserts += CollectorCheckpointEntity(
                name = CP_STEPS_BUCKET, day = 0, high = 0, lastTs = 0,
                pendingTotal = bucket.totalSteps, pendingStart = bucket.startMs, pendingEnd = bucket.endMs
            )
        } else {
            deletes += CP_STEPS_BUCKET
        }
        // A failed transaction leaves the outgoing rows in memory. A later
        // checkpoint must include those same rows before advancing the counters.
        pendingRecords += records
        withContext(NonCancellable) {
            checkpoints.commit(pendingRecords.toList(), upserts, deletes) { r, u, d ->
                dao.commitTransition(r, u, d)
            }
            if (pendingRecords.isNotEmpty()) {
                pendingRecords.clear()
                onRecordsAvailable()
            }
        }
    }

    private fun counterRow(name: String, state: DailyCounter.State) = CollectorCheckpointEntity(
        name = name, day = state.day, high = state.high, lastTs = state.last,
        pendingTotal = 0, pendingStart = 0, pendingEnd = 0
    )

    private fun delta(counter: DailyCounter, value: Double, end: Instant) =
        counter.update(value, end.toEpochMilli(), end.atZone(java.time.ZoneId.systemDefault()).toLocalDate().toEpochDay())

    /** Samples are gated on their own timestamps, not on wall-clock arrival. */
    private fun acceptHr(tsMs: Long): Boolean {
        val last = lastHrTs
        if (last != null && tsMs - last < HR_MIN_INTERVAL_MS) return false
        lastHrTs = tsMs
        return true
    }

    private suspend fun handlePoints(dp: DataPointContainer, boot: Instant) {
        val out = mutableListOf<HealthRecordEntity>()
        val grants = currentGrants()
        if (grants.hr) {
            dp.getData(DataType.HEART_RATE_BPM)
                .map { it.value.toInt() to it.getTimeInstant(boot).toEpochMilli() }
                .sortedBy { it.second }
                .forEach { (bpm, ts) ->
                    if (bpm > 0 && acceptHr(ts)) out += HealthRecordMapper.heartRate(bpm, ts)
                }
        }
        val motionChanged = grants.motion && collectMotion(dp, boot, out)
        if (motionChanged || out.isNotEmpty()) commit(out)
    }

    private fun collectMotion(dp: DataPointContainer, boot: Instant, out: MutableList<HealthRecordEntity>): Boolean {
        val previous = stepsBucket.snapshot()
        val floorPoints = dp.getData(DataType.FLOORS_DAILY)
        val distancePoints = dp.getData(DataType.DISTANCE_DAILY)
        floorPoints.sortedBy { it.endDurationFromBoot }.forEach { p ->
            delta(floors, p.value, p.getEndInstant(boot))?.let {
                out += HealthRecordMapper.floors(it.count, it.start, it.end)
            }
        }
        distancePoints.sortedBy { it.endDurationFromBoot }.forEach { p ->
            delta(distance, p.value * 100.0, p.getEndInstant(boot))?.let {
                out += HealthRecordMapper.distanceCm(it.count, it.start, it.end)
            }
        }
        if (useDailySteps) {
            dp.getData(DataType.STEPS_DAILY).sortedBy { it.endDurationFromBoot }.forEach { p ->
                delta(dailySteps, p.value.toDouble(), p.getEndInstant(boot))?.let {
                    stepsBucket.add(it.count, it.start, it.end)
                }
            }
        } else {
            dp.getData(DataType.STEPS).forEach { p ->
                stepsBucket.add(
                    p.value,
                    p.getStartInstant(boot).toEpochMilli(),
                    p.getEndInstant(boot).toEpochMilli()
                )
            }
        }
        return previous != stepsBucket.snapshot() || floorPoints.isNotEmpty() || distancePoints.isNotEmpty() ||
            (useDailySteps && dp.getData(DataType.STEPS_DAILY).isNotEmpty())
    }
}
