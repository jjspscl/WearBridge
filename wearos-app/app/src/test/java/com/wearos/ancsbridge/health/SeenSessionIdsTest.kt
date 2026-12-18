package com.wearos.ancsbridge.health

import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class SeenSessionIdsTest {
    @Test fun emptyWindowSkipsLookup() = runTest {
        val found = seenSessionIds(emptyList()) { error("No sessions should query nothing") }
        assertTrue(found.isEmpty())
    }

    @Test fun readsOnlyDistinctCandidatesInBoundedBatches() = runTest {
        val candidates = (0..1000).map { "synthetic-$it" }
        val persisted = setOf("synthetic-0", "synthetic-501", "synthetic-1000", "older")
        val calls = mutableListOf<List<String>>()
        val found = seenSessionIds(candidates + candidates.take(20)) { batch ->
            calls.add(batch)
            batch.filter { it in persisted }
        }
        assertEquals(listOf(500, 500, 1), calls.map { it.size })
        assertEquals(candidates, calls.flatten())
        assertEquals(persisted - "older", found)
    }

    @Test fun failedLookupDoesNotReturnAPartialSeenSet() = runTest {
        var calls = 0
        val result = runCatching {
            seenSessionIds((0..500).map { "synthetic-$it" }) {
                if (++calls == 2) error("Synthetic storage failure")
                it
            }
        }
        assertTrue(result.isFailure)
    }
}
