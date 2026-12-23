package com.wearos.ancsbridge.health

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Snapshot visibility, heart-rate staleness and overnight window rules. Pure functions only;
 * the DAO-backed load() is not exercised here. Synthetic epoch ms.
 */
class HealthSnapshotsTest {

    private val now = 1_700_100_000_000L
    private val hour = 3_600_000L
    private val minute = 60_000L

    @Test fun surfaceExpiryIsBoundedByMidnightAndHeartFreshness() {
        val utc = java.time.ZoneId.of("UTC")
        val noon = 12 * hour
        assertEquals(10 * minute, surfaceValidityMs(noon, null, utc))
        assertEquals(minute, surfaceValidityMs(24 * hour - minute, null, utc))
        assertEquals(minute, surfaceValidityMs(noon, noon - 29 * minute, utc))
    }

    private fun hr(startMs: Long, bpm: Long = 60L) = LocalSummaryEntity(
        kind = LocalSummaries.KIND_HEART_RATE, startMs = startMs, endMs = startMs, value = bpm
    )

    private fun snapshot(
        bpm: Int? = null,
        hrEnd: Long? = null,
        steps: Long? = null,
        distanceCm: Long? = null,
        floors: Long? = null,
        night: SleepSession? = null,
        series: List<LocalSummaryEntity> = emptyList()
    ) = HealthSnapshot(
        latestHeartRateBpm = bpm, latestHeartRateEndMs = hrEnd, stepsToday = steps,
        distanceCmToday = distanceCm, floorsToday = floors, lastNight = night,
        heartRateSeries = series, activitySeriesToday = emptyList(), sleepSeries = listOfNotNull(night?.let {
            LocalSummaryEntity(kind = LocalSummaries.KIND_SLEEP, startMs = it.startMs, endMs = it.endMs, value = 0)
        })
    )

    // ---- Staleness -------------------------------------------------------------------

    @Test
    fun missingHeartRateIsStale() {
        assertTrue(HealthSnapshots.isStale(snapshot(), now))
    }

    @Test
    fun readingExactlyThirtyMinutesOldIsStillFresh() {
        assertFalse(HealthSnapshots.isStale(snapshot(bpm = 60, hrEnd = now - 30 * minute), now))
    }

    @Test
    fun readingOneMillisecondPastThirtyMinutesIsStale() {
        assertTrue(HealthSnapshots.isStale(snapshot(bpm = 60, hrEnd = now - 30 * minute - 1), now))
    }

    // ---- Heart-rate text and visibility -----------------------------------------------

    @Test
    fun hiddenValuesShowNeutralTextEvenWhenFresh() {
        val fresh = snapshot(bpm = 72, hrEnd = now)
        assertEquals("Hidden", HealthSnapshots.heartRateText(fresh, hide = true, nowMs = now))
        assertEquals("72 bpm", HealthSnapshots.heartRateText(fresh, hide = false, nowMs = now))
    }

    @Test
    fun staleOrMissingHeartRateNeverShowsANumber() {
        val stale = snapshot(bpm = 72, hrEnd = now - 31 * minute)
        assertEquals("No recent reading", HealthSnapshots.heartRateText(stale, hide = false, nowMs = now))
        assertEquals("No recent reading", HealthSnapshots.heartRateText(snapshot(), hide = false, nowMs = now))
    }

    @Test
    fun visibilityNeedsBothNotHiddenAndLinked() {
        assertTrue(HealthSnapshots.visible(hide = false, linked = true))
        assertFalse(HealthSnapshots.visible(hide = true, linked = true))
        assertFalse(HealthSnapshots.visible(hide = false, linked = false))
        assertFalse(HealthSnapshots.visible(hide = true, linked = false))
    }

    // ---- Other metric text -------------------------------------------------------------

    @Test
    fun activityTextsAreNeutralWhenMissingOrHidden() {
        val empty = snapshot()
        assertEquals("No steps yet", HealthSnapshots.stepsText(empty, hide = false))
        assertEquals("No distance yet", HealthSnapshots.distanceText(empty, hide = false))
        assertEquals("No floors yet", HealthSnapshots.floorsText(empty, hide = false))
        val values = snapshot(steps = 1234, distanceCm = 12_345, floors = 3)
        assertEquals("1234 steps today", HealthSnapshots.stepsText(values, hide = false))
        assertEquals("123 m today", HealthSnapshots.distanceText(values, hide = false))
        assertEquals("3 floors today", HealthSnapshots.floorsText(values, hide = false))
        assertEquals("Hidden", HealthSnapshots.stepsText(values, hide = true))
    }

    @Test
    fun sleepTextUsesUnionMinutesAndHidesWhenRequested() {
        val night = SleepSession(0L, 0L, 7 * hour + 5 * minute)
        assertEquals("Detected 7h 5m", HealthSnapshots.sleepText(snapshot(night = night), hide = false))
        assertEquals("No sleep detected", HealthSnapshots.sleepText(snapshot(), hide = false))
        assertEquals("Hidden", HealthSnapshots.sleepText(snapshot(night = night), hide = true))
    }

    // ---- Overnight heart rate: half-open [start, end) ----------------------------------

    @Test
    fun overnightWindowIsHalfOpen() {
        val start = now - 8 * hour
        val end = now - hour
        val night = SleepSession(start, end, 7 * hour)
        val series = listOf(
            hr(start - 1),
            hr(start),
            hr(end - 1),
            hr(end),
        )
        val inside = HealthSnapshots.overnightHeartRate(snapshot(night = night, series = series))
        assertEquals(listOf(start, end - 1), inside.map { it.startMs })
    }

    @Test
    fun overnightExcludesGapsBetweenSleepBlocks() {
        val start = now - 8 * hour
        val snap = snapshot(night = SleepSession(start, now, 7 * hour),
            series = listOf(hr(start), hr(start + 3 * hour), hr(start + 4 * hour)))
        val span = snap.sleepSeries.single()
        val split = snap.copy(sleepSeries = listOf(span.copy(endMs = start + 3 * hour), span.copy(startMs = start + 4 * hour)))
        assertEquals(listOf(start, start + 4 * hour), HealthSnapshots.overnightHeartRate(split).map { it.startMs })
    }

    @Test
    fun noQualifyingSessionMeansNoOvernightSamples() {
        val series = listOf(hr(now - 2 * hour))
        assertTrue(HealthSnapshots.overnightHeartRate(snapshot(series = series)).isEmpty())
    }

    @Test
    fun overnightSamplesDoNotUseClockTimeFallback() {
        // A 23:00-clock-looking sample outside the detected interval is excluded.
        val night = SleepSession(now - 8 * hour, now - hour, 7 * hour)
        val outside = hr(now - 9 * hour)
        assertTrue(HealthSnapshots.overnightHeartRate(snapshot(night = night, series = listOf(outside))).isEmpty())
    }
}
