package com.wearos.ancsbridge.ancs

import com.wearos.ancsbridge.ble.AncsConstants
import org.junit.Assert.assertEquals
import org.junit.Test

class NotificationPolicyDecideTest {

    private val social = AncsConstants.CATEGORY_SOCIAL
    private val missedCall = AncsConstants.CATEGORY_MISSED_CALL

    private val shown = AlertDecision(display = true, silent = false, recordHistory = true)
    private val shownSilent = AlertDecision(display = true, silent = true, recordHistory = true)
    private val hidden = AlertDecision(display = false, silent = false, recordHistory = false)

    @Test
    fun `missed call ignores block, quiet and mute`() {
        for (mode in AppAlertMode.entries) {
            assertEquals(
                shown,
                NotificationPolicy.decide(
                    mode, ancsSilentFlag = true, categoryId = missedCall,
                    quiet = true, favorite = false, mutedUntil = 100L, now = 50L
                )
            )
        }
    }

    @Test
    fun `block wins over favorite and quiet for non-calls`() {
        assertEquals(
            hidden,
            NotificationPolicy.decide(
                AppAlertMode.BLOCK, ancsSilentFlag = false, categoryId = social,
                quiet = false, favorite = true, mutedUntil = 0L, now = 0L
            )
        )
        assertEquals(
            hidden,
            NotificationPolicy.decide(
                AppAlertMode.BLOCK, ancsSilentFlag = false, categoryId = social,
                quiet = true, favorite = true, mutedUntil = 0L, now = 0L
            )
        )
    }

    @Test
    fun `favorite bypasses quiet hours only`() {
        assertEquals(
            shown,
            NotificationPolicy.decide(
                AppAlertMode.ALLOW, ancsSilentFlag = false, categoryId = social,
                quiet = true, favorite = true
            )
        )
        assertEquals(
            shownSilent,
            NotificationPolicy.decide(
                AppAlertMode.ALLOW, ancsSilentFlag = false, categoryId = social,
                quiet = true, favorite = false
            )
        )
    }

    @Test
    fun `favorite does not bypass an active mute`() {
        assertEquals(
            shownSilent,
            NotificationPolicy.decide(
                AppAlertMode.ALLOW, ancsSilentFlag = false, categoryId = social,
                favorite = true, mutedUntil = 100L, now = 50L
            )
        )
    }

    @Test
    fun `mute deadline is exclusive at the exact instant`() {
        assertEquals(
            shownSilent,
            NotificationPolicy.decide(
                AppAlertMode.ALLOW, ancsSilentFlag = false, categoryId = social,
                mutedUntil = 100L, now = 99L
            )
        )
        assertEquals(
            shown,
            NotificationPolicy.decide(
                AppAlertMode.ALLOW, ancsSilentFlag = false, categoryId = social,
                mutedUntil = 100L, now = 100L
            )
        )
    }

    @Test
    fun `default mute of zero never silences`() {
        assertEquals(
            shown,
            NotificationPolicy.decide(AppAlertMode.ALLOW, ancsSilentFlag = false, categoryId = social, now = 0L)
        )
    }

    @Test
    fun `silent mode stays silent regardless of quiet or favorite`() {
        assertEquals(
            shownSilent,
            NotificationPolicy.decide(
                AppAlertMode.SILENT, ancsSilentFlag = false, categoryId = social,
                quiet = true, favorite = true
            )
        )
    }
}
