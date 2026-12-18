package com.wearos.ancsbridge.health

import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/**
 * Contract under test: CheckpointDelta(initial) tracks the last persisted checkpoint
 * per name. commit() calls write() only for changed upserts, existing deletes, and
 * always for non-empty records. Empty work is skipped. A failed write is not cached.
 * All fixtures are synthetic.
 */
class CheckpointDeltaTest {

    private class Recorder {
        val calls = mutableListOf<Triple<List<HealthRecordEntity>, List<CollectorCheckpointEntity>, List<String>>>()
        var fail = false

        val write: suspend (List<HealthRecordEntity>, List<CollectorCheckpointEntity>, List<String>) -> Unit =
            { records, upserts, deletes ->
                if (fail) throw IllegalStateException("synthetic write failure")
                calls += Triple(records, upserts, deletes)
            }
    }

    private fun cp(name: String, high: Long = 100L, lastTs: Long = 1_000L) = CollectorCheckpointEntity(
        name = name, day = 20_000L, high = high, lastTs = lastTs,
        pendingTotal = 0L, pendingStart = 0L, pendingEnd = 0L
    )

    private fun hr(id: Long) = HealthRecordEntity(
        recordId = id, type = HealthTlv.TYPE_HEART_RATE,
        startEpochMs = 1_000L * id, endEpochMs = 1_000L * id, value = 60.0
    )

    private suspend fun expectWriteFailure(block: suspend () -> Unit) {
        try {
            block()
        } catch (expected: IllegalStateException) {
            return
        }
        fail("expected synthetic write failure to propagate")
    }

    @Test
    fun emptyWorkNeverWrites() = runTest {
        val delta = CheckpointDelta(listOf(cp("floors")))
        val rec = Recorder()
        delta.commit(emptyList(), emptyList(), emptyList(), rec.write)
        delta.commit(emptyList(), listOf(cp("floors")), emptyList(), rec.write)
        assertTrue("no write for empty or unchanged work", rec.calls.isEmpty())
    }

    @Test
    fun unchangedUpsertIsSkippedWhileRecordsAlwaysWrite() = runTest {
        val initial = cp("distance")
        val delta = CheckpointDelta(listOf(initial))
        val rec = Recorder()

        // Same checkpoint content, but records present: the write must happen with records.
        delta.commit(listOf(hr(1)), listOf(initial), emptyList(), rec.write)
        assertEquals(1, rec.calls.size)
        assertEquals(listOf(hr(1)), rec.calls[0].first)
        assertTrue("unchanged checkpoint not re-sent", rec.calls[0].second.isEmpty())
        assertTrue(rec.calls[0].third.isEmpty())
    }

    @Test
    fun repeatedIdenticalFramesWithoutRecordsWriteOnce() = runTest {
        val delta = CheckpointDelta(listOf(cp("steps_daily")))
        val rec = Recorder()
        val changed = cp("steps_daily", high = 250L, lastTs = 2_000L)
        repeat(5) { delta.commit(emptyList(), listOf(changed), emptyList(), rec.write) }
        assertEquals("deterministic: one write for five identical frames", 1, rec.calls.size)
        assertEquals(listOf(changed), rec.calls[0].second)
    }

    @Test
    fun repeatedFramesWithRecordsWriteEveryFrame() = runTest {
        val initial = cp("floors")
        val delta = CheckpointDelta(listOf(initial))
        val rec = Recorder()
        repeat(4) { delta.commit(listOf(hr(it + 1L)), listOf(initial), emptyList(), rec.write) }
        assertEquals("records are never skipped", 4, rec.calls.size)
    }

    @Test
    fun timestampOnlyChangeIsWritten() = runTest {
        val before = cp("distance", lastTs = 1_000L)
        val delta = CheckpointDelta(listOf(before))
        val rec = Recorder()
        val after = before.copy(lastTs = 1_001L)
        delta.commit(emptyList(), listOf(after), emptyList(), rec.write)
        assertEquals(1, rec.calls.size)
        assertEquals(listOf(after), rec.calls[0].second)
    }

    @Test
    fun newNameIsWrittenOnce() = runTest {
        val delta = CheckpointDelta(emptyList())
        val rec = Recorder()
        val fresh = cp("steps_bucket")
        delta.commit(emptyList(), listOf(fresh), emptyList(), rec.write)
        delta.commit(emptyList(), listOf(fresh), emptyList(), rec.write)
        assertEquals(1, rec.calls.size)
    }

    @Test
    fun deleteOfExistingNameIsWrittenAndUnknownNameIsDropped() = runTest {
        val delta = CheckpointDelta(listOf(cp("floors")))
        val rec = Recorder()
        delta.commit(emptyList(), emptyList(), listOf("ghost"), rec.write)
        assertTrue("unknown delete produces no work", rec.calls.isEmpty())

        delta.commit(emptyList(), emptyList(), listOf("floors"), rec.write)
        assertEquals(1, rec.calls.size)
        assertEquals(listOf("floors"), rec.calls[0].third)

        delta.commit(emptyList(), emptyList(), listOf("floors"), rec.write)
        assertEquals("already-deleted name is not written again", 1, rec.calls.size)
    }

    @Test
    fun baselineOnlyFailureRequestsRetryOnNextTickWithoutNewRecords() = runTest {
        val delta = CheckpointDelta(emptyList())
        val baseline = listOf(cp("floors"))
        val recorder = Recorder()
        recorder.fail = true
        expectWriteFailure { delta.commit(emptyList(), baseline, emptyList(), recorder.write) }
        assertTrue(delta.needsRetry)
        recorder.fail = false
        repeat(3) {
            if (delta.needsRetry) delta.commit(emptyList(), baseline, emptyList(), recorder.write)
        }
        assertEquals(false, delta.needsRetry)
        assertEquals(baseline, recorder.calls.single().second)
    }

    @Test
    fun failedWriteIsNotCachedAndRetriesSameUpsert() = runTest {
        val delta = CheckpointDelta(emptyList())
        val rec = Recorder()
        val pending = cp("steps_bucket", high = 7L)

        rec.fail = true
        expectWriteFailure { delta.commit(listOf(hr(1)), listOf(pending), emptyList(), rec.write) }
        assertTrue(rec.calls.isEmpty())

        rec.fail = false
        delta.commit(listOf(hr(1)), listOf(pending), emptyList(), rec.write)
        assertEquals("failed write must not mark the checkpoint as persisted", 1, rec.calls.size)
        assertEquals(listOf(hr(1)), rec.calls[0].first)
        assertEquals(listOf(pending), rec.calls[0].second)

        delta.commit(emptyList(), listOf(pending), emptyList(), rec.write)
        assertEquals(1, rec.calls.size)
    }

    @Test
    fun failedDeleteIsRetriedOnNextCommit() = runTest {
        val delta = CheckpointDelta(listOf(cp("distance")))
        val rec = Recorder()

        rec.fail = true
        expectWriteFailure { delta.commit(emptyList(), emptyList(), listOf("distance"), rec.write) }
        rec.fail = false
        delta.commit(emptyList(), emptyList(), listOf("distance"), rec.write)
        assertEquals(1, rec.calls.size)
        assertEquals(listOf("distance"), rec.calls[0].third)
    }
}
