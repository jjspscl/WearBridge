package com.wearos.ancsbridge.health

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Local summary mapping, sleep grouping and last-night selection. Synthetic epoch ms only. */
class SleepGroupingTest {

    private val t0 = 1_700_000_000_000L
    private val hour = 3_600_000L

    private fun interval(startMs: Long, endMs: Long) = LocalSummaryEntity(
        kind = LocalSummaries.KIND_SLEEP, startMs = startMs, endMs = endMs, value = 0L
    )

    // ---- LocalSummaries mapping -------------------------------------------------

    @Test
    fun detectedSleepRowMapsToSleepSummaryWithZeroValue() {
        val record = HealthRecordEntity(
            recordId = 42L, type = HealthTlv.TYPE_DETECTED_SLEEP,
            startEpochMs = t0, endEpochMs = t0 + 8 * hour, value = null
        )
        assertEquals(
            LocalSummaryEntity(kind = LocalSummaries.KIND_SLEEP, startMs = t0, endMs = t0 + 8 * hour, value = 0L),
            LocalSummaries.from(record)
        )
    }

    @Test
    fun heartRateRowKeepsBpmAsValue() {
        val record = HealthRecordEntity(
            recordId = 1L, type = HealthTlv.TYPE_HEART_RATE, startEpochMs = t0, endEpochMs = t0, value = 72.0
        )
        assertEquals(72L, LocalSummaries.from(record)?.value)
        assertEquals(LocalSummaries.KIND_HEART_RATE, LocalSummaries.from(record)?.kind)
    }

    @Test
    fun typesWithoutSummaryMapToNull() {
        val battery = HealthRecordEntity(
            recordId = 2L, type = HealthTlv.TYPE_BATTERY, startEpochMs = t0, endEpochMs = t0, value = 80.0
        )
        assertNull(LocalSummaries.from(battery))
    }

    @Test
    fun retentionCutoffsAreExactWindows() {
        val now = t0
        assertEquals(now - 48 * hour, LocalSummaries.hrCutoff(now))
        assertEquals(now - 14 * 24 * hour, LocalSummaries.activityCutoff(now))
    }

    // ---- SleepGrouping.sessions ---------------------------------------------------

    @Test
    fun intervalsWithinTwoHoursMergeAndExactlyTwoHoursIsStillOneSession() {
        val sessions = SleepGrouping.sessions(listOf(
            interval(t0, t0 + 2 * hour),
            interval(t0 + 4 * hour, t0 + 6 * hour),
        ))
        assertEquals(listOf(SleepSession(t0, t0 + 6 * hour, 4 * hour)), sessions)
    }

    @Test
    fun gapJustOverTwoHoursSplitsSessions() {
        val sessions = SleepGrouping.sessions(listOf(
            interval(t0, t0 + 2 * hour),
            interval(t0 + 4 * hour + 1, t0 + 6 * hour),
        ))
        assertEquals(2, sessions.size)
    }

    @Test
    fun overlappingIntervalsCountUnionOnce() {
        val sessions = SleepGrouping.sessions(listOf(
            interval(t0, t0 + 3 * hour),
            interval(t0 + hour, t0 + 4 * hour),
        ))
        assertEquals(listOf(SleepSession(t0, t0 + 4 * hour, 4 * hour)), sessions)
    }

    @Test
    fun containedIntervalDoesNotExtendSession() {
        val sessions = SleepGrouping.sessions(listOf(
            interval(t0, t0 + 5 * hour),
            interval(t0 + hour, t0 + 2 * hour),
        ))
        assertEquals(listOf(SleepSession(t0, t0 + 5 * hour, 5 * hour)), sessions)
    }

    @Test
    fun unsortedInputGroupsLikeSortedInput() {
        val sessions = SleepGrouping.sessions(listOf(
            interval(t0 + 4 * hour, t0 + 6 * hour),
            interval(t0, t0 + 2 * hour),
        ))
        assertEquals(listOf(SleepSession(t0, t0 + 6 * hour, 4 * hour)), sessions)
    }

    @Test
    fun emptyInputHasNoSessions() {
        assertTrue(SleepGrouping.sessions(emptyList()).isEmpty())
    }

    // ---- SleepGrouping.lastNight ---------------------------------------------------

    private val todayStart = t0 + 12 * hour
    private val now = todayStart + 10 * hour

    @Test
    fun wakeExactlyAtTodayStartCounts() {
        val night = SleepGrouping.lastNight(listOf(interval(todayStart - 4 * hour, todayStart)), todayStart, now)
        assertEquals(todayStart, night?.endMs)
    }

    @Test
    fun wakeOneMillisecondBeforeTodayIsYesterdays() {
        val night = SleepGrouping.lastNight(
            listOf(interval(todayStart - 5 * hour, todayStart - 1)), todayStart, now
        )
        assertNull(night)
    }

    @Test
    fun wakeAfterNowIsIgnored() {
        val night = SleepGrouping.lastNight(
            listOf(interval(now - 4 * hour, now + 1)), todayStart, now
        )
        assertNull(night)
    }

    @Test
    fun minimumUnionIsThreeHoursInclusive() {
        val exact = SleepGrouping.lastNight(listOf(interval(todayStart, todayStart + 3 * hour)), todayStart, now)
        assertEquals(3 * hour, exact?.unionMs)
        val short = SleepGrouping.lastNight(listOf(interval(todayStart, todayStart + 3 * hour - 1)), todayStart, now)
        assertNull(short)
    }

    @Test
    fun laterNapDoesNotHideEarlierQualifyingNight() {
        val night = SleepGrouping.lastNight(listOf(
            interval(todayStart, todayStart + 4 * hour),
            interval(todayStart + 6 * hour + 1, todayStart + 7 * hour + 1),
        ), todayStart, now)
        assertEquals(todayStart + 4 * hour, night?.endMs)
    }

    @Test
    fun longestQualifyingSessionWinsOnBothPlatforms() {
        val night = SleepGrouping.lastNight(listOf(
            interval(todayStart - hour, todayStart + 4 * hour),
            interval(todayStart + 6 * hour + 1, todayStart + 10 * hour),
        ), todayStart, now)
        assertEquals(todayStart + 4 * hour, night?.endMs)
    }

    @Test
    fun shortCalendarDayUsesCallerBoundary() {
        // A 23-hour local day: the caller supplies its real start, so a wake 22.5 h after the
        // previous midnight is still yesterday's and one 23 h after is today's.
        val midnight = t0
        val dayStart = midnight + 23 * hour
        val before = SleepGrouping.lastNight(listOf(interval(midnight - 3 * hour, midnight + 22 * hour + 1800_000L)), dayStart, dayStart + 2 * hour)
        assertNull(before)
        val after = SleepGrouping.lastNight(listOf(interval(midnight + 16 * hour, dayStart)), dayStart, dayStart + 2 * hour)
        assertEquals(dayStart, after?.endMs)
    }
}
