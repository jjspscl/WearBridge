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
}
