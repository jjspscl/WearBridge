package com.wearos.ancsbridge.ui

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CallReplyPolicyTest {

    @Test
    fun `normalize trims surrounding whitespace`() {
        assertEquals("Synthetic reply", CallReplyPolicy.normalize("  Synthetic reply \t"))
    }

    @Test
    fun `normalize rejects empty and blank input`() {
        assertNull(CallReplyPolicy.normalize(""))
        assertNull(CallReplyPolicy.normalize("   "))
    }

    @Test
    fun `normalize rejects pipe, line breaks and control characters`() {
        assertNull(CallReplyPolicy.normalize("a|b"))
        assertNull(CallReplyPolicy.normalize("a\nb"))
        assertNull(CallReplyPolicy.normalize("a\rb"))
        assertNull(CallReplyPolicy.normalize("a\tb"))
        assertNull(CallReplyPolicy.normalize("a\u2028b"))
        assertNull(CallReplyPolicy.normalize("a\u2029b"))
        assertNull(CallReplyPolicy.normalize("a\u0007b"))
        assertNull(CallReplyPolicy.normalize("a\u0000b"))
    }

    @Test
    fun `normalize allows exactly 80 utf-8 bytes`() {
        val ascii80 = "a".repeat(80)
        assertEquals(ascii80, CallReplyPolicy.normalize(ascii80))
        assertNull(CallReplyPolicy.normalize("a".repeat(81)))
    }

    @Test
    fun `normalize counts multi-byte characters as utf-8 bytes`() {
        // 'é' is 2 bytes in UTF-8
        assertEquals("é".repeat(40), CallReplyPolicy.normalize("é".repeat(40)))
        assertNull(CallReplyPolicy.normalize("é".repeat(41)))
        // emoji is 4 bytes in UTF-8
        assertEquals("😀".repeat(20), CallReplyPolicy.normalize("😀".repeat(20)))
        assertNull(CallReplyPolicy.normalize("😀".repeat(21)))
    }

    @Test
    fun `byte limit applies after trimming`() {
        val padded = "  " + "a".repeat(78) + "  "
        assertEquals("a".repeat(78), CallReplyPolicy.normalize(padded))
    }

    @Test
    fun `canAdd allows a new reply while under the limit`() {
        val existing = listOf("Synthetic one", "Synthetic two")
        assertTrue(CallReplyPolicy.canAdd(existing, "Synthetic three"))
        assertTrue(CallReplyPolicy.canAdd(emptyList(), "Synthetic only"))
    }

    @Test
    fun `canAdd allows the eighth reply but not a ninth`() {
        val seven = (1..7).map { "Synthetic $it" }
        assertTrue(CallReplyPolicy.canAdd(seven, "Synthetic 8"))

        val eight = (1..8).map { "Synthetic $it" }
        assertFalse(CallReplyPolicy.canAdd(eight, "Synthetic 9"))
        assertEquals(8, CallReplyPolicy.MAX_REPLIES)
    }

    @Test
    fun `canAdd rejects duplicates, including after trimming`() {
        val existing = listOf("Synthetic one")
        assertFalse(CallReplyPolicy.canAdd(existing, "Synthetic one"))
        assertFalse(CallReplyPolicy.canAdd(existing, "  Synthetic one  "))
    }

    @Test
    fun `canAdd rejects invalid input`() {
        assertFalse(CallReplyPolicy.canAdd(emptyList(), ""))
        assertFalse(CallReplyPolicy.canAdd(emptyList(), "a|b"))
        assertFalse(CallReplyPolicy.canAdd(emptyList(), "a".repeat(81)))
    }
}
