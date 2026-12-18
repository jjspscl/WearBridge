package com.wearos.ancsbridge.health

/**
 * Pending steps accumulation (roadmap B7). Deltas are summed into one record
 * per span. Zero deltas never start or extend a bucket.
 *
 * Confined to the collector's serial consumer. No locking here.
 * Persisted through the Room checkpoint (see HealthDao.commitTransition).
 */
internal class StepsBucket(private val spanMs: Long) {

    data class Entry(val totalSteps: Long, val startMs: Long, val endMs: Long)

    private var total = 0L
    private var empty = true
    private var firstStartMs = 0L
    private var lastEndMs = 0L

    fun add(deltaSteps: Long, startMs: Long, endMs: Long) {
        if (deltaSteps <= 0) return
        if (empty) {
            empty = false
            firstStartMs = startMs
        }
        if (endMs > lastEndMs) lastEndMs = endMs
        total += deltaSteps
    }

    /** True when a nonzero accumulation has aged past the bucket span. */
    fun isDue(nowMs: Long): Boolean =
        !empty && total > 0 && nowMs - firstStartMs >= spanMs

    /** Current pending accumulation without resetting it (null when empty). */
    fun snapshot(): Entry? =
        if (!empty && total > 0) Entry(total, firstStartMs, lastEndMs) else null

    /** Reinstates a pending accumulation loaded from the checkpoint. */
    fun restore(entry: Entry) {
        if (entry.totalSteps <= 0) return
        total = entry.totalSteps
        empty = false
        firstStartMs = entry.startMs
        lastEndMs = entry.endMs
    }

    /** Returns the summed entry when nonzero and resets all state. */
    fun drain(): Entry? {
        val entry = snapshot()
        total = 0
        empty = true
        firstStartMs = 0
        lastEndMs = 0
        return entry
    }
}
