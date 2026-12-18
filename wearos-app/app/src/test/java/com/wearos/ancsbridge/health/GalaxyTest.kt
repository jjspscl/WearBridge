package com.wearos.ancsbridge.health

import org.junit.Assert.*
import org.junit.Test
import kotlinx.coroutines.test.runTest

class GalaxyTest {
    @Test fun failedImportCommitDoesNotHideOtherSessions() = runTest {
        val seen = mutableSetOf<String>()
        val events = mutableListOf<String>()
        importSessions(listOf("first", "failed", "last"), { it }, seen,
            build = { listOf(HealthRecordMapper.steps(3, 100, 200)) },
            commit = { _, id ->
                if (id == "failed") error("synthetic transaction failure")
                events += id
            }, signal = { events += "wake" })
        assertEquals(setOf("first", "last"), seen)
        assertEquals(listOf("first", "wake", "last", "wake"), events)
    }

    @Test fun workoutArraysRoundTripThroughRoomMetadataAndWire() {
        val samples = listOf(HealthTlv.HrSample(100, 72), HealthTlv.HrSample(200, 73))
        val points = listOf(HealthTlv.GpsPoint(100, 200, 3.5f, 300))
        val rows = listOf(HealthRecordMapper.workoutHrStream(samples).copy(recordId = 8),
            HealthRecordMapper.workoutGps(points).copy(recordId = 9))
        val bytes = HealthTlv.encodeBatch(rows.map(HealthRecordMapper::toWire))
        assertEquals(listOf(HealthTlv.WorkoutHrStream(8, samples), HealthTlv.WorkoutGps(9, points)),
            HealthTlv.decodeBatch(bytes))
    }

    @Test fun legacyTotalEnergyIsNeverRelabelledAsActive() {
        val active = HealthRecordMapper.workoutHeader(2, 10, 20, 1, 355, 80, 0, 0, 0, 0)
        val legacy = active.copy(metaJson = active.metaJson!!.replace("active_calories_tenths", "calories_tenths"))
        assertEquals(355, (HealthRecordMapper.toWire(active) as HealthTlv.WorkoutHeader).caloriesTenths)
        assertEquals(0, (HealthRecordMapper.toWire(legacy) as HealthTlv.WorkoutHeader).caloriesTenths)
    }

    @Test fun sameDayRestartDoesNotReplayCorrectionsOrCreditDowntime() {
        val first = DailyCounter().apply { update(20.0, 1, 1) }
        val restarted = DailyCounter().apply { restore(first.snapshot()!!) }
        assertNull(restarted.update(500.0, 1, 1))
        assertNull(restarted.update(14.0, 2, 1))
        assertNull(restarted.update(20.0, 3, 1))
        assertEquals(1L, restarted.update(21.0, 4, 1)?.count)
        restarted.restore(restarted.snapshot()!!)
        assertNull(restarted.update(50.0, 5, 1))
        assertEquals(2L, restarted.update(52.0, 6, 1)?.count)
    }

    @Test fun restoredBucketEmitsOnce() {
        val original = StepsBucket(300_000).apply { add(20, 100, 200) }
        val restored = StepsBucket(300_000).apply { restore(original.snapshot()!!) }
        restored.add(4, 200, 300)
        assertTrue(restored.isDue(300_100))
        assertEquals(StepsBucket.Entry(24, 100, 300), restored.drain())
        assertNull(restored.snapshot())
    }

    @Test fun cumulativeReadings() {
        val c = DailyCounter()
        assertNull(c.update(15.0, 10, 1))
        assertNull(c.update(15.0, 11, 1))
        assertNull(c.update(50.0, 8, 1))
        assertEquals(DailyCounter.Delta(5, 11, 12), c.update(20.0, 12, 1))
        assertNull(c.update(13.0, 13, 1))
        assertNull(c.update(20.0, 14, 1))
        assertNull(c.update(0.0, 15, 2))
        assertEquals(1L, c.update(1.2, 16, 2)?.count)
    }
    @Test fun swiftFixtures() {
        for (r in listOf(HealthTlv.Floors(7, 8500, 100, 200), HealthTlv.DistanceCm(7, 8500, 100, 200))) {
            val bytes = HealthTlv.encodeRecord(r)
            assertEquals(31, bytes.size)
            assertEquals(r, HealthTlv.decodeBatch(byteArrayOf(1) + bytes).single())
        }
    }
}
