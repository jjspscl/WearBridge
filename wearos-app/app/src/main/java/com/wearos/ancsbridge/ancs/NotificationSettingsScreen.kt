package com.wearos.ancsbridge.ancs

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.key
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.wear.compose.material3.Button
import androidx.wear.compose.foundation.lazy.ScalingLazyColumn
import androidx.wear.compose.foundation.lazy.ScalingLazyListScope
import androidx.wear.compose.material3.Text

/** Internal pages of the notification settings screen. Back is handled inside this file. */
private sealed class SettingsPage {
    object Main : SettingsPage()
    object Apps : SettingsPage()
    data class App(val appId: String) : SettingsPage()
    object History : SettingsPage()
    object Quiet : SettingsPage()
}

private const val MINUTES_PER_DAY = 24 * 60

/**
 * Notification settings with internal pages: main, apps, per-app detail, history, quiet hours.
 * Favorites sort first. Grouping by app is off by default. Back pops one page, then calls [onBack].
 */
@Composable
fun NotificationSettingsScreen(onBack: () -> Unit) {
    val context = LocalContext.current
    remember(context) { NotificationSettingsStore.init(context) }
    val state by NotificationSettingsStore.state.collectAsState()
    var page by remember { mutableStateOf<SettingsPage>(SettingsPage.Main) }
    var query by remember(state.historyEnabled, state.hidePreview, page) { mutableStateOf("") }
    val deadline = (page as? SettingsPage.App)?.let { state.mutedUntil[it.appId] }
    var muted by remember(deadline) { mutableStateOf(deadline?.takeIf { it > System.currentTimeMillis() }) }
    LaunchedEffect(deadline) {
        if (deadline != null) {
            kotlinx.coroutines.delay((deadline - System.currentTimeMillis()).coerceAtLeast(0L))
            muted = null
        }
    }

    val goBack: () -> Unit = {
        when (page) {
            SettingsPage.Main -> onBack()
            is SettingsPage.App -> page = SettingsPage.Apps
            else -> page = SettingsPage.Main
        }
    }
    BackHandler { goBack() }

    key(page) {
        ScalingLazyColumn(modifier = Modifier.fillMaxWidth()) {
            when (val current = page) {
                SettingsPage.Main -> mainPage(state, onOpen = { page = it }, goBack = goBack)
                SettingsPage.Apps -> appsPage(state, onOpen = { page = it }, goBack = goBack)
                is SettingsPage.App -> appPage(state, current.appId, muted, goBack = goBack)
                SettingsPage.History -> historyPage(state, query, onQuery = { query = it }, goBack = goBack)
                SettingsPage.Quiet -> quietPage(state, goBack = goBack)
            }
        }
    }
}

private fun ScalingLazyListScope.mainPage(
    state: NotificationSettingsState,
    onOpen: (SettingsPage) -> Unit,
    goBack: () -> Unit
) {
    item { Text("Notifications", modifier = Modifier.padding(8.dp)) }
    item {
        Button(onClick = { onOpen(SettingsPage.Apps) }, modifier = Modifier.fillMaxWidth()) {
            Text("Apps and alerts")
        }
    }
    item {
        Button(onClick = { onOpen(SettingsPage.History) }, modifier = Modifier.fillMaxWidth()) {
            Text("History")
        }
    }
    item {
        Button(
            onClick = { NotificationSettingsStore.setHistoryEnabled(!state.historyEnabled) },
            modifier = Modifier.fillMaxWidth()
        ) {
            Text("Session history: ${onOff(state.historyEnabled)}")
        }
    }
    item {
        Button(
            onClick = { NotificationSettingsStore.setHidePreview(!state.hidePreview) },
            modifier = Modifier.fillMaxWidth()
        ) {
            Text("Hide preview: ${onOff(state.hidePreview)}")
        }
    }
    item {
        Button(
            onClick = { NotificationSettingsStore.setGrouped(!state.grouped) },
            modifier = Modifier.fillMaxWidth()
        ) {
            Text("Group by app: ${onOff(state.grouped)}")
        }
    }
    item {
        Button(onClick = { onOpen(SettingsPage.Quiet) }, modifier = Modifier.fillMaxWidth()) {
            val q = state.quietHours
            Text("Quiet hours: ${onOff(q.enabled && q.startMinute != q.endMinute)}")
        }
    }
    item { Button(onClick = goBack) { Text("Back") } }
}

private fun ScalingLazyListScope.appsPage(
    state: NotificationSettingsState,
    onOpen: (SettingsPage) -> Unit,
    goBack: () -> Unit
) {
    item { Text("Tap an app to change alerts. Calls still come through.") }
    if (state.knownApps.isEmpty()) item { Text("Apps appear here after their first alert.") }
    val sorted = state.knownApps.entries
        .sortedWith(compareBy({ it.key !in state.favorites }, { it.value.lowercase() }))
    if (state.grouped) {
        val favs = sorted.filter { it.key in state.favorites }
        val others = sorted.filter { it.key !in state.favorites }
        if (favs.isNotEmpty()) {
            item { Text("Favorites", modifier = Modifier.padding(horizontal = 8.dp)) }
            appRows(favs, state, onOpen)
        }
        if (others.isNotEmpty()) {
            item { Text("Other apps", modifier = Modifier.padding(horizontal = 8.dp)) }
            appRows(others, state, onOpen)
        }
    } else {
        appRows(sorted, state, onOpen)
    }
    item { Button(onClick = goBack) { Text("Back") } }
}

private fun ScalingLazyListScope.appRows(
    apps: List<Map.Entry<String, String>>,
    state: NotificationSettingsState,
    onOpen: (SettingsPage) -> Unit
) {
    items(apps.size) { index ->
        val (appId, appName) = apps[index]
        val mode = state.modes[appId] ?: AppAlertMode.ALLOW
        val star = if (appId in state.favorites) "* " else ""
        Button(onClick = { onOpen(SettingsPage.App(appId)) }, modifier = Modifier.fillMaxWidth()) {
            Text("$star$appName: ${modeLabel(mode)}")
        }
    }
}

private fun ScalingLazyListScope.appPage(
    state: NotificationSettingsState,
    appId: String,
    mutedUntil: Long?,
    goBack: () -> Unit
) {
    val appName = state.knownApps[appId] ?: appId
    val mode = state.modes[appId] ?: AppAlertMode.ALLOW
    val isFavorite = appId in state.favorites
    val haptic = state.haptics[appId] ?: AppHaptic.DEFAULT

    item { Text(appName, modifier = Modifier.padding(8.dp)) }
    item {
        Button(
            onClick = { NotificationSettingsStore.setFavorite(appId, !isFavorite) },
            modifier = Modifier.fillMaxWidth()
        ) {
            Text("Favorite: ${onOff(isFavorite)}")
        }
    }
    item {
        Text("Favorites ignore quiet hours only.", modifier = Modifier.padding(horizontal = 8.dp))
    }
    item {
        Button(
            onClick = { NotificationSettingsStore.setMode(appId, mode.next()) },
            modifier = Modifier.fillMaxWidth()
        ) {
            Text("Alerts: ${modeLabel(mode)}")
        }
    }
    if (mutedUntil != null) {
        item {
            Button(
                onClick = { NotificationSettingsStore.mute(appId, 0) },
                modifier = Modifier.fillMaxWidth()
            ) {
                Text("Unmute (until ${timeLabel(mutedUntil)})")
            }
        }
    } else {
        item { Text("Timed mute", modifier = Modifier.padding(horizontal = 8.dp)) }
        for (minutes in listOf(15, 60, 480)) {
            item {
                Button(
                    onClick = { NotificationSettingsStore.mute(appId, minutes) },
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Text("Mute ${muteLabel(minutes)}")
                }
            }
        }
    }
    item {
        Button(
            onClick = { NotificationSettingsStore.setHaptic(appId, haptic.next()) },
            modifier = Modifier.fillMaxWidth()
        ) {
            Text("Haptic: ${hapticLabel(haptic)}")
        }
    }
    item { Text("Watch sound, vibration and Do Not Disturb settings still apply.") }
    item { Button(onClick = goBack) { Text("Back") } }
}

private fun ScalingLazyListScope.historyPage(
    state: NotificationSettingsState,
    query: String,
    onQuery: (String) -> Unit,
    goBack: () -> Unit
) {
    item { Text("History", modifier = Modifier.padding(8.dp)) }
    if (!state.historyEnabled) {
        item { Text("Session history is off. Turn it on from Notifications.") }
    } else {
        item {
            Button(
                onClick = { NotificationSettingsStore.clearHistory() },
                modifier = Modifier.fillMaxWidth()
            ) {
                Text("Clear history")
            }
        }
        item { Text("Search history", modifier = Modifier.padding(horizontal = 8.dp)) }
        item {
            BasicTextField(
                value = query,
                textStyle = androidx.compose.ui.text.TextStyle(color = androidx.compose.ui.graphics.Color.White),
                onValueChange = { onQuery(it.take(NotificationHistory.MAX_QUERY_LENGTH)) },
                singleLine = true,
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 8.dp)
                    .background(androidx.compose.ui.graphics.Color(0x22FFFFFF))
                    .padding(8.dp)
            )
        }
        val results = filterHistory(state.history, query)
        if (state.grouped) {
            val groups = groupHistory(results, state.favorites)
            for (group in groups) {
                item { Text(group.first().appName, modifier = Modifier.padding(horizontal = 8.dp)) }
                historyRows(group)
            }
        } else {
            val flat = results.sortedBy { it.appId !in state.favorites }
            historyRows(flat)
        }
    }
    item { Button(onClick = goBack) { Text("Back") } }
}

private fun ScalingLazyListScope.historyRows(entries: List<HistoryEntry>) {
    items(entries.size) { index ->
        val e = entries[index]
        Column(modifier = Modifier.fillMaxWidth().padding(horizontal = 8.dp)) {
            Text("${e.appName}: ${e.title}")
            if (e.body.isNotEmpty()) Text(e.body)
        }
    }
}

private fun ScalingLazyListScope.quietPage(
    state: NotificationSettingsState,
    goBack: () -> Unit
) {
    val q = state.quietHours
    item { Text("Quiet hours", modifier = Modifier.padding(8.dp)) }
    item {
        Button(
            onClick = { NotificationSettingsStore.setQuietHours(QuietHours(!q.enabled, q.startMinute, q.endMinute)) },
            modifier = Modifier.fillMaxWidth()
        ) {
            Text("Quiet hours: ${onOff(q.enabled)}")
        }
    }
    item { Text("Start ${clockLabel(q.startMinute)}") }
    item {
        timeStepRow(
            prefix = "Start",
            onHour = { delta -> setQuiet(q, startMinute = shiftMinute(q.startMinute, delta * 60)) },
            onMinute = { delta -> setQuiet(q, startMinute = shiftMinute(q.startMinute, delta * 15)) }
        )
    }
    item { Text("End ${clockLabel(q.endMinute)}") }
    item {
        timeStepRow(
            prefix = "End",
            onHour = { delta -> setQuiet(q, endMinute = shiftMinute(q.endMinute, delta * 60)) },
            onMinute = { delta -> setQuiet(q, endMinute = shiftMinute(q.endMinute, delta * 15)) }
        )
    }
    item {
        Text(
            "Equal start and end turns quiet hours off.",
            modifier = Modifier.padding(horizontal = 8.dp)
        )
    }
    item { Button(onClick = goBack) { Text("Back") } }
}

/** Hour and minute stepper buttons for one quiet-hours boundary. */
@Composable
private fun timeStepRow(
    prefix: String,
    onHour: (Int) -> Unit,
    onMinute: (Int) -> Unit
) {
    Column(modifier = Modifier.fillMaxWidth().padding(horizontal = 8.dp)) {
        Button(
            onClick = { onHour(1) },
            modifier = Modifier.fillMaxWidth().semantics { contentDescription = "$prefix hour plus one" }
        ) { Text("Hour +1") }
        Button(
            onClick = { onHour(-1) },
            modifier = Modifier.fillMaxWidth().semantics { contentDescription = "$prefix hour minus one" }
        ) { Text("Hour -1") }
        Button(
            onClick = { onMinute(1) },
            modifier = Modifier.fillMaxWidth().semantics { contentDescription = "$prefix minute plus fifteen" }
        ) { Text("Minute +15") }
        Button(
            onClick = { onMinute(-1) },
            modifier = Modifier.fillMaxWidth().semantics { contentDescription = "$prefix minute minus fifteen" }
        ) { Text("Minute -15") }
    }
}

private fun setQuiet(q: QuietHours, startMinute: Int = q.startMinute, endMinute: Int = q.endMinute) {
    NotificationSettingsStore.setQuietHours(QuietHours(q.enabled, startMinute, endMinute))
}

private fun shiftMinute(minute: Int, delta: Int): Int =
    ((minute + delta) % MINUTES_PER_DAY + MINUTES_PER_DAY) % MINUTES_PER_DAY

private fun clockLabel(minuteOfDay: Int): String =
    "%02d:%02d".format(minuteOfDay / 60, minuteOfDay % 60)

private fun timeLabel(epochMs: Long): String {
    val t = java.time.Instant.ofEpochMilli(epochMs).atZone(java.time.ZoneId.systemDefault()).toLocalTime()
    return "%02d:%02d".format(t.hour, t.minute)
}

private fun muteLabel(minutes: Int): String = when (minutes) {
    60 -> "1 h"
    480 -> "8 h"
    else -> "$minutes min"
}

private fun hapticLabel(haptic: AppHaptic): String = when (haptic) {
    AppHaptic.DEFAULT -> "Default"
    AppHaptic.SHORT -> "Short"
    AppHaptic.DOUBLE -> "Double"
    AppHaptic.OFF -> "Off"
}

private fun onOff(on: Boolean): String = if (on) "On" else "Off"

internal fun modeLabel(mode: AppAlertMode): String = when (mode) {
    AppAlertMode.ALLOW -> "Allow"
    AppAlertMode.SILENT -> "Silent"
    AppAlertMode.BLOCK -> "Block"
}
