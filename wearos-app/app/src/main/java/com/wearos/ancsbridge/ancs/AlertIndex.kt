package com.wearos.ancsbridge.ancs

/** Main-thread index of posted cards. Never retains preview text or sender names. */
internal class AlertIndex(private val capacity: Int) {
    private val cards = linkedMapOf<Int, String?>()
    private val summaries = mutableSetOf<String>()
    val size get() = cards.size

    init { require(capacity >= 3) }

    fun reconcile(liveIds: Set<Int>, cancelSummary: (String) -> Unit) {
        for (id in cards.keys.filterNot { it in liveIds }) remove(id, cancelSummary)
    }

    // Cancelling an Android group summary also cancels its children. Keep it
    // until the last child leaves, even if only a single card remains.
    fun remove(id: Int, cancelSummary: (String) -> Unit) {
        val group = cards.remove(id) ?: return
        if (group !in cards.values && summaries.remove(group)) cancelSummary(group)
    }

    /** Returns true when the new card needs a silent group summary. */
    fun post(id: Int, group: String?, cancel: (Int) -> Unit, cancelSummary: (String) -> Unit): Boolean {
        if (cards[id] != group) remove(id, cancelSummary) else cards.remove(id)
        cards[id] = group
        val create = group != null && cards.values.count { it == group } >= 2 && summaries.add(group)
        while (cards.size + summaries.size > capacity) {
            val oldest = cards.keys.first()
            cancel(oldest)
            remove(oldest, cancelSummary)
        }
        return create
    }

    fun clear(cancel: (Int) -> Unit, cancelSummary: (String) -> Unit) {
        cards.keys.forEach(cancel)
        summaries.forEach(cancelSummary)
        cards.clear()
        summaries.clear()
    }
}
