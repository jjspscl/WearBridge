package com.wearos.ancsbridge.health

/**
 * Passive asleep tracker. Confined to the collector's consumer coroutine.
 *
 * Rules:
 *  - ASLEEP opens an interval. A duplicate ASLEEP while open changes nothing.
 *  - PASSIVE or EXERCISE is the only explicit wake and closes an open interval.
 *  - UNKNOWN is ignored. Gaps, missing events and reboots never close or fabricate an interval.
 *  - Events are applied in timestamp order within a batch. An event at or before the last
 *    applied timestamp is a duplicate or stale late event and is skipped. This favours
 *    dropping over reordering history.
 *  - A reboot (boot time moved by more than [BOOT_TOLERANCE_MS]) discards the open interval
 *    without emitting it.
 *  - Intervals longer than the wire limit are discarded rather than truncated.
 *
 * State persists as one collector_checkpoint row (see [toCheckpoint]), so a restart resumes
 * the open interval.
 */
internal class SleepTracker {

    enum class Kind { ASLEEP, WAKE, UNKNOWN }

    data class Event(val kind: Kind, val tsMs: Long)

    /** A completed asleep interval ready to become a DETECTED_SLEEP row. */
    data class Interval(val startMs: Long, val endMs: Long)

    var openStartMs: Long = 0L
        private set
    var lastEventMs: Long = 0L
        private set
    var bootMs: Long = 0L
        private set
    private var suspended = false

    fun restore(row: CollectorCheckpointEntity?) {
        if (row == null) return
        openStartMs = row.high
        lastEventMs = row.day
        bootMs = row.lastTs
        suspended = row.pendingTotal != 0L
    }

    fun toCheckpoint() = CollectorCheckpointEntity(
        name = NAME, day = lastEventMs, high = openStartMs, lastTs = bootMs,
        pendingTotal = if (suspended) 1L else 0L, pendingStart = 0L, pendingEnd = 0L
    )

    /** A new grant cannot authorize replaying activity from the revoked period. */
    fun setAccess(allowed: Boolean, nowMs: Long, bootNowMs: Long): Boolean {
        if (allowed == !suspended) return false
        suspended = !allowed
        openStartMs = 0L
        lastEventMs = nowMs
        bootMs = bootNowMs
        return true
    }

    /** Applies one batch. Returns the intervals that closed, in timestamp order. */
    fun apply(bootNowMs: Long, events: List<Event>): List<Interval> {
        if (suspended) return emptyList()
        val out = mutableListOf<Interval>()
        if (bootMs != 0L && kotlin.math.abs(bootNowMs - bootMs) > BOOT_TOLERANCE_MS) {
            // Never carry open sleep across a reboot or wall-clock correction.
            // If the clock went backwards, retain elapsed ordering in the new epoch.
            if (bootNowMs < bootMs) lastEventMs = (lastEventMs - bootMs + bootNowMs).coerceAtLeast(0)
            openStartMs = 0L
        }
        bootMs = bootNowMs

        for (event in events.filter { it.kind != Kind.UNKNOWN }.sortedBy { it.tsMs }) {
            if (event.tsMs <= lastEventMs || event.tsMs < bootNowMs) continue
            when (event.kind) {
                Kind.ASLEEP -> {
                    if (openStartMs != 0L && event.tsMs - openStartMs > HealthTlv.MAX_DETECTED_SLEEP_MS) {
                        openStartMs = 0L
                    }
                    if (openStartMs == 0L) openStartMs = event.tsMs
                }
                Kind.WAKE -> {
                    val start = openStartMs
                    if (start != 0L) {
                        val end = event.tsMs
                        if (end > start && end - start <= HealthTlv.MAX_DETECTED_SLEEP_MS && start > 0L) {
                            out += Interval(start, end)
                        }
                        openStartMs = 0L
                    }
                }
                Kind.UNKNOWN -> Unit
            }
            lastEventMs = event.tsMs
        }
        return out
    }

    companion object {
        const val NAME = "sleep"
        const val BOOT_TOLERANCE_MS = 30_000L
    }
}
