package com.wearos.ancsbridge.health

import org.json.JSONArray
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test
import java.io.File

/**
 * DETECTED_SLEEP (tag 11) encoding against the shared B6 fixture, encoder behaviour on invalid
 * input, and mapper round trips. Paired with ios-app HealthSleepTests.swift.
 */
class HealthDetectedSleepCodecTest {

    private val start = 1_700_000_000_000L
    private val end = 1_700_028_800_000L

    private fun fixtureHex(name: String): String {
        val array = JSONArray(File(WireFixtures.repoRoot(), "docs/health/fixtures/records-v2.json").readText())
        return (0 until array.length()).map { array.getJSONObject(it) }.single { it.getString("name") == name }.getString("hex")
    }

    private fun entity(id: Long, startMs: Long = start, endMs: Long = end) = HealthRecordEntity(
        recordId = id, type = HealthTlv.TYPE_DETECTED_SLEEP, startEpochMs = startMs, endEpochMs = endMs, value = null
    )

    // ---- Encoding against the shared fixture ----------------------------------------

    @Test
    fun encodedRecordMatchesValidSharedFixtureBatch() {
        val batch = byteArrayOf(1) + HealthTlv.encodeRecord(HealthTlv.DetectedSleep(42L, start, end, 1))
        assertArrayEquals(WireFixtures.hexToBytes(fixtureHex("detected sleep")), batch)
    }

    @Test
    fun encodedRecordDecodesToSameValue() {
        val record = HealthTlv.DetectedSleep(42L, start, end, 1)
        val batch = byteArrayOf(1) + HealthTlv.encodeRecord(record)
        assertEquals(listOf<HealthTlv.WireRecord>(record), HealthTlv.decodeBatch(batch))
    }

    @Test
    fun encoderRejectsInvalidRecordsBeforeTransfer() {
        val day = 24L * 3_600_000L
        val invalid = listOf(
            HealthTlv.DetectedSleep(0L, start, end, 1),
            HealthTlv.DetectedSleep(Long.MAX_VALUE, start, end, 1),
            HealthTlv.DetectedSleep(1L, end, start, 1),
            HealthTlv.DetectedSleep(1L, start, start, 1),
            HealthTlv.DetectedSleep(1L, start, start + day + 1, 1),
            HealthTlv.DetectedSleep(1L, start, end, 2),
        )
        for (record in invalid) {
            assertThrows(record.toString(), IllegalArgumentException::class.java) {
                HealthTlv.encodeRecord(record)
            }
        }
    }

    // ---- Mapper ---------------------------------------------------------------------------

    @Test
    fun mapperRoundTripsValidRowThroughBatch() {
        val wire = HealthRecordMapper.toWire(entity(42L))
        assertEquals(HealthTlv.DetectedSleep(42L, start, end, HealthTlv.SOURCE_HEALTH_SERVICES), wire)
        val batches = HealthTlv.buildBatches(listOf(wire), maxBatchBytes = 509)
        assertEquals(listOf(wire), HealthTlv.decodeBatch(batches.single()))
    }

    @Test
    fun mapperRejectsInvalidRowsSoTransferDefersThem() {
        val day = 24L * 3_600_000L
        val invalid = listOf(
            entity(0L),
            entity(1L, startMs = 0L),
            entity(1L, startMs = end, endMs = start),
            entity(1L, startMs = start, endMs = start),
            entity(1L, startMs = start, endMs = start + day + 1),
        )
        for (row in invalid) {
            assertThrows(IllegalArgumentException::class.java) { HealthRecordMapper.toWire(row) }
        }
    }

    @Test
    fun localSummaryMapsValidDetectedSleepToSleepKind() {
        val summary = LocalSummaries.from(entity(42L))
        assertEquals(LocalSummaries.KIND_SLEEP, summary?.kind)
        assertEquals(start, summary?.startMs)
        assertEquals(end, summary?.endMs)
    }
}
