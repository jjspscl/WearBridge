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
 * Handshake: HELLO, then CAPS (0x0B). By default the fake peer answers CAPS
 * immediately with CAPS_REPLY(version 2, recordCaps 0x3F7, featureCaps 0).
 * helloCount() counts only HELLO writes; capsCount() counts only CAPS writes.
 *
 * Note: signal() reads SystemClock.elapsedRealtime(). Plain JVM unit tests need
 * testOptions.unitTests.isReturnDefaultValues = true (or an injected clock)
 * for the signal-based test to run.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class HealthTransferTest {
    private val fullBatch = HealthTlv.DEFAULT_MAX_BATCH_BYTES

    private fun reply(recordCaps: Long, version: Int = HealthTlv.CAPS_VERSION, featureCaps: Long = 0L) =
        HealthTlv.ControlMessage.CapsReply(version, recordCaps, featureCaps)

    private inner class FakeStore {
        val rows = mutableListOf<HealthRecordEntity>()
        val sent = mutableSetOf<Long>()
        /** Each mark callback invocation, in order (one per sweep batch). */
        val markCalls = mutableListOf<List<Long>>()
        val deletes = mutableListOf<List<Long>>()
        val writes = mutableListOf<Pair<UUID, ByteArray>>()
        var mtuBlocked = false
        /** Results for HELLO writes, consumed in order; default true. */
        val helloResults = ArrayDeque<Boolean>()
        /** Results for CAPS writes; false means the CAPS write itself failed. */
        var capsWriteOk = true
        /** Peer answer delivered synchronously during the HELLO write (early reply). Null = none. */
        var helloAnswer: ((HealthTransfer) -> Unit)? = null
        /** Peer answer delivered during the CAPS write. Default: immediate, all offered tags 0x3F7. */
        var capsAnswer: ((HealthTransfer) -> Unit)? = { it.capsReply(reply(0x3F7L)) }
        /** Results for data writes, by data-write index; default true. */
        var dataResult: (Int) -> Boolean = { true }
        /** Runs inside the data write before its result, e.g. to ACK ids while the write is held. */
        var beforeDataWrite: (suspend (ByteArray) -> Unit)? = null
        /** The transfer under test (set by transfer()). */
        var current: HealthTransfer? = null
        private var dataIndex = 0

        fun transfer(scope: kotlinx.coroutines.CoroutineScope, batchBytes: Int): HealthTransfer {
            val t = HealthTransfer(
                scope = scope,
                nonce = 0xAABBCCDDL,
                batchBytes = batchBytes,
                onOversize = { mtuBlocked = true },
                reset = { sent.clear() },
                oldest = { n -> rows.filter { it.recordId !in sent }.sortedBy { it.recordId }.take(n) },
                mark = { ids ->
                    markCalls += ids.toList()
                    sent.addAll(ids)
                },
                delete = { ids ->
                    deletes += listOf(ids)
                    rows.removeAll { it.recordId in ids }
                    sent.removeAll(ids.toSet())
                },
                write = { uuid, bytes ->
                    writes += uuid to bytes
                    val peer = current
                    if (uuid == AncsConstants.HEALTH_CONTROL_CHARACTERISTIC_UUID) {
                        when (bytes[0].toInt() and 0xFF) {
                            HealthTlv.CMD_HELLO -> {
                                if (peer != null) helloAnswer?.invoke(peer)
                                helloResults.removeFirstOrNull() ?: true
                            }
                            HealthTlv.CMD_CAPS -> {
                                if (peer != null) capsAnswer?.invoke(peer)
                                capsWriteOk
                            }
                            else -> true
                        }
                    } else {
                        beforeDataWrite?.invoke(bytes)
                        dataResult(dataIndex++)
                    }
                }
            )
            current = t
            return t
        }

        private fun controlCount(cmd: Int) = writes.count {
            it.first == AncsConstants.HEALTH_CONTROL_CHARACTERISTIC_UUID && (it.second[0].toInt() and 0xFF) == cmd
        }

        /** Number of HELLO writes only (CAPS writes are not counted). */
        fun helloCount() = controlCount(HealthTlv.CMD_HELLO)

        /** Number of CAPS writes only. */
        fun capsCount() = controlCount(HealthTlv.CMD_CAPS)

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

    /** Whole flights (tag 9): needs record cap bit 8. */
    private fun floors(id: Long) = HealthRecordEntity(
        recordId = id, type = HealthTlv.TYPE_FLOORS,
        startEpochMs = 0L, endEpochMs = 10L, value = 3.0
    )

    /** Centimetres (tag 10): needs record cap bit 9. */
    private fun distance(id: Long) = HealthRecordEntity(
        recordId = id, type = HealthTlv.TYPE_DISTANCECM,
        startEpochMs = 0L, endEpochMs = 10L, value = 12_345.0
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
        assertEquals("CAPS is never sent after a failed HELLO", 0, store.capsCount())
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
        assertEquals(2, store.capsCount())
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

    // ---- Handshake: HELLO then CAPS -------------------------------------------

    @Test
    fun handshakeSendsHelloThenCapsAndCountsEachOnce() = runTest {
        val store = FakeStore()
        store.rows += hr(1)
        val transfer = store.transfer(backgroundScope, fullBatch)
        backgroundScope.launch { transfer.run() }
        runCurrent()

        val controlCommands = store.writes
            .filter { it.first == AncsConstants.HEALTH_CONTROL_CHARACTERISTIC_UUID }
            .map { it.second[0].toInt() and 0xFF }
        assertEquals(listOf(HealthTlv.CMD_HELLO, HealthTlv.CMD_CAPS), controlCommands)
        assertEquals(1, store.helloCount())
        assertEquals(1, store.capsCount())
    }

    @Test
    fun immediateDefaultReplyAdmitsFloorsAndDistance() = runTest {
        val store = FakeStore()
        store.rows += listOf(hr(1), floors(2), distance(3))
        val transfer = store.transfer(backgroundScope, fullBatch)
        backgroundScope.launch { transfer.run() }
        runCurrent()
        assertEquals(listOf(listOf(1L, 2L, 3L)), store.dataBatches())
        assertTrue(store.deletes.isEmpty())
    }

    @Test
    fun unsolicitedReplyDuringHelloIsIgnored() = runTest {
        val store = FakeStore()
        store.helloAnswer = { it.capsReply(reply(0x3F7L)) }
        store.capsAnswer = null // the CAPS write carries no further reply
        store.rows += listOf(hr(1), floors(2))
        val transfer = store.transfer(backgroundScope, fullBatch)
        backgroundScope.launch { transfer.run() }
        runCurrent()
        assertTrue(store.dataBatches().isEmpty())
        advanceTimeBy(5_000)
        runCurrent()
        assertEquals(listOf(listOf(1L)), store.dataBatches())
    }

    @Test
    fun silentCapsFallsBackToLegacyMaskAfterFiveSeconds() = runTest {
        val store = FakeStore()
        store.capsAnswer = null
        store.rows += listOf(hr(1), floors(2), steps(3), distance(4))
        val transfer = store.transfer(backgroundScope, fullBatch)
        backgroundScope.launch { transfer.run() }
        runCurrent()
        advanceTimeBy(4_999)
        runCurrent()
        assertTrue("no data before the 5 s CAPS timeout", store.dataBatches().isEmpty())

        advanceTimeBy(1)
        runCurrent()
        // Legacy 0xF7 admits HR and steps; floors (tag 9) is deferred and stays queued.
        assertEquals(listOf(listOf(1L, 3L)), store.dataBatches())
        assertEquals(1, store.helloCount())
        assertTrue(store.deletes.isEmpty())
        transfer.ack(listOf(1L, 2L, 3L, 4L))
        assertEquals(listOf(2L, 4L), store.rows.map { it.recordId })
    }

    @Test
    fun lateReplyAfterFallbackIsIgnored() = runTest {
        val store = FakeStore()
        store.capsAnswer = null
        store.rows += listOf(hr(1), floors(2))
        val transfer = store.transfer(backgroundScope, fullBatch)
        backgroundScope.launch { transfer.run() }
        runCurrent()
        advanceTimeBy(5_000)
        runCurrent()
        assertEquals(listOf(listOf(1L)), store.dataBatches())

        transfer.capsReply(reply(0x3F7L)) // arrives after the timeout
        advanceTimeBy(30_000)
        runCurrent()
        assertTrue("late reply must not widen the mask", store.dataBatches().none { 2L in it })
        assertEquals("no new HELLO for a deferred record", 1, store.helloCount())
    }

    @Test
    fun lateReplyAfterTimeoutCannotReopenCapsOnDataRetry() = runTest {
        val store = FakeStore()
        store.rows += listOf(hr(1), distance(2))
        store.capsAnswer = null
        store.dataResult = { it > 0 }
        val transfer = store.transfer(backgroundScope, fullBatch)
        backgroundScope.launch { transfer.run() }
        advanceTimeBy(35_000)
        runCurrent()
        transfer.capsReply(reply(0x3F7L))
        runCurrent()
        assertEquals(2, store.helloCount())
        assertEquals(1, store.capsCount())
        assertEquals(listOf(listOf(1L), listOf(1L)), store.dataBatches())
    }

    @Test
    fun wrongVersionReplyIsIgnoredAndFallsBack() = runTest {
        val store = FakeStore()
        store.capsAnswer = { it.capsReply(reply(0x3F7L, version = 1)) }
        store.rows += listOf(hr(1), floors(2))
        val transfer = store.transfer(backgroundScope, fullBatch)
        backgroundScope.launch { transfer.run() }
        runCurrent()
        advanceTimeBy(5_000)
        runCurrent()
        assertEquals(listOf(listOf(1L)), store.dataBatches())
    }

    @Test
    fun capsWriteFailureFallsBackToLegacyWithoutWaiting() = runTest {
        val store = FakeStore()
        store.capsWriteOk = false
        store.capsAnswer = null
        store.rows += listOf(hr(1), floors(2))
        val transfer = store.transfer(backgroundScope, fullBatch)
        backgroundScope.launch { transfer.run() }
        runCurrent()
        assertEquals("legacy mask sends HR immediately", listOf(listOf(1L)), store.dataBatches())
    }

    @Test
    fun peerThatAcceptsOnlyHrAndDistanceGatesOtherTags() = runTest {
        // Fixture "phone accepts only HR and distance": recordCaps 513 = bits 0 and 9.
        val store = FakeStore()
        store.capsAnswer = { it.capsReply(reply(513L)) }
        store.rows += listOf(hr(1), steps(2), floors(3), distance(4))
        val transfer = store.transfer(backgroundScope, fullBatch)
        backgroundScope.launch { transfer.run() }
        runCurrent()
        assertEquals(listOf(listOf(1L, 4L)), store.dataBatches())
    }

    @Test
    fun workoutTagsAreAllOrNothing() = runTest {
        val store = FakeStore()
        // Drop tag 5 (bit 4) so tags 5..7 are no longer all present.
        store.capsAnswer = { it.capsReply(reply(0x3F7L and 0x10L.inv())) }
        store.rows += HealthRecordMapper.workoutHeader(2, 100, 200, 1, 0, 0, 0, 0, 5, 0).copy(recordId = 1)
        store.rows += hr(2)
        val transfer = store.transfer(backgroundScope, fullBatch)
        backgroundScope.launch { transfer.run() }
        runCurrent()
        assertEquals("header deferred, HR sent", listOf(listOf(2L)), store.dataBatches())
        assertTrue(store.rows.any { it.recordId == 1L })
    }

    @Test
    fun unsignedCapsFieldsAreReadWithoutSignExtension() = runTest {
        // Fixture "unsigned fields before masking": recordCaps 2147483649 = 0x80000001.
        // Only bit 0 (HR) is a known tag; bit 31 is an unknown high bit and must not admit anything.
        val vector = WireFixtures.load().single { it.name == "unsigned fields before masking" }
        val store = FakeStore()
        store.capsAnswer = { it.capsReply(reply(vector.json.getLong("recordCaps"))) }
        store.rows += listOf(hr(1), steps(2), floors(3))
        val transfer = store.transfer(backgroundScope, fullBatch)
        backgroundScope.launch { transfer.run() }
        runCurrent()
        assertEquals(listOf(listOf(1L)), store.dataBatches())
    }

    @Test
    fun earlyAckWhileDataWriteIsHeldDeletesOfferedRows() = runTest {
        val store = FakeStore()
        store.rows += listOf(hr(1), hr(2))
        store.beforeDataWrite = { bytes ->
            // The ACK arrives before the write callback returns; the offered rows still count.
            store.current?.ack(HealthTlv.decodeBatch(bytes).map { it.recordId })
        }
        val transfer = store.transfer(backgroundScope, fullBatch)
        backgroundScope.launch { transfer.run() }
        runCurrent()
        assertTrue("ACKed rows removed while write held", store.rows.isEmpty())
        assertEquals(listOf(listOf(1L, 2L)), store.deletes)
        assertEquals(1, store.dataBatches().size)
    }

    @Test
    fun ackForIdsNeverOfferedIsIgnoredAcrossHandshake() = runTest {
        val store = FakeStore()
        store.dataResult = { it > 0 }
        store.rows += hr(1)
        val transfer = store.transfer(backgroundScope, fullBatch)
        backgroundScope.launch { transfer.run() }
        advanceTimeBy(30_000)
        runCurrent()
        transfer.ack(listOf(42L))
        assertTrue(store.deletes.isEmpty())
        assertEquals(listOf(1L), store.rows.map { it.recordId })
    }

    @Test
    fun mixedSweepMarksOncePerBatchAndOnlyOffersEligibleIds() = runTest {
        val store = FakeStore()
        // Tag 9 (floors) not offered: row 2 is held. 30-byte batches: steps (31 B) is oversize.
        store.capsAnswer = { it.capsReply(reply(0x3F7L and 0x100L.inv())) }
        val malformed = hr(5).copy(type = HealthTlv.TYPE_SLEEP, metaJson = "{")
        store.rows += listOf(steps(1), floors(2), hr(3), hr(4), malformed)
        val transfer = store.transfer(backgroundScope, batchBytes = 30)
        backgroundScope.launch { transfer.run() }
        advanceTimeBy(100)
        runCurrent()

        assertTrue(store.mtuBlocked)
        assertEquals("one mark per batch, including skipped rows", listOf(setOf(1L, 2L, 3L), setOf(4L, 5L)), store.markCalls.map { it.toSet() })
        assertEquals(listOf(listOf(3L), listOf(4L)), store.dataBatches())
        assertTrue(store.deletes.isEmpty())
        transfer.ack(listOf(1L, 2L, 3L, 4L, 5L))
        assertEquals(listOf(listOf(3L, 4L)), store.deletes)
        assertEquals(listOf(1L, 2L, 5L), store.rows.map { it.recordId })
    }

    // ---- Manual retry: non-suspending requestSync() ---------------------------

    @Test
    fun requestSyncCoalescesManualRetries() = runTest {
        val store = FakeStore()
        store.rows += hr(1)
        val transfer = store.transfer(backgroundScope, fullBatch)
        backgroundScope.launch { transfer.run() }
        runCurrent()
        assertEquals(listOf(listOf(1L)), store.dataBatches())

        // Row 1 stays unacked. Several taps must produce a single extra sweep.
        transfer.requestSync()
        transfer.requestSync()
        transfer.requestSync()
        advanceTimeBy(90) // allow the 30 ms yield after each batch
        runCurrent()
        assertEquals("three requests coalesce into one sweep", listOf(listOf(1L), listOf(1L)), store.dataBatches())
        assertEquals(1, store.helloCount())
    }

    @Test
    fun requestSyncResetsSentFlagsAtSweepStart() = runTest {
        val store = FakeStore()
        store.rows += listOf(hr(1), hr(2))
        val transfer = store.transfer(backgroundScope, fullBatch)
        backgroundScope.launch { transfer.run() }
        runCurrent()
        assertEquals(listOf(listOf(1L, 2L)), store.dataBatches())
        assertEquals(setOf(1L, 2L), store.sent)

        transfer.requestSync()
        advanceTimeBy(30)
        runCurrent()
        // Without the reset, sent rows would be filtered out and nothing would be written.
        assertEquals(listOf(listOf(1L, 2L), listOf(1L, 2L)), store.dataBatches())
        assertTrue(store.deletes.isEmpty())
    }

    @Test
    fun requestSyncDuringSweepRetriesImmediatelyAfterIt() = runTest {
        val store = FakeStore()
        store.rows += listOf(hr(1), hr(2), hr(3))
        // 30 bytes fits one HR record (21 B) per batch, so each row is its own write.
        val transfer = store.transfer(backgroundScope, batchBytes = 30)
        var fired = false
        store.beforeDataWrite = {
            if (!fired) {
                fired = true
                transfer.requestSync() // arrives while the first sweep is still writing
            }
        }
        backgroundScope.launch { transfer.run() }
        advanceTimeBy(180) // six batches with a 30 ms yield each
        runCurrent()
        assertEquals(
            "current sweep finishes, then the retry runs without waiting for backoff",
            listOf(listOf(1L), listOf(2L), listOf(3L), listOf(1L), listOf(2L), listOf(3L)),
            store.dataBatches()
        )
        assertEquals(1, store.helloCount())
    }

    @Test
    fun requestSyncNeverSendsHeldIdsOrBypassesNegotiation() = runTest {
        val store = FakeStore()
        // Peer offers every tag except tag 9 (floors, bit 8).
        store.capsAnswer = { it.capsReply(reply(0x3F7L and 0x100L.inv())) }
        store.rows += listOf(hr(1), floors(2))
        val transfer = store.transfer(backgroundScope, fullBatch)
        backgroundScope.launch { transfer.run() }
        runCurrent()
        assertEquals(listOf(listOf(1L)), store.dataBatches())

        transfer.requestSync()
        advanceTimeBy(30)
        runCurrent()
        assertEquals(listOf(listOf(1L), listOf(1L)), store.dataBatches())
        assertTrue("held row 2 is never written on manual retry", store.dataBatches().none { 2L in it })
        assertEquals("held row stays queued", listOf(1L, 2L), store.rows.map { it.recordId })
        assertEquals(1, store.helloCount())
    }

    @Test
    fun requestSyncBeforeNegotiationSendsNoData() = runTest {
        val store = FakeStore()
        store.helloResults += false // first HELLO fails; no CAPS, no data
        store.capsAnswer = null // second HELLO succeeds but negotiation is pending
        store.rows += hr(1)
        val transfer = store.transfer(backgroundScope, fullBatch)
        backgroundScope.launch { transfer.run() }
        runCurrent()
        assertTrue(store.dataBatches().isEmpty())
        assertEquals(0, store.capsCount())

        transfer.requestSync()
        runCurrent()
        assertTrue("manual retry cannot skip the handshake", store.dataBatches().isEmpty())
        assertEquals(2, store.helloCount())
        assertEquals(1, store.capsCount())
        transfer.capsReply(reply(1))
        runCurrent()
        assertEquals(listOf(listOf(1L)), store.dataBatches())
    }

    @Test
    fun requestSyncAfterNegotiationDoesNotResendHello() = runTest {
        val store = FakeStore()
        store.rows += hr(1)
        val transfer = store.transfer(backgroundScope, fullBatch)
        backgroundScope.launch { transfer.run() }
        runCurrent()
        assertEquals(1, store.helloCount())
        assertEquals(1, store.capsCount())

        transfer.requestSync()
        advanceTimeBy(30)
        runCurrent()
        assertEquals("already negotiated: no duplicate HELLO", 1, store.helloCount())
        assertEquals("already negotiated: no duplicate CAPS", 1, store.capsCount())
        assertEquals(listOf(listOf(1L), listOf(1L)), store.dataBatches())
    }

    // ---- DETECTED_SLEEP (tag 11) negotiation: held until agreed, then retried ----

    private fun detectedSleep(id: Long) = HealthRecordEntity(
        recordId = id, type = HealthTlv.TYPE_DETECTED_SLEEP,
        startEpochMs = 1_700_000_000_000L, endEpochMs = 1_700_028_800_000L, value = 0.0
    )

    @Test
    fun offerIncludesTagElevenAndAgreedPeerReceivesIt() = runTest {
        val store = FakeStore()
        store.capsAnswer = { it.capsReply(reply(0x7F7L)) }
        store.rows += listOf(hr(1), detectedSleep(2))
        val transfer = store.transfer(backgroundScope, fullBatch)
        backgroundScope.launch { transfer.run() }
        runCurrent()

        val caps = store.writes.single { (it.second[0].toInt() and 0xFF) == HealthTlv.CMD_CAPS }.second
        assertEquals(HealthTlv.ControlMessage.Caps(2, 0x7F7L, 0L), HealthTlv.decodeControl(caps))
        assertEquals(listOf(listOf(1L, 2L)), store.dataBatches())
        transfer.ack(listOf(1L, 2L))
        assertEquals(listOf(listOf(1L, 2L)), store.deletes)
        assertTrue(store.rows.isEmpty())
    }

    @Test
    fun peerWithoutTagElevenHoldsDetectedSleepAndKeepsRowQueued() = runTest {
        val store = FakeStore()
        store.capsAnswer = { it.capsReply(reply(0x3F7L)) }
        store.rows += listOf(hr(1), detectedSleep(2))
        val transfer = store.transfer(backgroundScope, fullBatch)
        backgroundScope.launch { transfer.run() }
        runCurrent()

        assertEquals(listOf(listOf(1L)), store.dataBatches())
        // The sweep marks held IDs to advance the cursor but they are never eligible for ACK.
        transfer.ack(listOf(1L, 2L))
        assertEquals(listOf(2L), store.rows.map { it.recordId })
        assertEquals(listOf(listOf(1L)), store.deletes)
    }

    @Test
    fun heldDetectedSleepIsRetriedOnlyOnNewHandshakeWithAgreement() = runTest {
        val store = FakeStore()
        store.capsAnswer = { it.capsReply(reply(0x3F7L)) }
        store.rows += listOf(hr(1), detectedSleep(2))
        val first = store.transfer(backgroundScope, fullBatch)
        backgroundScope.launch { first.run() }
        runCurrent()
        first.ack(listOf(1L))

        // Manual retry on the same subscription cannot change the mask.
        first.requestSync()
        advanceTimeBy(30)
        runCurrent()
        assertTrue("no tag 11 without a new agreement", store.dataBatches().none { 2L in it })

        // Replacement subscription negotiates again and the peer now agrees.
        store.capsAnswer = { it.capsReply(reply(0x7F7L)) }
        val second = store.transfer(backgroundScope, fullBatch)
        backgroundScope.launch { second.run() }
        runCurrent()
        assertEquals(2, store.helloCount())
        assertTrue(store.dataBatches().last().contains(2L))
        second.ack(listOf(2L))
        assertTrue(store.rows.none { it.recordId == 2L })
    }

    @Test
    fun legacyHelloOnlyPeerHoldsDetectedSleep() = runTest {
        val store = FakeStore()
        store.capsWriteOk = false // no CAPS reply: legacy mask 0xF7 applies
        store.rows += listOf(hr(1), detectedSleep(2))
        val transfer = store.transfer(backgroundScope, fullBatch)
        backgroundScope.launch { transfer.run() }
        runCurrent()
        assertEquals(listOf(listOf(1L)), store.dataBatches())
        assertEquals(listOf(1L, 2L), store.rows.map { it.recordId })
    }
}
