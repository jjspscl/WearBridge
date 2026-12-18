package com.wearos.ancsbridge.ancs

import com.wearos.ancsbridge.ble.AncsConstants

enum class AppHaptic {
    DEFAULT, SHORT, DOUBLE, OFF;

    fun next(): AppHaptic = entries[(ordinal + 1) % entries.size]

    companion object {
        fun fromName(name: String?): AppHaptic = entries.firstOrNull { it.name == name } ?: DEFAULT
    }
}

/** Local wall-clock minutes. End is exclusive, including for overnight windows. */
data class QuietHours(val enabled: Boolean = false, val startMinute: Int = 1320, val endMinute: Int = 420) {
    fun contains(minute: Int): Boolean {
        if (!enabled || minute !in 0..1439 || startMinute !in 0..1439 || endMinute !in 0..1439) return false
        return if (startMinute <= endMinute) minute in startMinute until endMinute
        else minute >= startMinute || minute < endMinute
    }
}

/** Per-app alert setting chosen on the watch. Calls are never affected by it. */
enum class AppAlertMode {
    /** Display with the normal alert, unless the iPhone sent the ANCS silent flag. */
    ALLOW,
    /** Display, but no sound or vibration. */
    SILENT,
    /** Not displayed and not kept in history. */
    BLOCK;

    /** Cycle order used by the settings screen: ALLOW -> SILENT -> BLOCK -> ALLOW. */
    fun next(): AppAlertMode = entries[(ordinal + 1) % entries.size]

    companion object {
        fun fromName(name: String?): AppAlertMode =
            entries.firstOrNull { it.name == name } ?: ALLOW
    }
}

/**
 * What to do with a notification that is not a call.
 * @property display post the Android notification
 * @property silent set Notification.setSilent(true): no sound and no vibration
 * @property recordHistory keep it in the session-only history (if history is enabled)
 */
data class AlertDecision(
    val display: Boolean,
    val silent: Boolean,
    val recordHistory: Boolean
)

object NotificationPolicy {

    /** Calls keep their existing behaviour regardless of per-app mode. */
    private val callCategories = setOf(
        AncsConstants.CATEGORY_INCOMING_CALL,
        AncsConstants.CATEGORY_MISSED_CALL,
        AncsConstants.CATEGORY_ACTIVE_CALL
    )

    fun isCallCategory(categoryId: Int): Boolean = categoryId in callCategories

    fun isAncsSilent(eventFlags: Int): Boolean =
        eventFlags and AncsConstants.EVENT_FLAG_SILENT != 0

    fun decide(
        mode: AppAlertMode, ancsSilentFlag: Boolean, categoryId: Int,
        quiet: Boolean = false, favorite: Boolean = false, mutedUntil: Long = 0L, now: Long = 0L
    ): AlertDecision {
        if (isCallCategory(categoryId)) {
            return AlertDecision(display = true, silent = false, recordHistory = true)
        }
        return when (mode) {
            AppAlertMode.BLOCK -> AlertDecision(display = false, silent = false, recordHistory = false)
            AppAlertMode.SILENT -> AlertDecision(display = true, silent = true, recordHistory = true)
            AppAlertMode.ALLOW -> AlertDecision(
                display = true, silent = ancsSilentFlag || now < mutedUntil || (quiet && !favorite), recordHistory = true
            )
        }
    }
}

/** Hides message bodies when the preview toggle is on. Sender/app name stay visible. */
object NotificationPreview {
    const val HIDDEN_BODY = "New message"

    fun body(hidePreview: Boolean, body: String): String =
        if (hidePreview && body.isNotEmpty()) HIDDEN_BODY else body
}
