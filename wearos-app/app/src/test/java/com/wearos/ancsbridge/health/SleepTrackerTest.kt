package com.wearos.ancsbridge.health

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Passive asleep tracker: timestamp handling, restart persistence, unknown/invalid events,
 * gaps, reboot and overlong intervals. All timestamps are synthetic epoch milliseconds.
 */
class SleepTrackerTest {

    private val t0 = 1_700_000_000_000L
    private val hour = 3_600_000L
    private val boot = 5_000_000L
    private val day = 24 * hour

    private fun asleep(ts: Long) = SleepTracker.Event(SleepTracker.Kind.ASLEEP, ts)
    private fun wake(ts: Long) = SleepTracker.Event(SleepTracker.Kind.WAKE, ts)
    private fun unknown(ts: Long) = SleepTracker.Event(SleepTracker.Kind.UNKNOWN, ts)

    @Test
    fun asleepThenWakeEmitsOneInterval() {
        val tracker = SleepTracker()
        val out = tracker.apply(boot, listOf(asleep(t0), wake(t0 + 7 * hour)))
        assertEquals(listOf(SleepTracker.Interval(t0, t0 + 7 * hour)), out)
        assertEquals(0L, tracker.openStartMs)
    }

    @Test
    fun duplicateAsleepWhileOpenKeepsFirstStart() {
        val tracker = SleepTracker()
        tracker.apply(boot, listOf(asleep(t0)))
        val out = tracker.apply(boot, listOf(asleep(t0 + hour), wake(t0 + 2 * hour)))
        assertEquals(listOf(SleepTracker.Interval(t0, t0 + 2 * hour)), out)
    }

    @Test
    fun unknownEventsAreIgnoredAndDoNotAdvanceTheClock() {
        val tracker = SleepTracker()
        val out = tracker.apply(boot, listOf(asleep(t0), unknown(t0 + hour), wake(t0 + 2 * hour)))
        assertEquals(listOf(SleepTracker.Interval(t0, t0 + 2 * hour)), out)

        val stale = SleepTracker()
        stale.apply(boot, listOf(asleep(t0), unknown(t0 + 5 * hour)))
        assertEquals("unknown must not move lastEventMs", t0, stale.lastEventMs)
    }

    @Test
    fun wakeWithoutOpenIntervalEmitsNothing() {
        val tracker = SleepTracker()
        assertTrue(tracker.apply(boot, listOf(wake(t0))).isEmpty())
    }

    @Test
    fun batchIsAppliedInTimestampOrder() {
        val tracker = SleepTracker()
        val out = tracker.apply(boot, listOf(wake(t0 + 3 * hour), asleep(t0)))
        assertEquals(listOf(SleepTracker.Interval(t0, t0 + 3 * hour)), out)
    }

    @Test
    fun repeatedAndStaleEventsAcrossBatchesAreSkipped() {
        val tracker = SleepTracker()
        tracker.apply(boot, listOf(asleep(t0), wake(t0 + hour)))
        // Same events resent after an unacked batch: no second interval.
        val replay = tracker.apply(boot, listOf(asleep(t0), wake(t0 + hour)))
        assertTrue(replay.isEmpty())
        // A late event older than the last applied timestamp is dropped, not reordered.
        val late = tracker.apply(boot, listOf(asleep(t0 - hour)))
        assertTrue(late.isEmpty())
        assertEquals(0L, tracker.openStartMs)
    }

    @Test
    fun zeroTimestampAsleepNeverOpensAnInterval() {
        val tracker = SleepTracker()
        val out = tracker.apply(boot, listOf(asleep(0L), wake(t0)))
        assertTrue(out.isEmpty())
    }

    @Test
    fun restartResumesOpenIntervalFromCheckpoint() {
        val first = SleepTracker()
        first.apply(boot, listOf(asleep(t0)))
        val checkpoint = first.toCheckpoint()

        val restarted = SleepTracker()
        restarted.restore(checkpoint)
        assertEquals(t0, restarted.openStartMs)
        assertEquals(boot, restarted.bootMs)
        val out = restarted.apply(boot, listOf(wake(t0 + 4 * hour)))
        assertEquals(listOf(SleepTracker.Interval(t0, t0 + 4 * hour)), out)
    }

    @Test
    fun checkpointRoundTripPreservesAllState() {
        val tracker = SleepTracker()
        tracker.apply(boot, listOf(asleep(t0), unknown(t0 + 1)))
        val restored = SleepTracker()
        restored.restore(tracker.toCheckpoint())
        assertEquals(tracker.openStartMs, restored.openStartMs)
        assertEquals(tracker.lastEventMs, restored.lastEventMs)
        assertEquals(tracker.bootMs, restored.bootMs)
    }

    @Test
    fun restoreWithoutCheckpointStartsClean() {
        val tracker = SleepTracker()
        tracker.restore(null)
        assertEquals(0L, tracker.openStartMs)
        assertEquals(0L, tracker.lastEventMs)
        assertEquals(0L, tracker.bootMs)
    }

    @Test
    fun rebootDiscardsOpenIntervalWithoutEmittingIt() {
        val tracker = SleepTracker()
        tracker.apply(boot, listOf(asleep(t0)))
        val out = tracker.apply(boot + 10 * hour, listOf(wake(t0 + hour)))
        assertTrue("reboot cannot be measured across the gap", out.isEmpty())
        assertEquals(0L, tracker.openStartMs)
    }

    @Test
    fun revokedPermissionClearsOpenIntervalAndBlocksDelayedEventsAfterRestart() {
        val tracker = SleepTracker()
        tracker.apply(boot, listOf(asleep(t0)))
        assertTrue(tracker.setAccess(false, t0 + hour, boot))
        val restarted = SleepTracker().also { it.restore(tracker.toCheckpoint()) }
        assertEquals(0L, restarted.openStartMs)
        assertTrue(restarted.apply(boot, listOf(asleep(t0 + 2 * hour))).isEmpty())
        assertTrue(restarted.setAccess(true, t0 + 3 * hour, boot))
        assertTrue(restarted.apply(boot, listOf(asleep(t0 + 2 * hour), wake(t0 + 4 * hour))).isEmpty())
        assertEquals(listOf(SleepTracker.Interval(t0 + 5 * hour, t0 + 6 * hour)),
            restarted.apply(boot, listOf(asleep(t0 + 5 * hour), wake(t0 + 6 * hour))))
    }

    @Test
    fun clockRollbackDropsPartialIntervalAndAcceptsNewTransitions() {
        val tracker = SleepTracker()
        tracker.apply(boot, listOf(asleep(t0)))
        assertEquals(listOf(SleepTracker.Interval(t0 - hour, t0 - hour / 2)),
            tracker.apply(boot - 2 * hour, listOf(wake(t0 - 2 * hour + 1), asleep(t0 - hour), wake(t0 - hour / 2))))
    }

    @Test
    fun smallBootClockJitterKeepsOpenInterval() {
        val tracker = SleepTracker()
        tracker.apply(boot, listOf(asleep(t0)))
        val out = tracker.apply(boot + SleepTracker.BOOT_TOLERANCE_MS, listOf(wake(t0 + hour)))
        assertEquals(listOf(SleepTracker.Interval(t0, t0 + hour)), out)
    }

    @Test
    fun gapWithoutEventsNeitherClosesNorFabricatesAnInterval() {
        val tracker = SleepTracker()
        assertTrue(tracker.apply(boot, listOf(asleep(t0))).isEmpty())
        assertTrue(tracker.apply(boot, emptyList()).isEmpty())
        val out = tracker.apply(boot, listOf(wake(t0 + 6 * hour)))
        assertEquals(listOf(SleepTracker.Interval(t0, t0 + 6 * hour)), out)
    }

    @Test
    fun intervalExactlyAtTwentyFourHoursIsKept() {
        val tracker = SleepTracker()
        val out = tracker.apply(boot, listOf(asleep(t0), wake(t0 + day)))
        assertEquals(listOf(SleepTracker.Interval(t0, t0 + day)), out)
    }

    @Test
    fun intervalOverTwentyFourHoursIsDiscardedNotTruncated() {
        val tracker = SleepTracker()
        val out = tracker.apply(boot, listOf(asleep(t0), wake(t0 + day + 1)))
        assertTrue(out.isEmpty())
        assertEquals(0L, tracker.openStartMs)
    }

    @Test
    fun overlongOpenIntervalRestartsAtNextAsleep() {
        val tracker = SleepTracker()
        tracker.apply(boot, listOf(asleep(t0)))
        val out = tracker.apply(boot, listOf(asleep(t0 + day + hour), wake(t0 + day + 3 * hour)))
        assertEquals(listOf(SleepTracker.Interval(t0 + day + hour, t0 + day + 3 * hour)), out)
    }
}
