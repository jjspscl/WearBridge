package com.wearos.ancsbridge.ancs

import com.wearos.ancsbridge.ble.AncsConstants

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

    fun decide(mode: AppAlertMode, ancsSilentFlag: Boolean, categoryId: Int): AlertDecision {
        if (isCallCategory(categoryId)) {
            return AlertDecision(display = true, silent = false, recordHistory = true)
        }
        return when (mode) {
            AppAlertMode.BLOCK -> AlertDecision(display = false, silent = false, recordHistory = false)
            AppAlertMode.SILENT -> AlertDecision(display = true, silent = true, recordHistory = true)
            AppAlertMode.ALLOW -> AlertDecision(display = true, silent = ancsSilentFlag, recordHistory = true)
        }
    }
}

/** Hides message bodies when the preview toggle is on. Sender/app name stay visible. */
object NotificationPreview {
    const val HIDDEN_BODY = "New message"

    fun body(hidePreview: Boolean, body: String): String =
        if (hidePreview && body.isNotEmpty()) HIDDEN_BODY else body
}
