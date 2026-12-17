package com.wearos.ancsbridge.health

import org.junit.Assert.*
import org.junit.Test

class GalaxyTest {
    @Test fun cumulativeReadings() {
        val c = DailyCounter()
        assertNull(c.update(15.0, 10, 1))
        assertNull(c.update(15.0, 11, 1))
        assertNull(c.update(50.0, 8, 1))
        assertEquals(DailyCounter.Delta(5, 11, 12), c.update(20.0, 12, 1))
        assertNull(c.update(13.0, 13, 1))
        assertNull(c.update(20.0, 14, 1))
        assertNull(c.update(0.0, 15, 2))
        assertEquals(1L, c.update(1.2, 16, 2)?.count)
    }
    @Test fun swiftFixtures() {
        for (r in listOf(HealthTlv.Floors(7, 8500, 100, 200), HealthTlv.DistanceCm(7, 8500, 100, 200))) {
            val bytes = HealthTlv.encodeRecord(r)
            assertEquals(31, bytes.size)
            assertEquals(r, HealthTlv.decodeBatch(byteArrayOf(1) + bytes).single())
        }
    }
}
