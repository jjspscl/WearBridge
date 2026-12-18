package com.wearos.ancsbridge.ancs

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class QuietHoursTest {

    @Test
    fun `disabled window contains nothing`() {
        val hours = QuietHours(enabled = false, startMinute = 60, endMinute = 120)
        assertFalse(hours.contains(60))
        assertFalse(hours.contains(90))
    }

    @Test
    fun `same-day window includes start and excludes end`() {
        val hours = QuietHours(enabled = true, startMinute = 60, endMinute = 120)
        assertFalse(hours.contains(59))
        assertTrue(hours.contains(60))
        assertTrue(hours.contains(119))
        assertFalse(hours.contains(120))
    }

    @Test
    fun `overnight window wraps midnight with start inclusive and end exclusive`() {
        val hours = QuietHours(enabled = true, startMinute = 1320, endMinute = 420)
        assertFalse(hours.contains(1319))
        assertTrue(hours.contains(1320))
        assertTrue(hours.contains(1439))
        assertTrue(hours.contains(0))
        assertTrue(hours.contains(419))
        assertFalse(hours.contains(420))
        assertFalse(hours.contains(720))
    }

    @Test
    fun `equal start and end is off`() {
        val hours = QuietHours(enabled = true, startMinute = 600, endMinute = 600)
        assertFalse(hours.contains(0))
        assertFalse(hours.contains(600))
        assertFalse(hours.contains(1439))
    }

    @Test
    fun `out of range minutes are never inside`() {
        val hours = QuietHours(enabled = true, startMinute = 0, endMinute = 1439)
        assertFalse(hours.contains(-1))
        assertFalse(hours.contains(1440))
        assertFalse(hours.contains(Int.MIN_VALUE))
        assertFalse(hours.contains(Int.MAX_VALUE))
        assertTrue(hours.contains(0))
        assertTrue(hours.contains(1438))
    }

    @Test
    fun `invalid configured bounds are off`() {
        assertFalse(QuietHours(enabled = true, startMinute = -1, endMinute = 5).contains(0))
        assertFalse(QuietHours(enabled = true, startMinute = 5, endMinute = 1440).contains(10))
    }
}
