package com.wearos.ancsbridge.ancs

import android.content.Context
import android.content.SharedPreferences
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/** Snapshot for the settings screen. */
data class NotificationSettingsState(
    val modes: Map<String, AppAlertMode>,
    val knownApps: Map<String, String>,
    val historyEnabled: Boolean,
    val hidePreview: Boolean,
    val history: List<HistoryEntry>
)

/**
 * Per-app modes and the preview toggle are persisted (app IDs and enum names only).
 * History is opt-in and session-only: in memory, cleared on disconnect and when disabled.
 * Nothing here stores notification content on disk.
 */
object NotificationSettingsStore {

    private const val PREFS = "notification_settings"
    private const val KEY_HIDE_PREVIEW = "hide_preview"
    private const val MODE_PREFIX = "mode:"
    private const val MAX_KNOWN_APPS = 200

    private var prefs: SharedPreferences? = null
    private val modes = mutableMapOf<String, AppAlertMode>()
    private val knownApps = LinkedHashMap<String, String>()
    private val history = NotificationHistory()
    private var historyEnabled = false
    private var hidePreview = false

    private val _state = MutableStateFlow(snapshotLocked())
    val state: StateFlow<NotificationSettingsState> = _state.asStateFlow()

    /** Loads persisted settings once. Safe to call repeatedly. */
    @Synchronized
    fun init(context: Context) {
        if (prefs != null) return
        val p = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        prefs = p
        for ((key, value) in p.all) {
            if (key.startsWith(MODE_PREFIX) && value is String) {
                modes[key.removePrefix(MODE_PREFIX)] = AppAlertMode.fromName(value)
                val id = key.removePrefix(MODE_PREFIX)
                knownApps[id] = id
            }
        }
        hidePreview = p.getBoolean(KEY_HIDE_PREVIEW, false)
        publishLocked()
    }

    @Synchronized
    fun modeFor(appId: String): AppAlertMode = modes[appId] ?: AppAlertMode.ALLOW

    @Synchronized
    fun isPreviewHidden(): Boolean = hidePreview

    @Synchronized
    fun isHistoryEnabled(): Boolean = historyEnabled

    /** Remember an app so the settings list can offer it. Stores only its ID and display name. */
    @Synchronized
    fun noteApp(appId: String, displayName: String) {
        if (appId.isEmpty()) return
        if (knownApps[appId] == displayName) return
        knownApps[appId] = displayName
        while (knownApps.size > MAX_KNOWN_APPS) {
            knownApps.remove(knownApps.keys.first())
        }
        publishLocked()
    }

    @Synchronized
    fun setMode(appId: String, mode: AppAlertMode) {
        modes[appId] = mode
        prefs?.edit()?.putString(MODE_PREFIX + appId, mode.name)?.apply()
        publishLocked()
    }

    @Synchronized
    fun setHidePreview(hide: Boolean) {
        hidePreview = hide
        if (hide) history.clear()
        prefs?.edit()?.putBoolean(KEY_HIDE_PREVIEW, hide)?.apply()
        publishLocked()
    }

    /** Turning history off clears it. */
    @Synchronized
    fun setHistoryEnabled(enabled: Boolean) {
        historyEnabled = enabled
        if (!enabled) history.clear()
        publishLocked()
    }

    /** Called on disconnect and service destroy. History is session-only. */
    @Synchronized
    fun clearHistory() {
        if (history.size == 0) return
        history.clear()
        publishLocked()
    }

    /** Records a shown notification when history is enabled. No-op otherwise. */
    @Synchronized
    fun recordShown(entry: HistoryEntry) {
        if (!historyEnabled) return
        history.add(entry)
        publishLocked()
    }

    private fun snapshotLocked() = NotificationSettingsState(
        modes = modes.toMap(),
        knownApps = knownApps.toMap(),
        historyEnabled = historyEnabled,
        hidePreview = hidePreview,
        history = history.snapshot()
    )

    private fun publishLocked() {
        _state.value = snapshotLocked()
    }
}
