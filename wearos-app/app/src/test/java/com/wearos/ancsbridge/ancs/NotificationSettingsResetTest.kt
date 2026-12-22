package com.wearos.ancsbridge.ancs

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Synthetic app identifiers only. Resetting one app must not touch other apps or global settings. */
class NotificationSettingsResetTest {

    private val history = listOf(
        HistoryEntry(
            uid = 1L,
            appId = "synthetic.app.alpha",
            appName = "Synthetic Alpha",
            title = "Synthetic title",
            body = "Synthetic body",
            timeMs = 1_000L
        )
    )

    @Test
    fun `history removal is local and idempotent`() {
        val buffer = NotificationHistory()
        val second = history.single().copy(uid = 2)
        buffer.add(history.single())
        buffer.add(second)
        assertTrue(buffer.remove(1L))
        assertFalse(buffer.remove(1L))
        assertEquals(listOf(second), buffer.snapshot())
    }

    private fun state(): NotificationSettingsState = NotificationSettingsState(
        modes = mapOf(
            "synthetic.app.alpha" to AppAlertMode.SILENT,
            "synthetic.app.beta" to AppAlertMode.BLOCK
        ),
        knownApps = mapOf(
            "synthetic.app.alpha" to "Synthetic Alpha",
            "synthetic.app.beta" to "Synthetic Beta"
        ),
        historyEnabled = true,
        hidePreview = true,
        history = history,
        favorites = setOf("synthetic.app.alpha", "synthetic.app.beta"),
        mutedUntil = mapOf("synthetic.app.alpha" to 9_999_999_999L),
        haptics = mapOf("synthetic.app.alpha" to AppHaptic.DOUBLE),
        grouped = true,
        quietHours = QuietHours()
    )

    @Test
    fun `reset removes mode, favorite, mute and haptic for the app`() {
        val reset = state().resetApp("synthetic.app.alpha")

        assertFalse("synthetic.app.alpha" in reset.modes)
        assertFalse("synthetic.app.alpha" in reset.favorites)
        assertFalse("synthetic.app.alpha" in reset.mutedUntil)
        assertFalse("synthetic.app.alpha" in reset.haptics)
        assertFalse("synthetic.app.alpha" in reset.knownApps)
    }

    @Test
    fun `reset keeps other apps settings untouched`() {
        val before = state()
        val reset = before.resetApp("synthetic.app.alpha")

        assertEquals(AppAlertMode.BLOCK, reset.modes["synthetic.app.beta"])
        assertEquals(setOf("synthetic.app.beta"), reset.favorites)
        assertEquals("Synthetic Beta", reset.knownApps["synthetic.app.beta"])
        assertEquals(before.haptics.filterKeys { it != "synthetic.app.alpha" }, reset.haptics)
        assertEquals(before.mutedUntil.filterKeys { it != "synthetic.app.alpha" }, reset.mutedUntil)
    }

    @Test
    fun `reset leaves history and global settings alone`() {
        val before = state()
        val reset = before.resetApp("synthetic.app.alpha")

        assertEquals(before.history, reset.history)
        assertTrue(reset.historyEnabled)
        assertTrue(reset.hidePreview)
        assertTrue(reset.grouped)
        assertEquals(before.quietHours, reset.quietHours)
    }

    @Test
    fun `reset of an unknown app is a no-op`() {
        val before = state()
        assertEquals(before, before.resetApp("synthetic.app.unknown"))
    }
}
