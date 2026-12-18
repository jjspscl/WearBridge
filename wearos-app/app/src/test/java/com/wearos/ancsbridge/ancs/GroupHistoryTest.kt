package com.wearos.ancsbridge.ancs

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class GroupHistoryTest {

    private fun entry(uid: Long, appId: String) = HistoryEntry(
        uid = uid,
        appId = appId,
        appName = "App $appId",
        title = "Synthetic $uid",
        body = "Synthetic body",
        timeMs = 1_000L * uid
    )

    // Newest first: a(5), b(4), a(3), c(2), b(1)
    private val input = listOf(
        entry(5, "a"),
        entry(4, "b"),
        entry(3, "a"),
        entry(2, "c"),
        entry(1, "b")
    )

    @Test
    fun `groups keep first-seen app order and newest-first entries`() {
        val groups = groupHistory(input, favorites = emptySet())
        assertEquals(
            listOf(
                listOf(entry(5, "a"), entry(3, "a")),
                listOf(entry(4, "b"), entry(1, "b")),
                listOf(entry(2, "c"))
            ),
            groups
        )
    }

    @Test
    fun `favorite groups move first and keep relative order`() {
        val groups = groupHistory(input, favorites = setOf("c"))
        assertEquals(
            listOf(
                listOf(entry(2, "c")),
                listOf(entry(5, "a"), entry(3, "a")),
                listOf(entry(4, "b"), entry(1, "b"))
            ),
            groups
        )
    }

    @Test
    fun `multiple favorites keep their input order ahead of others`() {
        val groups = groupHistory(input, favorites = setOf("b", "c"))
        assertEquals(
            listOf(
                listOf(entry(4, "b"), entry(1, "b")),
                listOf(entry(2, "c")),
                listOf(entry(5, "a"), entry(3, "a"))
            ),
            groups
        )
    }

    @Test
    fun `empty input gives no groups`() {
        assertTrue(groupHistory(emptyList(), favorites = setOf("a")).isEmpty())
    }
}
