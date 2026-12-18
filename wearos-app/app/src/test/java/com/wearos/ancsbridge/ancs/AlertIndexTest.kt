package com.wearos.ancsbridge.ancs

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class AlertIndexTest {
    private val index = AlertIndex(4)
    private val removed = mutableListOf<Int>()
    private val summaries = mutableListOf<String>()
    private fun post(id: Int, group: String?) = index.post(id, group, removed::add, summaries::add)

    @Test fun updatesDoNotCreateSummariesOrEvictOtherCards() {
        assertFalse(post(1, "a"))
        assertFalse(post(1, "a"))
        assertFalse(post(2, "b"))
        assertTrue(post(3, "a"))
        assertFalse(post(3, "a"))
        assertEquals(3, index.size)
        assertTrue(removed.isEmpty())
        assertTrue(summaries.isEmpty())
    }

    @Test fun summaryStaysUntilFinalChildIsDismissed() {
        post(1, "a")
        post(2, "a")
        index.remove(1, summaries::add)
        assertTrue(summaries.isEmpty())
        index.remove(2, summaries::add)
        assertEquals(listOf("a"), summaries)
        assertTrue(removed.isEmpty())
    }

    @Test fun reconcileDropsAutoCancelledCardsBeforeGrouping() {
        post(1, "a")
        index.reconcile(emptySet(), summaries::add)
        assertFalse(post(2, "a"))
        assertTrue(post(3, "a"))
        index.reconcile(emptySet(), summaries::add)
        assertEquals(listOf("a"), summaries)
    }

    @Test fun summaryUsesOneSlotAndClearCoversUngroupedCards() {
        post(1, null)
        post(2, "a")
        post(3, "a")
        post(4, null)
        assertEquals(listOf(1), removed)
        index.clear(removed::add, summaries::add)
        assertEquals(listOf(1, 2, 3, 4), removed)
        assertEquals(listOf("a"), summaries)
        assertEquals(0, index.size)
    }

    @Test fun blockingAnAppPurgesOnlyItsHistoryAndUpdatesReplaceOlderText() {
        val history = NotificationHistory()
        val first = HistoryEntry(1, "a", "Sample", "One", "", 0)
        val second = first.copy(uid = 2, appId = "b")
        history.add(first)
        history.add(second)
        history.add(first.copy(title = "Updated"))
        assertEquals(2, history.size)
        assertEquals("Updated", history.snapshot().first().title)
        history.removeApp("a")
        assertEquals(listOf(second), history.snapshot())
    }
}
