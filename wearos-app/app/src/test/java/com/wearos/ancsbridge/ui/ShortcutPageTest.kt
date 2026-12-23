package com.wearos.ancsbridge.ui

import com.wearos.ancsbridge.model.ConnectionState
import com.wearos.ancsbridge.tools.ToolsPages
import org.junit.Assert.assertEquals
import org.junit.Test

class ShortcutPageTest {

    @Test fun `short link labels exclude device names and error details`() {
        val states = listOf(
            ConnectionState.Connected("Synthetic"), ConnectionState.Connecting("Synthetic"),
            ConnectionState.Bonding("Synthetic"), ConnectionState.Scanning,
            ConnectionState.Disconnected("Synthetic"), ConnectionState.Error("Synthetic"), ConnectionState.Idle
        )
        assertEquals(listOf("Linked", "Linking", "Linking", "Linking", "Off", "Off", "Idle"),
            states.map(ToolsPages::linkLabel))
    }

    @Test
    fun `exact known pages are kept`() {
        assertEquals("camera", shortcutPage("camera", legacyTools = false))
        assertEquals("find", shortcutPage("find", legacyTools = false))
        assertEquals("status", shortcutPage("status", legacyTools = false))
        assertEquals("health_hub", shortcutPage("health_hub", legacyTools = false))
        assertEquals("sleep", shortcutPage("sleep", legacyTools = false))
    }

    @Test
    fun `explicit page wins over legacy flag`() {
        assertEquals("camera", shortcutPage("camera", legacyTools = true))
        assertEquals("status", shortcutPage("status", legacyTools = true))
    }

    @Test
    fun `missing page with legacy flag opens tools`() {
        assertEquals("tools", shortcutPage(null, legacyTools = true))
    }

    @Test
    fun `missing page without legacy flag opens home`() {
        assertEquals("home", shortcutPage(null, legacyTools = false))
    }

    @Test
    fun `unknown or non-exact pages fall back to home`() {
        assertEquals("home", shortcutPage("", legacyTools = false))
        assertEquals("home", shortcutPage("Camera", legacyTools = false))
        assertEquals("home", shortcutPage(" find", legacyTools = false))
        assertEquals("home", shortcutPage("find ", legacyTools = false))
        assertEquals("home", shortcutPage("settings", legacyTools = false))
        assertEquals("home", shortcutPage("home", legacyTools = false))
    }

    @Test
    fun `tools is not an accepted explicit page`() {
        assertEquals("home", shortcutPage("tools", legacyTools = false))
        assertEquals("home", shortcutPage("tools", legacyTools = true))
    }
}
