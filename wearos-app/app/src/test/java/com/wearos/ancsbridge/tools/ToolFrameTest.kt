package com.wearos.ancsbridge.tools

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.fail
import org.junit.Test

/**
 * Companion tools v1 (B7) frame codec. Fixtures are the byte vectors from
 * docs/companion-protocol.md and must match ToolFrameTests.swift exactly.
 */
class ToolFrameTest {

    private fun hex(s: String): ByteArray =
        s.split(" ").filter { it.isNotEmpty() }.map { it.toInt(16).toByte() }.toByteArray()

    private fun assertRejectsEncode(frame: ToolFrame) {
        try {
            frame.encode()
            fail("expected encode to reject op=${frame.op} id=${frame.id}")
        } catch (expected: IllegalArgumentException) {
            // expected
        }
    }

    // MARK: shared fixtures

    @Test
    fun `documented capture fixture encodes to the shared bytes`() {
        val frame = ToolFrame(4, 0x12345678L, byteArrayOf(3, 3))

        assertArrayEquals(hex("01 04 78 56 34 12 03 03"), frame.encode())
    }

    @Test
    fun `documented completed result fixture encodes to the shared bytes`() {
        val frame = ToolFrame(3, 0x12345678L, byteArrayOf(0))

        assertArrayEquals(hex("01 03 78 56 34 12 00"), frame.encode())
    }

    @Test
    fun `documented capture fixture decodes to the same fields`() {
        val decoded = ToolFrame.decode(hex("01 04 78 56 34 12 03 03"))

        assertNotNull(decoded)
        assertEquals(4, decoded!!.op)
        assertEquals(0x12345678L, decoded.id)
        assertArrayEquals(byteArrayOf(3, 3), decoded.payload)
    }

    @Test
    fun `state mask fixture uses little endian id`() {
        // mask 1 trusted | 4 camera ready = 5, ID 0x00000001
        assertArrayEquals(hex("01 02 01 00 00 00 05"), ToolFrame(2, 1L, byteArrayOf(5)).encode())
    }

    @Test
    fun `maximum contact frame is 20 bytes and round trips`() {
        val chunk = "Synth 00001!".toByteArray(Charsets.UTF_8) // 12 bytes of synthetic data
        val payload = byteArrayOf(0, 1) + chunk
        val encoded = ToolFrame(9, 1L, payload).encode()

        assertEquals(20, encoded.size)
        val decoded = ToolFrame.decode(encoded)
        assertNotNull(decoded)
        assertEquals(9, decoded!!.op)
        assertArrayEquals(payload, decoded.payload)
    }

    @Test
    fun `id 0xffffffff round trips through unsigned decode`() {
        val encoded = ToolFrame(1, 0xffff_ffffL).encode()

        assertArrayEquals(hex("01 01 ff ff ff ff"), encoded)
        assertEquals(0xffff_ffffL, ToolFrame.decode(encoded)!!.id)
    }

    @Test
    fun `every legal opcode round trips`() {
        val legal = listOf(
            ToolFrame(1, 1L),
            ToolFrame(2, 2L, byteArrayOf(31)),
            ToolFrame(3, 3L, byteArrayOf(4)),
            ToolFrame(4, 4L, byteArrayOf(10, 3)),
            ToolFrame(5, 5L),
            ToolFrame(6, 6L),
            ToolFrame(7, 7L),
            ToolFrame(8, 8L),
            ToolFrame(9, 9L, byteArrayOf(0, 1, 0x41)),
            ToolFrame(10, 10L)
        )
        for (frame in legal) {
            val decoded = ToolFrame.decode(frame.encode())
            assertNotNull("op ${frame.op}", decoded)
            assertEquals(frame.op, decoded!!.op)
            assertEquals(frame.id, decoded.id)
            assertArrayEquals(frame.payload, decoded.payload)
        }
    }

    @Test
    fun `valid boundary payloads decode`() {
        assertNotNull(ToolFrame.decode(hex("01 02 01 00 00 00 00")))
        assertNotNull(ToolFrame.decode(hex("01 02 01 00 00 00 1f")))
        assertNotNull(ToolFrame.decode(hex("01 03 01 00 00 00 04")))
        assertNotNull(ToolFrame.decode(hex("01 04 01 00 00 00 00 01")))
        assertNotNull(ToolFrame.decode(hex("01 04 01 00 00 00 0a 03")))
        assertNotNull(ToolFrame.decode(hex("01 09 01 00 00 00 00 01 41")))
        assertNotNull(ToolFrame.decode(hex("01 09 01 00 00 00 0f 10 41")))
    }

    // MARK: invalid decode inputs (each must return null)

    @Test
    fun `short and oversize lengths are rejected`() {
        assertNull(ToolFrame.decode(ByteArray(0)))
        assertNull(ToolFrame.decode(hex("01 01 01 00 00")))
        assertNull(ToolFrame.decode(ByteArray(21) { if (it == 0) 1 else 0 }))
    }

    @Test
    fun `wrong version is rejected`() {
        assertNull(ToolFrame.decode(hex("02 01 01 00 00 00")))
        assertNull(ToolFrame.decode(hex("00 01 01 00 00 00")))
    }

    @Test
    fun `zero request id is rejected`() {
        assertNull(ToolFrame.decode(hex("01 01 00 00 00 00")))
    }

    @Test
    fun `unknown and negative opcodes are rejected`() {
        assertNull(ToolFrame.decode(hex("01 00 01 00 00 00")))
        assertNull(ToolFrame.decode(hex("01 0b 01 00 00 00")))
        assertNull(ToolFrame.decode(hex("01 80 01 00 00 00")))
        assertNull(ToolFrame.decode(hex("01 ff 01 00 00 00")))
    }

    @Test
    fun `empty-payload opcodes reject payloads`() {
        assertNull(ToolFrame.decode(hex("01 01 01 00 00 00 00")))
        assertNull(ToolFrame.decode(hex("01 05 01 00 00 00 00")))
        assertNull(ToolFrame.decode(hex("01 06 01 00 00 00 00")))
        assertNull(ToolFrame.decode(hex("01 0a 01 00 00 00 00")))
    }

    @Test
    fun `state mask above 31 and wrong size are rejected`() {
        assertNull(ToolFrame.decode(hex("01 02 01 00 00 00")))
        assertNull(ToolFrame.decode(hex("01 02 01 00 00 00 20")))
        assertNull(ToolFrame.decode(hex("01 02 01 00 00 00 00 00")))
    }

    @Test
    fun `result status above 4 and wrong size are rejected`() {
        assertNull(ToolFrame.decode(hex("01 03 01 00 00 00")))
        assertNull(ToolFrame.decode(hex("01 03 01 00 00 00 05")))
    }

    @Test
    fun `capture delay and count outside the enum are rejected`() {
        assertNull(ToolFrame.decode(hex("01 04 01 00 00 00 05 01")))
        assertNull(ToolFrame.decode(hex("01 04 01 00 00 00 03 02")))
        assertNull(ToolFrame.decode(hex("01 04 01 00 00 00 03")))
        assertNull(ToolFrame.decode(hex("01 04 01 00 00 00 03 03 00")))
    }

    @Test
    fun `contact index and total bounds are enforced`() {
        assertNull(ToolFrame.decode(hex("01 09 01 00 00 00 00 01"))) // no chunk bytes
        assertNull(ToolFrame.decode(hex("01 09 01 00 00 00 01 01 41"))) // index == total
        assertNull(ToolFrame.decode(hex("01 09 01 00 00 00 00 00 41"))) // total 0
        assertNull(ToolFrame.decode(hex("01 09 01 00 00 00 00 11 41"))) // total 17
    }

    @Test
    fun `contact payload above 12 data bytes is rejected`() {
        // 6 header + 2 index/total + 13 data = 21 bytes, over the frame limit
        val bytes = hex("01 09 01 00 00 00 00 01") + ByteArray(13) { 0x41 }

        assertNull(ToolFrame.decode(bytes))
    }

    // MARK: invalid encode inputs

    @Test
    fun `encode rejects invalid frames`() {
        assertRejectsEncode(ToolFrame(1, 0L))
        assertRejectsEncode(ToolFrame(1, 0x1_0000_0000L))
        assertRejectsEncode(ToolFrame(11, 1L))
        assertRejectsEncode(ToolFrame(1, 1L, byteArrayOf(0)))
        assertRejectsEncode(ToolFrame(2, 1L, byteArrayOf(32)))
        assertRejectsEncode(ToolFrame(3, 1L, byteArrayOf(5)))
        assertRejectsEncode(ToolFrame(4, 1L, byteArrayOf(0, 2)))
        assertRejectsEncode(ToolFrame(4, 1L, byteArrayOf(5, 1)))
        assertRejectsEncode(ToolFrame(9, 1L, byteArrayOf(1, 1, 0x41)))
        assertRejectsEncode(ToolFrame(9, 1L, byteArrayOf(0, 1) + ByteArray(13)))
    }

    // MARK: camera extension ops 16..21 (decimal). B7 v1 layout unchanged.

    @Test
    fun `camera extension fixtures encode to the shared bytes`() {
        assertArrayEquals(hex("01 10 01 00 00 00 1f 05 05"), ToolFrame(16, 1L, byteArrayOf(31, 5, 5)).encode())
        assertArrayEquals(hex("01 11 07 00 00 00 0a"), ToolFrame(17, 7L, byteArrayOf(10)).encode())
        assertArrayEquals(hex("01 12 02 00 00 00 03"), ToolFrame(18, 2L, byteArrayOf(3)).encode())
        assertArrayEquals(hex("01 13 03 00 00 00 01"), ToolFrame(19, 3L, byteArrayOf(1)).encode())
        assertArrayEquals(hex("01 14 04 00 00 00"), ToolFrame(20, 4L).encode())
        assertArrayEquals(hex("01 15 05 00 00 00"), ToolFrame(21, 5L).encode())
    }

    @Test
    fun `camera extension fixtures decode to the same fields`() {
        val decoded = ToolFrame.decode(hex("01 10 01 00 00 00 1f 05 05"))

        assertNotNull(decoded)
        assertEquals(16, decoded!!.op)
        assertEquals(1L, decoded.id)
        assertArrayEquals(byteArrayOf(31, 5, 5), decoded.payload)
    }

    @Test
    fun `camera extension boundary payloads decode`() {
        assertNotNull(ToolFrame.decode(hex("01 10 01 00 00 00 00 01 01")))
        assertNotNull(ToolFrame.decode(hex("01 10 01 00 00 00 1f 05 01")))
        assertNotNull(ToolFrame.decode(hex("01 11 01 00 00 00 00")))
        assertNotNull(ToolFrame.decode(hex("01 11 01 00 00 00 0a")))
        assertNotNull(ToolFrame.decode(hex("01 12 01 00 00 00 01")))
        assertNotNull(ToolFrame.decode(hex("01 12 01 00 00 00 05")))
        assertNotNull(ToolFrame.decode(hex("01 13 01 00 00 00 00")))
        assertNotNull(ToolFrame.decode(hex("01 13 01 00 00 00 01")))
        assertNotNull(ToolFrame.decode(hex("01 14 01 00 00 00")))
        assertNotNull(ToolFrame.decode(hex("01 15 01 00 00 00")))
    }

    @Test
    fun `camera state outside flags, zoom bounds or size is rejected`() {
        assertNull(ToolFrame.decode(hex("01 10 01 00 00 00 20 05 05"))) // flags > 31
        assertNull(ToolFrame.decode(hex("01 10 01 00 00 00 00 00 00"))) // maxZoom 0
        assertNull(ToolFrame.decode(hex("01 10 01 00 00 00 00 06 01"))) // maxZoom 6
        assertNull(ToolFrame.decode(hex("01 10 01 00 00 00 00 05 00"))) // zoom 0
        assertNull(ToolFrame.decode(hex("01 10 01 00 00 00 00 03 04"))) // zoom > maxZoom
        assertNull(ToolFrame.decode(hex("01 10 01 00 00 00 00 05"))) // short
        assertNull(ToolFrame.decode(hex("01 10 01 00 00 00 00 05 05 00"))) // long
    }

    @Test
    fun `countdown zoom flash and video ops reject invalid payloads`() {
        assertNull(ToolFrame.decode(hex("01 11 01 00 00 00 0b"))) // countdown 11
        assertNull(ToolFrame.decode(hex("01 11 01 00 00 00 ff")))
        assertNull(ToolFrame.decode(hex("01 11 01 00 00 00"))) // empty
        assertNull(ToolFrame.decode(hex("01 11 01 00 00 00 0a 0a")))
        assertNull(ToolFrame.decode(hex("01 12 01 00 00 00 00"))) // zoom 0
        assertNull(ToolFrame.decode(hex("01 12 01 00 00 00 06"))) // zoom 6
        assertNull(ToolFrame.decode(hex("01 12 01 00 00 00"))) // empty
        assertNull(ToolFrame.decode(hex("01 12 01 00 00 00 01 01")))
        assertNull(ToolFrame.decode(hex("01 13 01 00 00 00 02"))) // flash 2
        assertNull(ToolFrame.decode(hex("01 13 01 00 00 00"))) // empty
        assertNull(ToolFrame.decode(hex("01 14 01 00 00 00 00"))) // video start takes no payload
        assertNull(ToolFrame.decode(hex("01 15 01 00 00 00 00"))) // video stop takes no payload
    }

    @Test
    fun `opcodes outside 1 to 10 and 16 to 21 are rejected`() {
        assertNull(ToolFrame.decode(hex("01 0f 01 00 00 00")))
        assertNull(ToolFrame.decode(hex("01 16 01 00 00 00")))
        assertRejectsEncode(ToolFrame(15, 1L))
        assertRejectsEncode(ToolFrame(22, 1L))
    }

    @Test
    fun `encode rejects invalid camera extension frames`() {
        assertRejectsEncode(ToolFrame(16, 1L, byteArrayOf(32, 5, 5)))
        assertRejectsEncode(ToolFrame(16, 1L, byteArrayOf(0, 0, 0)))
        assertRejectsEncode(ToolFrame(16, 1L, byteArrayOf(0, 6, 1)))
        assertRejectsEncode(ToolFrame(16, 1L, byteArrayOf(0, 5, 6)))
        assertRejectsEncode(ToolFrame(16, 1L, byteArrayOf(0, 3, 4)))
        assertRejectsEncode(ToolFrame(16, 1L, byteArrayOf(0, 5)))
        assertRejectsEncode(ToolFrame(17, 1L, byteArrayOf(11)))
        assertRejectsEncode(ToolFrame(17, 1L))
        assertRejectsEncode(ToolFrame(18, 1L, byteArrayOf(0)))
        assertRejectsEncode(ToolFrame(18, 1L, byteArrayOf(6)))
        assertRejectsEncode(ToolFrame(19, 1L, byteArrayOf(2)))
        assertRejectsEncode(ToolFrame(20, 1L, byteArrayOf(0)))
        assertRejectsEncode(ToolFrame(21, 1L, byteArrayOf(0)))
    }
}
