package com.wearos.ancsbridge.ancs

/**
 * One notification shown on the watch. Held in memory only: never persisted or logged.
 * [body] is the redacted text when the preview toggle was on.
 */
data class HistoryEntry(
    val uid: Long,
    val appId: String,
    val appName: String,
    val title: String,
    val body: String,
    val timeMs: Long
)

/**
 * Bounded, newest-first history. Not thread-safe; callers synchronise.
 */
class NotificationHistory(private val capacity: Int = DEFAULT_CAPACITY) {

    private val entries = ArrayDeque<HistoryEntry>()

    val size: Int get() = entries.size

    fun add(entry: HistoryEntry) {
        entries.removeAll { it.uid == entry.uid }
        entries.addFirst(entry)
        while (entries.size > capacity) entries.removeLast()
    }

    /** Newest first. */
    fun snapshot(): List<HistoryEntry> = entries.toList()

    fun search(query: String, limit: Int = capacity): List<HistoryEntry> =
        filterHistory(entries.toList(), query, limit)

    fun clear() = entries.clear()

    /** Removes one entry by [uid]. Returns true if something was removed. */
    fun remove(uid: Long): Boolean = entries.removeAll { it.uid == uid }

    fun removeApp(appId: String) { entries.removeAll { it.appId == appId } }

    companion object {
        const val DEFAULT_CAPACITY = 50
        const val MAX_QUERY_LENGTH = 64
    }
}

/** Stable grouping of the already-filtered, newest-first session list. */
fun groupHistory(entries: List<HistoryEntry>, favorites: Set<String>): List<List<HistoryEntry>> =
    entries.groupBy { it.appId }.values.sortedByDescending { it.first().appId in favorites }

/**
 * Case-insensitive substring match over app name, title and body. Blank query returns the
 * newest [limit] entries. Input order is preserved (callers pass newest-first lists).
 */
fun filterHistory(
    entries: List<HistoryEntry>,
    query: String,
    limit: Int = NotificationHistory.DEFAULT_CAPACITY
): List<HistoryEntry> {
    val q = query.trim().take(NotificationHistory.MAX_QUERY_LENGTH)
    if (q.isEmpty()) return entries.take(limit)
    return entries.asSequence()
        .filter { e -> listOf(e.appName, e.title, e.body).any { it.contains(q, ignoreCase = true) } }
        .take(limit)
        .toList()
}
