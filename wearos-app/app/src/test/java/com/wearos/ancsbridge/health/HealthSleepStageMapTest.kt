package com.wearos.ancsbridge.health

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * Health Connect sleep stage codes -> wire stage (HealthTlv.SLEEP_*).
 * Codes 5/6/7 are the contract values (deep/REM/awake).
 */
class HealthSleepStageMapTest {

    @Test
    fun deepRemAndAwakeMapToWireStages() {
        assertEquals(HealthTlv.SLEEP_AWAKE, mapSleepStage(3))
        assertEquals(HealthTlv.SLEEP_LIGHT, mapSleepStage(4))
        assertEquals(HealthTlv.SLEEP_DEEP, mapSleepStage(5))
        assertEquals(HealthTlv.SLEEP_REM, mapSleepStage(6))
        assertEquals(HealthTlv.SLEEP_AWAKE, mapSleepStage(7))
    }

    @Test
    fun unknownStageCodesAreSkipped() {
        assertNull(mapSleepStage(0))
        assertNull(mapSleepStage(2)) // generic sleeping has no measured stage
        assertNull(mapSleepStage(99))
        assertNull(mapSleepStage(-1))
    }
}
