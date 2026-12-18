package com.wearos.ancsbridge.health

/**
 * Daily cumulative counter to interval deltas.
 *
 * Rules:
 *  - Stale (timestamp <= last), equal, decreasing, or non-finite readings never emit.
 *    The high-water mark is kept, so a downward correction cannot replay credit.
 *  - Local-day change (midnight): the first reading of the new day is a baseline.
 *  - Restore from checkpoint (same process day or a restart): the first fresh
 *    reading rebaselines (high = max(high, total)) without crediting the
 *    downtime gap. Later readings emit normal deltas.
 *
 * State is written atomically with the records it accounts for (see
 * HealthDao.commitTransition). Confined to the collector's serial consumer.
 */
internal class DailyCounter {
    data class Delta(val count: Long, val start: Long, val end: Long)
    data class State(val day: Long, val high: Long, val last: Long)

    private var last = Long.MIN_VALUE
    private var day = Long.MIN_VALUE
    private var high = 0L
    private var rebaselinePending = false

    fun restore(state: State) {
        day = state.day
        high = state.high
        last = state.last
        rebaselinePending = true
    }

    /** Null until the first accepted reading. */
    fun snapshot(): State? = if (day == Long.MIN_VALUE) null else State(day, high, last)

    fun update(value: Double, timestamp: Long, localDay: Long): Delta? {
        if (!value.isFinite() || value < 0 || value > 4294967295.0 || timestamp <= last) return null
        val total = value.toLong()
        val from = last
        last = timestamp
        if (day != localDay) {
            day = localDay
            high = total
            rebaselinePending = false
            return null
        }
        if (rebaselinePending) {
            rebaselinePending = false
            if (total > high) high = total
            return null
        }
        if (total <= high) return null
        return Delta(total - high, from, timestamp).also { high = total }
    }
}
