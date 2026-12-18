package com.wearos.ancsbridge.viewmodel

import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class BufferedCountsTest {
    @Test fun idleBurstCancellationAndResume() = runTest {
        val version = MutableStateFlow(0)
        var reads = 0
        var count = 80
        val values = mutableListOf<Int>()
        val flow = bufferedCounts(version.map { Unit }, { testScheduler.currentTime }) { reads++; count }
        val job = backgroundScope.launch { flow.toList(values) }
        runCurrent()
        advanceTimeBy(60_000)
        assertEquals(1, reads)
        repeat(100) {
            version.value++
            runCurrent()
        }
        assertEquals(2, reads)
        count = 12
        version.value++
        advanceTimeBy(1_000)
        runCurrent()
        assertEquals(3, reads)
        assertEquals(listOf(80, 12), values)
        job.cancel()
        count = 0
        version.value++
        advanceTimeBy(60_000)
        assertEquals(3, reads)
        backgroundScope.launch { flow.toList(values) }
        runCurrent()
        assertEquals(listOf(80, 12, 0), values)
    }
}
