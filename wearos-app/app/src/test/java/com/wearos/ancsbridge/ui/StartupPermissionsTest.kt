package com.wearos.ancsbridge.ui

import android.Manifest
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class StartupPermissionsTest {

    @Test
    fun `first launch and update wait for Bluetooth and notifications only`() {
        val required = setOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT,
            Manifest.permission.POST_NOTIFICATIONS)
        assertFalse(canStartBridge { false })
        for (missing in required) {
            assertFalse(canStartBridge { it != missing })
        }
        assertTrue(canStartBridge { it in required })
    }

    @Test
    fun `advertising permission is not required to start the app service`() {
        assertTrue(STARTUP_REQUIRED_PERMISSIONS.contains(Manifest.permission.BLUETOOTH_CONNECT))
        assertTrue(STARTUP_REQUIRED_PERMISSIONS.contains(Manifest.permission.BLUETOOTH_SCAN))
        assertTrue(STARTUP_REQUIRED_PERMISSIONS.contains(Manifest.permission.POST_NOTIFICATIONS))
        assertFalse(STARTUP_REQUIRED_PERMISSIONS.contains(Manifest.permission.BLUETOOTH_ADVERTISE))
    }
}
