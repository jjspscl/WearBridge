package com.wearos.ancsbridge.ancs

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.wear.compose.material3.Button
import androidx.wear.compose.foundation.lazy.ScalingLazyColumn
import androidx.wear.compose.material3.Text

/**
 * Notification settings: per-app Allow/Silent/Block, preview toggle, opt-in session history.
 * Navigation is wired by the caller.
 */
@Composable
fun NotificationSettingsScreen(onBack: () -> Unit) {
    val context = LocalContext.current
    remember(context) { NotificationSettingsStore.init(context) }
    val state by NotificationSettingsStore.state.collectAsState()
    var query by remember(state.historyEnabled) { mutableStateOf("") }
    val results = remember(query, state.history) { filterHistory(state.history, query) }

    ScalingLazyColumn(modifier = Modifier.fillMaxWidth()) {
        item {
            Text("Notifications", modifier = Modifier.padding(8.dp))
        }
        item {
            Button(onClick = { NotificationSettingsStore.setHistoryEnabled(!state.historyEnabled) }) {
                Text("Session history: ${onOff(state.historyEnabled)}")
            }
        }
        item {
            Button(onClick = { NotificationSettingsStore.setHidePreview(!state.hidePreview) }) {
                Text("Hide preview: ${onOff(state.hidePreview)}")
            }
        }
        if (state.historyEnabled) {
            item {
                Button(
                    onClick = { NotificationSettingsStore.clearHistory() },
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Text("Clear history")
                }
            }
            item {
                Text(
                    "Search history",
                    modifier = Modifier.padding(horizontal = 8.dp)
                )
            }
            item {
                BasicTextField(
                    value = query,
                    textStyle = androidx.compose.ui.text.TextStyle(color = androidx.compose.ui.graphics.Color.White),
                    onValueChange = { query = it.take(NotificationHistory.MAX_QUERY_LENGTH) },
                    singleLine = true,
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 8.dp)
                        .background(androidx.compose.ui.graphics.Color(0x22FFFFFF))
                        .padding(8.dp)
                )
            }
            items(results.size) { index ->
                val e = results[index]
                Column(modifier = Modifier.fillMaxWidth().padding(horizontal = 8.dp)) {
                    Text("${e.appName}: ${e.title}")
                    if (e.body.isNotEmpty()) Text(e.body)
                }
            }
        }
        item { Text("Tap an app to change alerts. Calls still come through.") }
        val apps = state.knownApps.entries.toList()
        items(apps.size) { index ->
            val (appId, appName) = apps[index]
            val mode = state.modes[appId] ?: AppAlertMode.ALLOW
            Button(onClick = { NotificationSettingsStore.setMode(appId, mode.next()) }) {
                Text("$appName: ${modeLabel(mode)}")
            }
        }
        item { Button(onClick = onBack) { Text("Back") } }
    }
}

private fun onOff(on: Boolean): String = if (on) "On" else "Off"

internal fun modeLabel(mode: AppAlertMode): String = when (mode) {
    AppAlertMode.ALLOW -> "Allow"
    AppAlertMode.SILENT -> "Silent"
    AppAlertMode.BLOCK -> "Block"
}
