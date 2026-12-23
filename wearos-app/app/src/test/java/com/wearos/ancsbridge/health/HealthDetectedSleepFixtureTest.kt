package com.wearos.ancsbridge.health

import org.json.JSONArray
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test
import java.io.File

/**
 * Tag 11 (DETECTED_SLEEP) B6 fixtures from docs/health/fixtures/records-v2.json.
 * Paired with ios-app/AncsBridgeTests/HealthSleepTests.swift (same vectors).
 *
 * Wire: [u8 11][u16 25][u64 id][u64 start_ms][u64 end_ms][u8 source], source 1 only.
 * Expectations come from docs/health/health-ble-protocol.md, not from the decoder.
 */
class HealthDetectedSleepFixtureTest {

    private data class Vector(val name: String, val valid: Boolean, val hex: String)

    private fun vectors(): List<Vector> {
        val array = JSONArray(File(WireFixtures.repoRoot(), "docs/health/fixtures/records-v2.json").readText())
        return (0 until array.length()).map { i ->
            val o = array.getJSONObject(i)
            Vector(o.getString("name"), o.getBoolean("valid"), o.getString("hex"))
        }
    }

    private fun vector(name: String) = vectors().single { it.name == name }

    private fun le64(v: Long) = ByteArray(8) { ((v ushr (8 * it)) and 0xFF).toByte() }

    /** Independent builder: one-record batch with tag 11 and the 25-byte payload. */
    private fun detectedSleepBatch(id: Long, startMs: Long, endMs: Long, source: Int): ByteArray =
        byteArrayOf(1, 11, 25, 0) + le64(id) + le64(startMs) + le64(endMs) + byteArrayOf(source.toByte())

    @Test
    fun validVectorMatchesDocumentedBytesAndDecodes() {
        val v = vector("detected sleep")
        assertEquals(true, v.valid)
        val bytes = WireFixtures.hexToBytes(v.hex)
        assertArrayEquals(detectedSleepBatch(42L, 1_700_000_000_000L, 1_700_028_800_000L, 1), bytes)
        val decoded = HealthTlv.decodeBatch(bytes)
        assertEquals(1, decoded.size)
        assertEquals(42L, decoded.single().recordId)
        assertEquals(11, decoded.single().type)
    }

    @Test
    fun invalidVectorsAreRejected() {
        for (v in vectors().filter { !it.valid }) {
            assertThrows(v.name, HealthTlv.CodecException::class.java) {
                HealthTlv.decodeBatch(WireFixtures.hexToBytes(v.hex))
            }
        }
    }

    @Test
    fun rejectsContractViolationsInWellFormedRecords() {
        val day = 24L * 3_600_000L
        val base = 1_700_000_000_000L
        val cases = listOf(
            "zero id" to detectedSleepBatch(0L, base, base + 1, 1),
            "negative id" to detectedSleepBatch(-1L, base, base + 1, 1),
            "equal start end" to detectedSleepBatch(1L, base, base, 1),
            "reversed" to detectedSleepBatch(1L, base + 1, base, 1),
            "duration over 24 h" to detectedSleepBatch(1L, base, base + day + 1, 1),
            "negative start" to detectedSleepBatch(1L, -1L, base, 1),
            "sign bit end" to detectedSleepBatch(1L, base, Long.MIN_VALUE, 1),
            "source 0" to detectedSleepBatch(1L, base, base + 1, 0),
            "source 2" to detectedSleepBatch(1L, base, base + 1, 2),
        )
        for ((name, bytes) in cases) {
            assertThrows(name, HealthTlv.CodecException::class.java) { HealthTlv.decodeBatch(bytes) }
        }
    }

    @Test
    fun acceptsExactlyTwentyFourHoursFromSourceOne() {
        val base = 1_700_000_000_000L
        assertEquals(1, HealthTlv.decodeBatch(detectedSleepBatch(1L, base, base + 24L * 3_600_000L, 1)).size)
    }
}
