package com.wearos.ancsbridge.health

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Assert.assertThrows
import org.junit.Test

/**
 * Fixture-driven HELLO / CAPS / CAPS_REPLY codec checks. Expectations come from
 * docs/health/fixtures/wire-v2.json (shared with HealthCapsFixturesTests.swift),
 * not from the production encoder.
 *
 * Contract: CAPS = 0x0B, CAPS_REPLY = 0x0C, exactly 11 bytes:
 * [cmd][u16 LE version][u32 LE recordCaps][u32 LE featureCaps].
 */
class HealthCapsFixtureTest {

    private val vectors = WireFixtures.load()

    @Test
    fun fixtureFileCoversEveryKind() {
        val kinds = vectors.map { it.kind }.toSet()
        assertTrue("missing hello vectors", "hello" in kinds)
        assertTrue("missing caps vectors", "caps" in kinds)
        assertTrue("missing capsReply vectors", "capsReply" in kinds)
        assertTrue("missing invalid vectors", vectors.any { !it.valid })
    }

    @Test
    fun validVectorsDecodeToDocumentedFields() {
        for (v in vectors.filter { it.valid }) {
            val msg = HealthTlv.decodeControl(WireFixtures.hexToBytes(v.hex))
            val j = v.json
            when (v.kind) {
                "hello" -> assertEquals(
                    v.name,
                    HealthTlv.ControlMessage.Hello(
                        installNonce = j.getLong("installNonce"),
                        typeBitmap = j.getInt("typeBitmap"),
                        cursorRecordId = j.getLong("cursorRecordId")
                    ),
                    msg
                )
                "caps" -> assertEquals(
                    v.name,
                    HealthTlv.ControlMessage.Caps(j.getInt("version"), j.getLong("recordCaps"), j.getLong("featureCaps")),
                    msg
                )
                "capsReply" -> assertEquals(
                    v.name,
                    HealthTlv.ControlMessage.CapsReply(j.getInt("version"), j.getLong("recordCaps"), j.getLong("featureCaps")),
                    msg
                )
                else -> fail("unknown kind ${v.kind} in ${v.name}")
            }
        }
    }

    @Test
    fun validVectorsReencodeByteForByte() {
        for (v in vectors.filter { it.valid }) {
            val j = v.json
            val expected = WireFixtures.hexToBytes(v.hex)
            val encoded = when (v.kind) {
                "hello" -> HealthTlv.hello(
                    installNonce = j.getLong("installNonce"),
                    cursorRecordId = j.getLong("cursorRecordId"),
                    typeBitmap = j.getInt("typeBitmap")
                )
                "caps" -> HealthTlv.caps(j.getInt("version"), j.getLong("recordCaps"), j.getLong("featureCaps"))
                "capsReply" -> HealthTlv.capsReply(j.getInt("version"), j.getLong("recordCaps"), j.getLong("featureCaps"))
                else -> error("unknown kind ${v.kind}")
            }
            assertArrayEquals(v.name, expected, encoded)
        }
    }

    @Test
    fun invalidVectorsAreRejected() {
        for (v in vectors.filter { !it.valid }) {
            assertThrows(v.name, HealthTlv.CodecException::class.java) {
                HealthTlv.decodeControl(WireFixtures.hexToBytes(v.hex))
            }
        }
    }

    // ---- Independent golden bytes (derived from the contract, not the encoder) --

    @Test
    fun capsGoldenBytesAreElevenLittleEndian() {
        // version 2 -> 02 00; recordCaps 0x3F7 -> F7 03 00 00; featureCaps 0 -> 00 00 00 00
        val expected = byteArrayOf(0x0B, 0x02, 0x00, 0xF7.toByte(), 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00)
        assertEquals(11, expected.size)
        assertArrayEquals(expected, HealthTlv.caps(2, 0x3F7L, 0L))
    }

    @Test
    fun capsReplyGoldenBytesAreElevenLittleEndian() {
        val expected = byteArrayOf(0x0C, 0x02, 0x00, 0xF7.toByte(), 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00)
        assertArrayEquals(expected, HealthTlv.capsReply(2, 0x3F7L, 0L))
    }

    @Test
    fun watchOfferMatchesFixtureOfferAndTwoOneOfferOmitsTagEleven() {
        val offer22 = vectors.single { it.name == "2.2 watch offers detected sleep" }
        val offer21 = vectors.single { it.name == "2.1 watch offer" }
        assertEquals(offer22.json.getLong("recordCaps"), HealthTlv.CAPS_RECORD_CAPS)
        assertEquals(0x400L, offer22.json.getLong("recordCaps") and 0x400L)
        assertEquals(0L, offer21.json.getLong("recordCaps") and 0x400L)
    }


    @Test
    fun capsRejectsWrongLengths() {
        val full = byteArrayOf(0x0B, 0x02, 0x00, 0xF7.toByte(), 0x03, 0, 0, 0, 0, 0, 0)
        assertThrows(HealthTlv.CodecException::class.java) { HealthTlv.decodeControl(full.copyOf(10)) }
        assertThrows(HealthTlv.CodecException::class.java) { HealthTlv.decodeControl(full + 0) }
        assertEquals(HealthTlv.ControlMessage.Caps(2, 0x3F7L, 0L), HealthTlv.decodeControl(full))
    }
}
