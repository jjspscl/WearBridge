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
    val history: List<HistoryEntry>,
    val favorites: Set<String> = emptySet(),
    val mutedUntil: Map<String, Long> = emptyMap(),
    val haptics: Map<String, AppHaptic> = emptyMap(),
    val grouped: Boolean = false,
    val quietHours: QuietHours = QuietHours()
) {
    /**
     * Returns a copy without per-app settings for [appId]: mode, favorite, timed mute and haptic.
     * Known-app entry is removed too. History is left unchanged.
     */
    fun resetApp(appId: String): NotificationSettingsState = copy(
        modes = modes - appId,
        knownApps = knownApps - appId,
        favorites = favorites - appId,
        mutedUntil = mutedUntil - appId,
        haptics = haptics - appId
    )
}

/**
 * Only app identifiers and preferences persist. Display names and history stay in memory.
 * History is opt-in and session-only: in memory, cleared on disconnect and when disabled.
 * Nothing here stores notification content on disk.
 */
object NotificationSettingsStore {

    private const val PREFS = "notification_settings"
    private const val KEY_HIDE_PREVIEW = "hide_preview"
    private const val MODE_PREFIX = "mode:"
    private const val HAPTIC_PREFIX = "haptic:"
    private const val MUTE_PREFIX = "mute:"
    private const val MAX_KNOWN_APPS = 200

    private var prefs: SharedPreferences? = null
    private var notifications: android.app.NotificationManager? = null
    private val modes = mutableMapOf<String, AppAlertMode>()
    private val knownApps = LinkedHashMap<String, String>()
    private val history = NotificationHistory()
    private var historyEnabled = false
    private var hidePreview = false
    private val favorites = mutableSetOf<String>()
    private val mutedUntil = mutableMapOf<String, Long>()
    private val haptics = mutableMapOf<String, AppHaptic>()
    private var grouped = false
    private var quietHours = QuietHours()

    private val _state = MutableStateFlow(snapshotLocked())
    val state: StateFlow<NotificationSettingsState> = _state.asStateFlow()

    /** Loads persisted settings once. Safe to call repeatedly. */
    @Synchronized
    fun init(context: Context) {
        if (prefs != null) return
        val p = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        prefs = p
        notifications = context.applicationContext.getSystemService(android.app.NotificationManager::class.java)
        val now = System.currentTimeMillis()
        val expired = p.edit()
        favorites.addAll(p.getStringSet("favorites", emptySet()).orEmpty())
        for (id in favorites) knownApps[id] = id
        for ((key, value) in p.all) {
            if (key.startsWith(MODE_PREFIX) && value is String) {
                modes[key.removePrefix(MODE_PREFIX)] = AppAlertMode.fromName(value)
                val id = key.removePrefix(MODE_PREFIX)
                knownApps[id] = id
            } else if (key.startsWith(HAPTIC_PREFIX) && value is String) {
                val id = key.removePrefix(HAPTIC_PREFIX)
                haptics[id] = AppHaptic.fromName(value)
                knownApps[id] = id
            } else if (key.startsWith(MUTE_PREFIX) && value is Long) {
                val id = key.removePrefix(MUTE_PREFIX)
                if (value > now) {
                    mutedUntil[id] = value
                    knownApps[id] = id
                } else expired.remove(key)
            }
        }
        expired.apply()
        grouped = p.getBoolean("grouped", false)
        quietHours = QuietHours(p.getBoolean("quiet", false), p.getInt("quiet_start", 1320), p.getInt("quiet_end", 420))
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
        if (mode == AppAlertMode.BLOCK) {
            history.removeApp(appId)
            notifications?.let { AncsService.clearPreviews(it, appId) }
        }
        prefs?.edit()?.putString(MODE_PREFIX + appId, mode.name)?.apply()
        publishLocked()
    }

    @Synchronized
    fun setFavorite(appId: String, enabled: Boolean) {
        if (enabled) favorites.add(appId) else favorites.remove(appId)
        prefs?.edit()?.putStringSet("favorites", favorites.toSet())?.apply()
        publishLocked()
    }

    @Synchronized
    fun setGrouped(enabled: Boolean) {
        grouped = enabled
        prefs?.edit()?.putBoolean("grouped", enabled)?.apply()
        publishLocked()
    }

    @Synchronized
    fun setQuietHours(hours: QuietHours) {
        if (hours.startMinute !in 0..1439 || hours.endMinute !in 0..1439) return
        quietHours = hours
        prefs?.edit()?.putBoolean("quiet", hours.enabled)?.putInt("quiet_start", hours.startMinute)
            ?.putInt("quiet_end", hours.endMinute)?.apply()
        publishLocked()
    }

    @Synchronized
    fun mute(appId: String, minutes: Int) {
        if (minutes !in 0..480) return
        if (minutes == 0) {
            mutedUntil.remove(appId)
            prefs?.edit()?.remove(MUTE_PREFIX + appId)?.apply()
        } else {
            val until = System.currentTimeMillis() + minutes * 60_000L
            mutedUntil[appId] = until
            prefs?.edit()?.putLong(MUTE_PREFIX + appId, until)?.apply()
        }
        publishLocked()
    }

    @Synchronized
    fun setHaptic(appId: String, haptic: AppHaptic) {
        haptics[appId] = haptic
        prefs?.edit()?.putString(HAPTIC_PREFIX + appId, haptic.name)?.apply()
        publishLocked()
    }

    @Synchronized
    fun setHidePreview(hide: Boolean) {
        hidePreview = hide
        if (hide) {
            history.clear()
            notifications?.let { AncsService.clearPreviews(it) }
        }
        prefs?.edit()?.putBoolean(KEY_HIDE_PREVIEW, hide)?.apply()
        publishLocked()
    }

    /** Removes per-app settings (mode, favorite, mute, haptic, name) and keeps history. */
    @Synchronized
    fun resetApp(appId: String) {
        modes.remove(appId)
        knownApps.remove(appId)
        favorites.remove(appId)
        mutedUntil.remove(appId)
        haptics.remove(appId)
        prefs?.edit()
            ?.remove(MODE_PREFIX + appId)
            ?.remove(HAPTIC_PREFIX + appId)
            ?.remove(MUTE_PREFIX + appId)
            ?.putStringSet("favorites", favorites.toSet())
            ?.apply()
        publishLocked()
    }

    /** Removes one history row by [uid] from the in-memory session list only. */
    @Synchronized
    fun removeHistoryEntry(uid: Long, timeMs: Long) {
        if (history.snapshot().none { it.uid == uid && it.timeMs == timeMs }) return
        if (!history.remove(uid)) return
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
        history = history.snapshot(), favorites = favorites.toSet(), mutedUntil = mutedUntil.toMap(),
        haptics = haptics.toMap(), grouped = grouped, quietHours = quietHours
    )

    private fun publishLocked() {
        _state.value = snapshotLocked()
    }
}
