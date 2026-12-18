package com.wearos.ancsbridge.health

/**
 * Tracks the last successfully committed checkpoint rows so each transition
 * writes only what changed. Confined to the collector's consumer coroutine.
 *
 * The cache advances only after `write` returns normally. A failed write
 * throws, leaves the cache unchanged, and the caller keeps its pending records.
 */
internal class CheckpointDelta(initial: List<CollectorCheckpointEntity>) {

    private val committed: MutableMap<String, CollectorCheckpointEntity> =
        initial.associateByTo(mutableMapOf()) { it.name }

    var needsRetry = false
        private set

    /**
     * Writes records plus only the checkpoint rows and deletes that differ from
     * the committed cache. Skips the write only when there is nothing to write.
     */
    suspend fun commit(
        records: List<HealthRecordEntity>,
        upserts: List<CollectorCheckpointEntity>,
        deletes: List<String>,
        write: suspend (List<HealthRecordEntity>, List<CollectorCheckpointEntity>, List<String>) -> Unit
    ) {
        val changedUpserts = upserts.filter { committed[it.name] != it }
        val changedDeletes = deletes.distinct().filter { committed.containsKey(it) }
        if (records.isEmpty() && changedUpserts.isEmpty() && changedDeletes.isEmpty()) {
            needsRetry = false
            return
        }

        // Even a baseline-only transaction must be retried after a failure.
        needsRetry = true
        write(records, changedUpserts, changedDeletes)

        for (row in changedUpserts) committed[row.name] = row
        for (name in changedDeletes) committed.remove(name)
        needsRetry = false
    }
}
