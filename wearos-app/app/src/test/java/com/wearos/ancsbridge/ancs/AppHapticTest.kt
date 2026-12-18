package com.wearos.ancsbridge.ancs

import org.junit.Assert.assertEquals
import org.junit.Test

class AppHapticTest {

    @Test
    fun `haptic cycles default, short, double, off`() {
        assertEquals(AppHaptic.SHORT, AppHaptic.DEFAULT.next())
        assertEquals(AppHaptic.DOUBLE, AppHaptic.SHORT.next())
        assertEquals(AppHaptic.OFF, AppHaptic.DOUBLE.next())
        assertEquals(AppHaptic.DEFAULT, AppHaptic.OFF.next())
    }

    @Test
    fun `known names parse exactly`() {
        assertEquals(AppHaptic.DEFAULT, AppHaptic.fromName("DEFAULT"))
        assertEquals(AppHaptic.SHORT, AppHaptic.fromName("SHORT"))
        assertEquals(AppHaptic.DOUBLE, AppHaptic.fromName("DOUBLE"))
        assertEquals(AppHaptic.OFF, AppHaptic.fromName("OFF"))
    }

    @Test
    fun `unknown, lowercase or missing names fall back to default`() {
        assertEquals(AppHaptic.DEFAULT, AppHaptic.fromName(null))
        assertEquals(AppHaptic.DEFAULT, AppHaptic.fromName("short"))
        assertEquals(AppHaptic.DEFAULT, AppHaptic.fromName(""))
        assertEquals(AppHaptic.DEFAULT, AppHaptic.fromName("bogus"))
    }
}
