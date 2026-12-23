package com.wearos.ancsbridge.health

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.ZoneId
import kotlin.math.abs

/**
 * Pure chart logic behind HealthHubScreen: bars, overnight stats, time labels, tap and rotary
 * index selection. Synthetic epoch ms; zone is fixed to UTC so labels are deterministic.
 */
class HealthChartTest {

    private val utc: ZoneId = ZoneId.of("UTC")
    private val hour = 3_600_000L
    private val minute = 60_000L
    private val base = 1_700_000_000_000L

    private fun row(kind: Int, startMs: Long, endMs: Long = startMs, value: Long) =
        LocalSummaryEntity(kind = kind, startMs = startMs, endMs = endMs, value = value)

    private fun snap(
        heart: List<LocalSummaryEntity> = emptyList(),
        activity: List<LocalSummaryEntity> = emptyList(),
        distance: List<LocalSummaryEntity> = emptyList(),
        floors: List<LocalSummaryEntity> = emptyList(),
        sleep: List<LocalSummaryEntity> = emptyList(),
        night: SleepSession? = null,
    ) = HealthSnapshot(
        latestHeartRateBpm = null,
        latestHeartRateEndMs = null,
        stepsToday = null,
        distanceCmToday = null,
        floorsToday = null,
        lastNight = night,
        heartRateSeries = heart,
        activitySeriesToday = activity,
        sleepSeries = sleep,
        distanceSeries = distance,
        floorsSeries = floors,
    )

    private fun empty() = snap()

    // ---- Empty data -------------------------------------------------------------------

    @Test
    fun everyChartIsEmptyWithoutData() {
        for (chart in HealthChart.values()) {
            assertTrue(chart.name, chartBars(empty(), chart, utc).isEmpty())
        }
    }

    @Test
    fun overnightStatsIsNullForNoSamples() {
        assertNull(overnightStats(emptyList()))
        assertEquals("No overnight readings", overnightStatsText(null))
    }

    @Test
    fun noQualifyingNightMeansNoSleepOrOvernightBars() {
        val sleepRows = listOf(row(LocalSummaries.KIND_SLEEP, base, base + hour, 0))
        val heart = listOf(row(LocalSummaries.KIND_HEART_RATE, base + hour, value = 60))
        val s = snap(sleep = sleepRows, heart = heart, night = null)
        assertTrue(chartBars(s, HealthChart.SLEEP, utc).isEmpty())
        assertTrue(chartBars(s, HealthChart.OVERNIGHT, utc).isEmpty())
    }

    // ---- Heart rate: gaps are not filled ----------------------------------------------

    @Test
    fun heartRateBarsAreOnlyRealRowsAcrossGaps() {
        val heart = listOf(
            row(LocalSummaries.KIND_HEART_RATE, base, value = 60),
            row(LocalSummaries.KIND_HEART_RATE, base + 5 * hour, value = 62),
        )
        val bars = chartBars(snap(heart = heart), HealthChart.HEART_RATE, utc)
        assertEquals(2, bars.size)
        assertEquals(listOf(60f, 62f), bars.map { it.value })
        assertEquals("62 bpm", bars[1].valueText)
    }

    @Test
    fun heartRateKeepsOnlyNewest48Rows() {
        val heart = (0 until 60).map { row(LocalSummaries.KIND_HEART_RATE, base + it * minute, value = 50L + it) }
        val bars = chartBars(snap(heart = heart), HealthChart.HEART_RATE, utc)
        assertEquals(48, bars.size)
        assertEquals(62f, bars.first().value)
        assertEquals(109f, bars.last().value)
    }

    // ---- Overnight stats --------------------------------------------------------------

    @Test
    fun overnightStatsReportMinAverageAndCount() {
        val stats = overnightStats(listOf(60L, 62L, 64L))
        assertEquals(OvernightStats(count = 3, min = 60, average = 62), stats)
        assertEquals("Min 60 · Avg 62 · 3 samples", overnightStatsText(stats))
    }

    @Test
    fun overnightAverageRoundsHalfUp() {
        assertEquals(62, overnightStats(listOf(61L, 62L))?.average)
    }

    @Test
    fun overnightBarsUseOnlyRowsInsideTheNight() {
        val night = SleepSession(base, base + 8 * hour, 8 * hour)
        val heart = listOf(
            row(LocalSummaries.KIND_HEART_RATE, base - minute, value = 70),
            row(LocalSummaries.KIND_HEART_RATE, base + 2 * hour, value = 55),
            row(LocalSummaries.KIND_HEART_RATE, base + 8 * hour, value = 80),
        )
        val sleep = listOf(row(LocalSummaries.KIND_SLEEP, night.startMs, night.endMs, 0))
        val bars = chartBars(snap(heart = heart, night = night, sleep = sleep), HealthChart.OVERNIGHT, utc)
        assertEquals(listOf(55f), bars.map { it.value })
    }

    // ---- Sleep: separate blocks and units ----------------------------------------------

    @Test
    fun separateSleepBlocksStayAsSeparateBarsInOrder() {
        val night = SleepSession(base, base + 8 * hour, 6 * hour)
        val sleep = listOf(
            row(LocalSummaries.KIND_SLEEP, base + 3 * hour, base + 4 * hour, 0),
            row(LocalSummaries.KIND_SLEEP, base + hour, base + 2 * hour, 0),
        )
        val bars = chartBars(snap(sleep = sleep, night = night), HealthChart.SLEEP, utc)
        assertEquals(2, bars.size)
        assertEquals(listOf(base + hour, base + 3 * hour), bars.map { it.startMs })
        assertEquals(listOf(60f, 60f), bars.map { it.value })
        assertEquals("60 min asleep", bars[0].valueText)
    }

    @Test
    fun sleepRowsOutsideNightAreExcludedAndBoundaryTouchingRowsAreNot() {
        val night = SleepSession(base, base + 8 * hour, 8 * hour)
        val sleep = listOf(
            row(LocalSummaries.KIND_SLEEP, base - 3 * hour, base, 0),
            row(LocalSummaries.KIND_SLEEP, base + 8 * hour, base + 9 * hour, 0),
            row(LocalSummaries.KIND_SLEEP, base + 7 * hour, base + 9 * hour, 0),
        )
        val bars = chartBars(snap(sleep = sleep, night = night), HealthChart.SLEEP, utc)
        assertEquals(listOf(base + 7 * hour), bars.map { it.startMs })
    }

    // ---- Distance, steps, floors units ---------------------------------------------------

    @Test
    fun distanceConvertsCentimetresToMetres() {
        val distance = listOf(row(LocalSummaries.KIND_DISTANCE_CM, base, base + hour, 12_345))
        val bar = chartBars(snap(distance = distance), HealthChart.DISTANCE, utc).single()
        assertTrue("plot value near 123.45 m", abs(bar.value - 123.45f) < 0.01f)
        assertTrue("label carries whole metres 123", bar.valueText.contains("123"))
        assertTrue("label carries the m unit", bar.valueText.endsWith("m"))
    }

    @Test
    fun stepsAndFloorsUseSingularAndPluralUnits() {
        val steps = listOf(
            row(LocalSummaries.KIND_ACTIVITY, base, base + hour, 1),
            row(LocalSummaries.KIND_ACTIVITY, base + hour, base + 2 * hour, 2),
        )
        val stepBars = chartBars(snap(activity = steps), HealthChart.STEPS, utc)
        assertEquals(listOf("1 step", "2 steps"), stepBars.map { it.valueText })

        val floors = listOf(
            row(LocalSummaries.KIND_FLOORS, base, base + hour, 1),
            row(LocalSummaries.KIND_FLOORS, base + hour, base + 2 * hour, 3),
        )
        val floorBars = chartBars(snap(floors = floors), HealthChart.FLOORS, utc)
        assertEquals(listOf("1 floor", "3 floors"), floorBars.map { it.valueText })
    }

    // ---- Time labels -----------------------------------------------------------------------

    @Test
    fun instantLabelShowsSingleTime() {
        assertEquals("08:00", timeRangeLabel(8 * hour, 8 * hour + 30_000L, utc))
    }

    @Test
    fun rangeLabelUsesEnDashAndZone() {
        val start = 23 * hour + 10 * minute
        val end = 23 * hour + 40 * minute
        assertEquals("23:10\u201323:40", timeRangeLabel(start, end, utc))
    }

    @Test
    fun rangeLabelUsesDeviceZoneNotUtcWhenProvided() {
        val tokyo = ZoneId.of("Asia/Tokyo")
        assertEquals("09:00", timeRangeLabel(0L, 0L, tokyo))
    }

    // ---- Index selection, clamping, tap and rotary -----------------------------------

    @Test
    fun selectedIndexDefaultsToLastBarAndClamps() {
        assertEquals(-1, selectedIndex(0, 0))
        assertEquals(4, selectedIndex(-1, 5))
        assertEquals(4, selectedIndex(-7, 5))
        assertEquals(4, selectedIndex(99, 5))
        assertEquals(2, selectedIndex(2, 5))
    }

    @Test
    fun rotaryStepsClampAtEachEnd() {
        assertEquals(4, stepIndex(-1, 5, 1))
        assertEquals(3, stepIndex(-1, 5, -1))
        assertEquals(0, stepIndex(0, 5, -1))
        assertEquals(4, stepIndex(4, 5, 1))
        assertEquals(-1, stepIndex(0, 0, 1))
    }

    @Test
    fun rotaryDirectionFromScrollSign() {
        assertEquals(1, rotaryDelta(12f))
        assertEquals(-1, rotaryDelta(-0.5f))
        assertEquals(0, rotaryDelta(0f))
    }

    @Test
    fun tapMapsToBarsAndClampsOutsideWidth() {
        val width = 200f
        assertEquals(0, chartIndexAt(0f, width, 4))
        assertEquals(2, chartIndexAt(100f, width, 4))
        assertEquals(3, chartIndexAt(200f, width, 4))
        assertEquals(0, chartIndexAt(-30f, width, 4))
        assertEquals(3, chartIndexAt(999f, width, 4))
    }

    @Test
    fun tapWithoutBarsOrWidthIsSafe() {
        assertEquals(-1, chartIndexAt(10f, 200f, 0))
        assertEquals(0, chartIndexAt(10f, 0f, 4))
    }
}
