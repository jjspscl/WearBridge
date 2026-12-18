package com.wearos.ancsbridge.viewmodel

import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.conflate
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.flow

/** An immediate first read and at most one read per second during writes.
 * No timer runs when idle. Each new screen collection starts with a fresh read. */
internal fun bufferedCounts(changes: Flow<Unit>, now: () -> Long, read: suspend () -> Int): Flow<Int> = flow {
    var nextRead = 0L
    changes.conflate().collect {
        val wait = nextRead - now()
        if (wait > 0) delay(wait)
        nextRead = now() + 1_000L
        emit(read())
    }
}.distinctUntilChanged()
