package com.wearos.ancsbridge.ancs

import com.wearos.ancsbridge.ble.AncsConstants
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class NotificationPolicyTest {

    private val nonCall = AncsConstants.CATEGORY_SOCIAL
    private val calls = listOf(
        AncsConstants.CATEGORY_INCOMING_CALL,
        AncsConstants.CATEGORY_MISSED_CALL,
        AncsConstants.CATEGORY_ACTIVE_CALL
    )

    @Test
    fun `calls ignore block, silent and ancs flags`() {
        for (mode in AppAlertMode.entries) {
            for (flag in listOf(false, true)) {
                for (category in calls) {
                    assertEquals(
                        AlertDecision(display = true, silent = false, recordHistory = true),
                        NotificationPolicy.decide(mode, flag, category)
                    )
                }
            }
        }
    }

    @Test
    fun `block hides non-call notifications and keeps no history`() {
        assertEquals(
            AlertDecision(display = false, silent = false, recordHistory = false),
            NotificationPolicy.decide(AppAlertMode.BLOCK, ancsSilentFlag = false, categoryId = nonCall)
        )
        assertEquals(
            AlertDecision(display = false, silent = false, recordHistory = false),
            NotificationPolicy.decide(AppAlertMode.BLOCK, ancsSilentFlag = true, categoryId = nonCall)
        )
    }

    @Test
    fun `silent always displays silently and records history`() {
        for (flag in listOf(false, true)) {
            assertEquals(
                AlertDecision(display = true, silent = true, recordHistory = true),
                NotificationPolicy.decide(AppAlertMode.SILENT, flag, nonCall)
            )
        }
    }

    @Test
    fun `allow follows the ancs silent flag`() {
        assertEquals(
            AlertDecision(display = true, silent = false, recordHistory = true),
            NotificationPolicy.decide(AppAlertMode.ALLOW, ancsSilentFlag = false, categoryId = nonCall)
        )
        assertEquals(
            AlertDecision(display = true, silent = true, recordHistory = true),
            NotificationPolicy.decide(AppAlertMode.ALLOW, ancsSilentFlag = true, categoryId = nonCall)
        )
    }

    @Test
    fun `only the silent bit of event flags counts`() {
        assertTrue(NotificationPolicy.isAncsSilent(0x01))
        assertTrue(NotificationPolicy.isAncsSilent(0x03))
        assertFalse(NotificationPolicy.isAncsSilent(0x00))
        // 0x18 = important | pre-existing; must not be read as silent
        assertFalse(NotificationPolicy.isAncsSilent(0x18))
        assertFalse(NotificationPolicy.isAncsSilent(0x1e))
    }

    @Test
    fun `call categories are exactly incoming, missed and active`() {
        assertTrue(calls.all { NotificationPolicy.isCallCategory(it) })
        assertFalse(NotificationPolicy.isCallCategory(AncsConstants.CATEGORY_VOICEMAIL))
        assertFalse(NotificationPolicy.isCallCategory(AncsConstants.CATEGORY_OTHER))
    }

    @Test
    fun `alert mode cycles allow, silent, block`() {
        assertEquals(AppAlertMode.SILENT, AppAlertMode.ALLOW.next())
        assertEquals(AppAlertMode.BLOCK, AppAlertMode.SILENT.next())
        assertEquals(AppAlertMode.ALLOW, AppAlertMode.BLOCK.next())
    }

    @Test
    fun `unknown or missing stored mode falls back to allow`() {
        assertEquals(AppAlertMode.BLOCK, AppAlertMode.fromName("BLOCK"))
        assertEquals(AppAlertMode.SILENT, AppAlertMode.fromName("SILENT"))
        assertEquals(AppAlertMode.ALLOW, AppAlertMode.fromName(null))
        assertEquals(AppAlertMode.ALLOW, AppAlertMode.fromName("block"))
        assertEquals(AppAlertMode.ALLOW, AppAlertMode.fromName("bogus"))
    }

    @Test
    fun `preview hides non-empty bodies only`() {
        assertEquals(NotificationPreview.HIDDEN_BODY, NotificationPreview.body(true, "Synthetic body"))
        assertEquals("Synthetic body", NotificationPreview.body(false, "Synthetic body"))
        assertEquals("", NotificationPreview.body(true, ""))
    }
}
