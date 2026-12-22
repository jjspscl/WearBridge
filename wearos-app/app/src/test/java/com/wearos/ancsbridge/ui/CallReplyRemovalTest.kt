package com.wearos.ancsbridge.ui

import org.junit.Assert.assertEquals
import org.junit.Test

/** Synthetic reply lists only. Removing an entry never touches other entries' order. */
class CallReplyRemovalTest {

    private val replies = listOf("Synthetic one", "Synthetic two", "Synthetic three")

    @Test
    fun `removing a middle reply keeps the order of the rest`() {
        assertEquals(
            listOf("Synthetic one", "Synthetic three"),
            CallReplyPolicy.removing(replies, 1)
        )
    }

    @Test
    fun `removing the first reply keeps the rest`() {
        assertEquals(
            listOf("Synthetic two", "Synthetic three"),
            CallReplyPolicy.removing(replies, 0)
        )
    }

    @Test
    fun `removing the last reply of a longer list is allowed`() {
        assertEquals(
            listOf("Synthetic one", "Synthetic two"),
            CallReplyPolicy.removing(replies, 2)
        )
    }

    @Test
    fun `removing the only remaining reply is a no-op`() {
        val single = listOf("Synthetic only")
        assertEquals(single, CallReplyPolicy.removing(single, 0))
    }

    @Test
    fun `negative or out of range index is a no-op`() {
        assertEquals(replies, CallReplyPolicy.removing(replies, -1))
        assertEquals(replies, CallReplyPolicy.removing(replies, replies.size))
        assertEquals(replies, CallReplyPolicy.removing(replies, Int.MAX_VALUE))
        assertEquals(emptyList<String>(), CallReplyPolicy.removing(emptyList(), 0))
    }

    @Test
    fun `removing does not mutate the input list`() {
        val input = replies.toMutableList()
        CallReplyPolicy.removing(input, 0)
        assertEquals(listOf("Synthetic one", "Synthetic two", "Synthetic three"), input)
    }
}
