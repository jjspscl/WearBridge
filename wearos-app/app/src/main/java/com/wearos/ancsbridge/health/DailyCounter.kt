package com.wearos.ancsbridge.health

/** Treat the first reading after startup or local midnight as a baseline.
 * Keep a high-water mark after a downward correction to avoid duplicate credit.
 */
internal class DailyCounter {
    data class Delta(val count: Long, val start: Long, val end: Long)
    private var last = Long.MIN_VALUE
    private var day = Long.MIN_VALUE
    private var high = 0L

    @Synchronized fun update(value: Double, timestamp: Long, localDay: Long): Delta? {
        if (!value.isFinite() || value < 0 || value > 4294967295.0 || timestamp <= last) return null
        val total = value.toLong()
        val from = last
        last = timestamp
        if (day != localDay) {
            day = localDay
            high = total
            return null
        }
        if (total <= high) return null
        return Delta(total - high, from, timestamp).also { high = total }
    }
}
