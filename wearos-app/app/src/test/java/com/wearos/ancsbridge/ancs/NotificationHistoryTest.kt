package com.wearos.ancsbridge.ancs

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class NotificationHistoryTest {

    private fun entry(uid: Long, app: String = "Chat", title: String = "Hi", body: String = "Body $uid") =
        HistoryEntry(uid = uid, appId = "com.example.$app", appName = app, title = title, body = body, timeMs = uid)

    @Test
    fun `newest entries come first and capacity evicts the oldest`() {
        val history = NotificationHistory(capacity = 3)
        for (uid in 1L..4L) history.add(entry(uid))

        assertEquals(3, history.size)
        assertEquals(listOf(4L, 3L, 2L), history.snapshot().map { it.uid })
    }

    @Test
    fun `default capacity is 50`() {
        val history = NotificationHistory()
        for (uid in 1L..51L) history.add(entry(uid))

        assertEquals(NotificationHistory.DEFAULT_CAPACITY, history.size)
        assertEquals(51L, history.snapshot().first().uid)
        assertEquals(2L, history.snapshot().last().uid)
    }

    @Test
    fun `clear empties the history`() {
        val history = NotificationHistory()
        history.add(entry(1))
        history.clear()

        assertEquals(0, history.size)
        assertTrue(history.snapshot().isEmpty())
    }

    @Test
    fun `snapshot is a copy unaffected by later adds`() {
        val history = NotificationHistory()
        history.add(entry(1))
        val before = history.snapshot()
        history.add(entry(2))

        assertEquals(listOf(1L), before.map { it.uid })
    }

    @Test
    fun `blank query returns newest entries up to limit`() {
        val history = NotificationHistory()
        for (uid in 1L..5L) history.add(entry(uid))

        assertEquals(listOf(5L, 4L), history.search("   ", limit = 2).map { it.uid })
    }

    @Test
    fun `search matches app name, title and body case-insensitively`() {
        val entries = listOf(
            entry(1, app = "Mail", title = "Invoice", body = "nothing"),
            entry(2, app = "Chat", title = "Hello", body = "Lunch PLAN"),
            entry(3, app = "Bank", title = "Alert", body = "other")
        )

        assertEquals(listOf(1L), filterHistory(entries, "invoice").map { it.uid })
        assertEquals(listOf(2L), filterHistory(entries, "lunch plan").map { it.uid })
        assertEquals(listOf(3L), filterHistory(entries, "BANK").map { it.uid })
        assertEquals(emptyList<Long>(), filterHistory(entries, "absent").map { it.uid })
    }

    @Test
    fun `query is trimmed before matching`() {
        val entries = listOf(entry(1, title = "Synthetic"))

        assertEquals(listOf(1L), filterHistory(entries, "  synthetic \n").map { it.uid })
    }

    @Test
    fun `query is truncated to the maximum length`() {
        val longBody = "a".repeat(NotificationHistory.MAX_QUERY_LENGTH)
        val entries = listOf(entry(1, body = longBody))
        // 65 characters; only the first 64 count, so the entry still matches
        val query = longBody + "z"

        assertEquals(listOf(1L), filterHistory(entries, query).map { it.uid })
    }

    @Test
    fun `search keeps input order and respects limit`() {
        val history = NotificationHistory()
        for (uid in 1L..4L) history.add(entry(uid, title = "match"))

        assertEquals(listOf(4L, 3L), history.search("match", limit = 2).map { it.uid })
    }
}
