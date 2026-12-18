package com.wearos.ancsbridge.health

import com.wearos.ancsbridge.ble.AncsConstants
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.UUID

/**
 * Drives HealthTransfer with in-memory rows and injected callbacks on runTest
 * virtual time. Row semantics mirror HealthDao: unsent rows only, oldest first,
 * reset clears the sent flag, delete removes rows.
 *
 * Note: signal() reads SystemClock.elapsedRealtime(). Plain JVM unit tests need
 * testOptions.unitTests.isReturnDefaultValues = true (or an injected clock)
 * for the signal-based test to run.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class HealthTransferTest {
    private val fullBatch = HealthTlv.DEFAULT_MAX_BATCH_BYTES

    private class FakeStore {
        val rows = mutableListOf<HealthRecordEntity>()
        val sent = mutableSetOf<Long>()
        val deletes = mutableListOf<List<Long>>()
        val writes = mutableListOf<Pair<UUID, ByteArray>>()
        var mtuBlocked = false
        /** Results for HELLO writes, consumed in order; default true. */
        val helloResults = ArrayDeque<Boolean>()
        /** Results for data writes, by data-write index; default true. */
        var dataResult: (Int) -> Boolean = { true }
        private var dataIndex = 0

        fun transfer(scope: kotlinx.coroutines.CoroutineScope, batchBytes: Int) = HealthTransfer(
            scope = scope,
            nonce = 0xAABBCCDDL,
            batchBytes = batchBytes,
            onOversize = { mtuBlocked = true },
            reset = { sent.clear() },
            oldest = { n -> rows.filter { it.recordId !in sent }.sortedBy { it.recordId }.take(n) },
            mark = { ids -> sent.addAll(ids) },
            delete = { ids ->
                deletes += listOf(ids)
                rows.removeAll { it.recordId in ids }
                sent.removeAll(ids.toSet())
            },
            write = { uuid, bytes ->
                writes += uuid to bytes
                if (uuid == AncsConstants.HEALTH_CONTROL_CHARACTERISTIC_UUID) {
                    helloResults.removeFirstOrNull() ?: true
                } else {
                    dataResult(dataIndex++)
                }
            }
        )

        fun helloCount() = writes.count { it.first == AncsConstants.HEALTH_CONTROL_CHARACTERISTIC_UUID }

        /** Record IDs of each data write, in order. */
        fun dataBatches(): List<List<Long>> = writes
            .filter { it.first == AncsConstants.HEALTH_DATA_CHARACTERISTIC_UUID }
            .map { HealthTlv.decodeBatch(it.second).map { r -> r.recordId } }
    }

    private fun hr(id: Long) = HealthRecordEntity(
        recordId = id, type = HealthTlv.TYPE_HEART_RATE,
        startEpochMs = 1_000L * id, endEpochMs = 1_000L * id, value = 60.0
    )

    /** 28-byte payload, 31 bytes on the wire. */
    private fun steps(id: Long) = HealthRecordEntity(
        recordId = id, type = HealthTlv.TYPE_STEPS,
        startEpochMs = 0L, endEpochMs = 10L, value = 5.0
    )

    @Test
    fun loneNewRecordFlushesAfterTwoMinutes() = runTest {
        val store = FakeStore()
        val transfer = store.transfer(backgroundScope, fullBatch)
        backgroundScope.launch { transfer.run() }
        runCurrent() // HELLO succeeds with no rows; run() blocks on wake

        store.rows += hr(1)
        transfer.signal()
        advanceTimeBy(119_999)
        runCurrent()
        assertTrue("no data before 120 s", store.dataBatches().isEmpty())

        advanceTimeBy(1)
        runCurrent()
        assertEquals(listOf(listOf(1L)), store.dataBatches())
    }

    @Test
    fun failedHelloGatesAllDataUntilRetryAfterThirtySeconds() = runTest {
        val store = FakeStore()
        store.rows += hr(1)
        store.rows += hr(2)
        store.helloResults += false
        val transfer = store.transfer(backgroundScope, fullBatch)
        backgroundScope.launch { transfer.run() }
        runCurrent()

        assertEquals(1, store.helloCount())
        assertTrue("no data while handshake is unconfirmed", store.dataBatches().isEmpty())

        advanceTimeBy(29_999)
        runCurrent()
        assertEquals(1, store.helloCount())

        advanceTimeBy(1)
        runCurrent()
        assertEquals(2, store.helloCount())
        assertEquals(listOf(listOf(1L, 2L)), store.dataBatches())
    }

    @Test
    fun lostAckRetriesSameRowsAfterThirtySeconds() = runTest {
        val store = FakeStore()
        store.rows += hr(1)
        store.rows += hr(2)
        val transfer = store.transfer(backgroundScope, fullBatch)
        backgroundScope.launch { transfer.run() }
        runCurrent()
        assertEquals(listOf(listOf(1L, 2L)), store.dataBatches())
        assertTrue("rows survive until ACK", store.rows.size == 2)

        advanceTimeBy(29_999)
        runCurrent()
        assertEquals("no resend before 30 s", 1, store.dataBatches().size)

        advanceTimeBy(31) // 30 ms radio yield after ATT success, then the ACK deadline
        runCurrent()
        assertEquals(listOf(listOf(1L, 2L), listOf(1L, 2L)), store.dataBatches())
        assertTrue(store.deletes.isEmpty())
    }

    @Test
    fun partialAckDeletesOnlyOfferedIdsAndRetriesOutstanding() = runTest {
        val store = FakeStore()
        store.rows += listOf(hr(1), hr(2), hr(3))
        val transfer = store.transfer(backgroundScope, fullBatch)
        backgroundScope.launch { transfer.run() }
        runCurrent()
        assertEquals(listOf(listOf(1L, 2L, 3L)), store.dataBatches())

        transfer.ack(listOf(1L, 3L, 99L)) // 99 was never offered
        runCurrent()
        assertEquals(listOf(listOf(1L, 3L)), store.deletes)
        assertEquals(listOf(2L), store.rows.map { it.recordId })

        advanceTimeBy(30_030)
        runCurrent()
        assertEquals(listOf(listOf(1L, 2L, 3L), listOf(2L)), store.dataBatches())
    }

    @Test
    fun lostAcksBackOffToFifteenMinutesWithoutBlockingNewRows() = runTest {
        val store = FakeStore()
        store.rows += hr(1)
        val transfer = store.transfer(backgroundScope, fullBatch)
        backgroundScope.launch { transfer.run() }
        runCurrent()
        for (wait in listOf(30, 60, 120, 240, 480, 900, 900)) {
            val before = store.dataBatches().size
            advanceTimeBy(wait * 1000L + 30)
            assertEquals(before, store.dataBatches().size)
            runCurrent()
            assertEquals(before + 1, store.dataBatches().size)
        }
        advanceTimeBy(100)
        store.rows += hr(2)
        transfer.signal()
        advanceTimeBy(120_000)
        runCurrent()
        assertEquals(listOf(2L), store.dataBatches().last())
        transfer.ack(listOf(1L, 2L))
        advanceTimeBy(900_000)
        runCurrent()
        assertTrue(store.rows.isEmpty())
    }

    @Test
    fun longWorkoutCanFinishBeforeFirstAck() = runTest {
        val store = FakeStore()
        store.rows += HealthRecordMapper.workoutHeader(2, 100, 200, 1, 0, 0, 0, 0, 5, 0).copy(recordId = 1)
        for (id in 2L..6L) {
            val samples = List(16) { HealthTlv.HrSample(100L + it, 72) }
            store.rows += HealthRecordMapper.workoutHrStream(samples).copy(recordId = id)
        }
        val transfer = store.transfer(backgroundScope, 182)
        backgroundScope.launch { transfer.run() }
        advanceTimeBy(1_000)
        assertEquals((1L..6L).toList(), store.dataBatches().flatten())
        assertTrue(store.writes.all { it.second.size <= 182 })
        assertEquals(6, store.rows.size)
        transfer.ack((1L..6L).toList())
        assertTrue(store.rows.isEmpty())
    }

    @Test
    fun dataWriteFailureRestartsHandshakeAndResends() = runTest {
        val store = FakeStore()
        store.dataResult = { it > 0 }
        store.rows += hr(1)
        val transfer = store.transfer(backgroundScope, fullBatch)
        backgroundScope.launch { transfer.run() }
        advanceTimeBy(30_000)
        runCurrent()
        assertEquals(2, store.helloCount())
        assertEquals(listOf(listOf(1L), listOf(1L)), store.dataBatches())
        assertTrue(store.deletes.isEmpty())
    }

    @Test
    fun oversizeRecordIsSkippedAndNeverSent() = runTest {
        val store = FakeStore()
        store.rows += listOf(steps(1), hr(2))
        // steps = 31 B on the wire (+1 for count) exceeds 30; HR = 21 B fits.
        val transfer = store.transfer(backgroundScope, batchBytes = 30)
        backgroundScope.launch { transfer.run() }
        runCurrent()
        assertEquals(listOf(listOf(2L)), store.dataBatches())
        assertTrue(store.mtuBlocked)

        advanceTimeBy(30_000)
        runCurrent()
        assertTrue("oversize row is never written", store.dataBatches().none { 1L in it })
        assertTrue("oversize row is kept, not deleted", store.rows.any { it.recordId == 1L })
        assertTrue(store.deletes.isEmpty())
    }
}
