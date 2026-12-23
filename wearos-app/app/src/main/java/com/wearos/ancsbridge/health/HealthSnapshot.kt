package com.wearos.ancsbridge.health

import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId

/**
 * Last night's sleep: detected intervals merged when they are within [SleepGrouping.GROUP_GAP_MS]
 * of each other. [unionMs] is the measured asleep time, not the span.
 */
data class SleepSession(val startMs: Long, val endMs: Long, val unionMs: Long)

/**
 * Read-only view over the private local summaries. Never triggers BLE, collection or ACK.
 * [lastNight] is null unless a session wakes today and is at least [SleepGrouping.MIN_NIGHT_MS].
 */
data class HealthSnapshot(
    val latestHeartRateBpm: Int?,
    val latestHeartRateEndMs: Long?,
    val stepsToday: Long?,
    val distanceCmToday: Long?,
    val floorsToday: Long?,
    val lastNight: SleepSession?,
    val heartRateSeries: List<LocalSummaryEntity>,
    val activitySeriesToday: List<LocalSummaryEntity>,
    val sleepSeries: List<LocalSummaryEntity>,
    val distanceSeries: List<LocalSummaryEntity> = emptyList(),
    val floorsSeries: List<LocalSummaryEntity> = emptyList()
)

object SleepGrouping {
    const val GROUP_GAP_MS = 2L * 60 * 60 * 1000
    const val MIN_NIGHT_MS = 3L * 60 * 60 * 1000

    /**
     * Merges raw intervals into sessions. Intervals that overlap or sit within the gap join one session.
     * The union is the sum of the merged raw intervals, which cannot double count overlaps.
     */
    fun sessions(intervals: List<LocalSummaryEntity>): List<SleepSession> {
        val sorted = intervals.sortedBy { it.startMs }
        val out = mutableListOf<SleepSession>()
        var start = 0L
        var end = 0L
        var union = 0L
        var open = false
        for (iv in sorted) {
            if (open && iv.startMs - end <= GROUP_GAP_MS) {
                if (iv.endMs > end) {
                    union += iv.endMs - maxOf(iv.startMs, end)
                    end = iv.endMs
                }
            } else {
                if (open) out += SleepSession(start, end, union)
                start = iv.startMs
                end = iv.endMs
                union = iv.endMs - iv.startMs
                open = true
            }
        }
        if (open) out += SleepSession(start, end, union)
        return out
    }

    /** Longest qualifying session on today's wake date, matching the phone. */
    fun lastNight(intervals: List<LocalSummaryEntity>, todayStartMs: Long, nowMs: Long): SleepSession? =
        sessions(intervals)
            .filter { it.endMs >= todayStartMs && it.endMs <= nowMs && it.unionMs >= MIN_NIGHT_MS }
            .maxByOrNull { it.unionMs }
}

object HealthSnapshots {

    /** A heart rate older than this is treated as stale and shown neutrally. */
    const val STALE_HR_MS = 30L * 60 * 1000

    suspend fun load(dao: HealthDao, nowMs: Long, zone: ZoneId = ZoneId.systemDefault()): HealthSnapshot {
        val todayStart = LocalDate.ofInstant(Instant.ofEpochMilli(nowMs), zone).atStartOfDay(zone).toInstant().toEpochMilli()
        val hr = dao.summariesSince(LocalSummaries.KIND_HEART_RATE, nowMs - LocalSummaries.HR_RETENTION_MS)
        val activity = dao.summariesSince(LocalSummaries.KIND_ACTIVITY, todayStart).filter { it.startMs >= todayStart }
        val distance = dao.summariesSince(LocalSummaries.KIND_DISTANCE_CM, todayStart).filter { it.startMs >= todayStart }
        val floors = dao.summariesSince(LocalSummaries.KIND_FLOORS, todayStart).filter { it.startMs >= todayStart }
        val sleep = dao.summariesSince(LocalSummaries.KIND_SLEEP, nowMs - LocalSummaries.ACTIVITY_RETENTION_MS)
        val latestHr = hr.lastOrNull()
        return HealthSnapshot(
            latestHeartRateBpm = latestHr?.value?.toInt(),
            latestHeartRateEndMs = latestHr?.endMs,
            stepsToday = if (activity.isEmpty()) null else activity.sumOf { it.value },
            distanceCmToday = if (distance.isEmpty()) null else distance.sumOf { it.value },
            floorsToday = if (floors.isEmpty()) null else floors.sumOf { it.value },
            lastNight = SleepGrouping.lastNight(sleep, todayStart, nowMs),
            heartRateSeries = hr,
            activitySeriesToday = activity,
            sleepSeries = sleep,
            distanceSeries = distance,
            floorsSeries = floors
        )
    }

    /**
     * Heart-rate samples that start inside the last night's sleep interval [start, end).
     * Empty when there is no qualifying session. No clock-time fallback.
     */
    fun overnightHeartRate(snapshot: HealthSnapshot): List<LocalSummaryEntity> {
        val night = snapshot.lastNight ?: return emptyList()
        return snapshot.heartRateSeries.filter { sample ->
            sample.startMs in night.startMs until night.endMs &&
                snapshot.sleepSeries.any { sample.startMs in it.startMs until it.endMs }
        }
    }

    fun isStale(snapshot: HealthSnapshot, nowMs: Long): Boolean {
        val end = snapshot.latestHeartRateEndMs ?: return true
        return nowMs - end !in 0..STALE_HR_MS
    }

    /** Heart-rate text: neutral when hidden, stale or missing; never invents a value. */
    fun heartRateText(snapshot: HealthSnapshot, hide: Boolean, nowMs: Long): String = when {
        hide -> "Hidden"
        snapshot.latestHeartRateBpm == null || isStale(snapshot, nowMs) -> "No recent reading"
        else -> "${snapshot.latestHeartRateBpm} bpm"
    }

    fun stepsText(snapshot: HealthSnapshot, hide: Boolean): String = when {
        hide -> "Hidden"
        snapshot.stepsToday == null -> "No steps yet"
        else -> "${snapshot.stepsToday} steps today"
    }

    /** Distance in metres from centimetre rows. Whole metres only. */
    fun distanceText(snapshot: HealthSnapshot, hide: Boolean): String = when {
        hide -> "Hidden"
        snapshot.distanceCmToday == null -> "No distance yet"
        else -> "${snapshot.distanceCmToday / 100} m today"
    }

    fun floorsText(snapshot: HealthSnapshot, hide: Boolean): String = when {
        hide -> "Hidden"
        snapshot.floorsToday == null -> "No floors yet"
        else -> "${snapshot.floorsToday} floors today"
    }

    fun sleepText(snapshot: HealthSnapshot, hide: Boolean): String {
        val night = snapshot.lastNight
        return when {
            hide -> "Hidden"
            night == null -> "No sleep detected"
            else -> "Detected ${night.unionMs / 3_600_000L}h ${(night.unionMs / 60_000L) % 60}m"
        }
    }

    /**
     * Whether values may be shown. False when the user hides values or when the watch has no
     * active iPhone link. Neutral text is used in that case, so stale numbers never linger on a surface.
     */
    fun visible(hide: Boolean, linked: Boolean): Boolean = !hide && linked
}

/** Persisted user preference: whether health values are replaced with neutral text. Default show. */
object HealthPrefs {
    private const val PREFS = "health_bridge"
    private const val KEY_HIDE_VALUES = "hide_values"

    fun hideValues(context: android.content.Context): Boolean =
        context.getSharedPreferences(PREFS, android.content.Context.MODE_PRIVATE)
            .getBoolean(KEY_HIDE_VALUES, false)

    fun setHideValues(context: android.content.Context, hide: Boolean) {
        context.getSharedPreferences(PREFS, android.content.Context.MODE_PRIVATE)
            .edit().putBoolean(KEY_HIDE_VALUES, hide).apply()
        HealthSurfaces.notifyChanged(context, force = true)
    }
}
