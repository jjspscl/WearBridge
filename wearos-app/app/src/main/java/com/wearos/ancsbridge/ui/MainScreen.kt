package com.wearos.ancsbridge.ui

import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.Message
import androidx.compose.material.icons.rounded.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.navigation3.runtime.entryProvider
import androidx.navigation3.ui.NavDisplay
import androidx.wear.compose.foundation.lazy.*
import androidx.wear.compose.material3.*
import androidx.wear.compose.navigation3.rememberSwipeDismissableSceneStrategy
import com.wearos.ancsbridge.ancs.NotificationSettingsScreen
import com.wearos.ancsbridge.health.HealthChart
import com.wearos.ancsbridge.health.HealthDetailScreen
import com.wearos.ancsbridge.health.HealthHubScreen
import com.wearos.ancsbridge.model.ConnectionState
import com.wearos.ancsbridge.tools.ToolsScreen
import com.wearos.ancsbridge.viewmodel.MainViewModel

@Composable
private fun Menu(title: String, action: String? = null, run: () -> Unit = {},
                 content: TransformingLazyColumnScope.() -> Unit) {
    val state = rememberTransformingLazyColumnState()
    val list: @Composable BoxScope.(PaddingValues) -> Unit = { padding ->
        TransformingLazyColumn(state = state, contentPadding = padding,
            modifier = Modifier.fillMaxSize().padding(horizontal = 10.dp)) {
            item { ListHeader { Text(title) } }
            content()
        }
    }
    if (action == null) ScreenScaffold(scrollState = state, content = list)
    else ScreenScaffold(scrollState = state, edgeButton = {
        EdgeButton(onClick = run) { Text(action) }
    }, content = list)
}

@Composable
private fun Note(text: String) {
    Text(text, textAlign = TextAlign.Center, style = MaterialTheme.typography.bodyMedium,
        modifier = Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 4.dp))
}

@Composable
fun StartupPermissionScreen(openSettings: () -> Unit) {
    AppScaffold {
        Menu("WearBridge", "App settings", openSettings) {
            item { Note("Allow Nearby devices and Notifications to connect to your iPhone.") }
        }
    }
}

@Composable
fun MainScreen(viewModel: MainViewModel, onPairWithoutApp: () -> Unit, initialPage: String = "home",
               onRequestHealth: () -> Unit, onBattery: () -> Unit) {
    var page by rememberSaveable { mutableStateOf(initialPage) }
    val healthDetail = page != "health_hub" && page.startsWith("health_")
    val back = { page = if (healthDetail) "health_hub" else "home" }
    AppScaffold {
        NavDisplay(
            backStack = when {
                page == "home" -> listOf("home")
                healthDetail -> listOf("home", "health_hub", page)
                else -> listOf("home", page)
            },
            onBack = back,
            sceneStrategies = listOf(rememberSwipeDismissableSceneStrategy<String>()),
            entryProvider = entryProvider<String> {
                entry("home") { Home(viewModel) { page = it } }
                entry("pair") { Pair(viewModel, onPairWithoutApp, back) }
                for (tool in listOf("camera", "find", "tools")) {
                    entry(tool) { ToolsScreen(tool, back) }
                }
                entry("alerts") { LocalActions { NotificationSettingsScreen(back) } }
                entry("replies") { CallReplySettings(back) }
                entry("battery") {
                    Menu("Background access", "Review", onBattery) {
                        item { Note("If alerts stop when the screen is off, allow WearBridge to run in the background. This may increase battery use.") }
                    }
                }
                entry("status") { DeviceStatusScreen(viewModel, back) }
                entry("health") {
                    Menu("Health access", "Review", onRequestHealth) {
                        item { Note("Physical activity allows motion totals and sleep detection on supported watches. Detected sleep has no stages.") }
                        item { Note("Heart rate needs sensor access, including in the background. Stages and workouts require Health Connect. All health permissions are optional.") }
                    }
                }
                entry("health_hub") {
                    val ready by viewModel.healthControlReady.collectAsStateWithLifecycle()
                    HealthHubScreen(
                        syncReady = ready,
                        onBack = back,
                        onOpen = { chart -> page = "health_${chart.name}" },
                        onAccess = { page = "health" },
                        onSyncStatus = { page = "status" },
                    )
                }
                for (chart in HealthChart.entries) {
                    entry("health_${chart.name}") { HealthDetailScreen(chart) { page = "health_hub" } }
                }
                entry("sleep") { HealthDetailScreen(HealthChart.SLEEP, back) }
                entry("clear") {
                    Menu("Clear alerts?") {
                        item { Note("Remove alerts on this watch only.") }
                        item { Button(onClick = { viewModel.clearAllNotifications(); back() }) { Text("Clear alerts") } }
                        item { FilledTonalButton(onClick = back) { Text("Cancel") } }
                    }
                }
                entry("disconnect") {
                    Menu("Disconnect?") {
                        item { Note("Notifications and sync will pause until you reconnect.") }
                        item { Button(onClick = { viewModel.disconnect(); back() }) { Text("Disconnect") } }
                        item { FilledTonalButton(onClick = back) { Text("Cancel") } }
                    }
                }
            }
        )
    }
}

@Composable
private fun Home(model: MainViewModel, open: (String) -> Unit) {
    val state by model.connectionState.collectAsStateWithLifecycle()
    val blocked by model.healthMtuBlocked.collectAsStateWithLifecycle()
    val online = state is ConnectionState.Connected
    val busy = state is ConnectionState.Bonding || state is ConnectionState.Connecting
    val paired = !online && !busy && model.hasBondedIPhone()
    val primary = when {
        online || busy -> null
        paired -> "Reconnect"
        else -> "Pair iPhone"
    }
    Menu("WearBridge") {
        item {
            Note(when (val current = state) {
                is ConnectionState.Connected -> "${current.deviceName ?: "iPhone"} · Connected"
                is ConnectionState.Bonding -> "Confirm pairing on iPhone"
                is ConnectionState.Connecting -> "Connecting…"
                else -> if (paired) "iPhone offline" else "No iPhone paired"
            })
        }
        if (online && blocked) item { Note("Some records are waiting for a larger Bluetooth packet. Reconnect to retry.") }
        fun link(route: String, name: String, image: ImageVector) {
            item {
                FilledTonalButton(onClick = { open(route) }, modifier = Modifier.fillMaxWidth(),
                    icon = { Icon(image, contentDescription = null) }) { Text(name) }
            }
        }
        if (primary != null) item {
            Button(onClick = { if (paired) model.startService() else open("pair") },
                modifier = Modifier.fillMaxWidth()) { Text(primary) }
        }
        link("status", "Device status", Icons.Rounded.PhoneIphone)
        link("camera", "Camera", Icons.Rounded.CameraAlt)
        link("find", "Find phone", Icons.Rounded.RingVolume)
        link("tools", "All tools", Icons.Rounded.Build)
        link("alerts", "Notifications", Icons.Rounded.Notifications)
        link("replies", "Call replies", Icons.AutoMirrored.Rounded.Message)
        link("health_hub", "Health", Icons.Rounded.Favorite)
        link("health", "Health access", Icons.Rounded.Favorite)
        link("battery", "Background access", Icons.Rounded.BatteryFull)
        if (paired) link("pair", "Pair another", Icons.Rounded.Add)
        if (online) {
            link("clear", "Clear alerts", Icons.Rounded.ClearAll)
            link("disconnect", "Disconnect", Icons.Rounded.LinkOff)
        }
    }
}

@Composable
private fun Pair(model: MainViewModel, withoutApp: () -> Unit, back: () -> Unit) {
    val state by model.connectionState.collectAsStateWithLifecycle()
    val scanning by model.isScanning.collectAsStateWithLifecycle()
    val status by model.scanStatus.collectAsStateWithLifecycle()
    LaunchedEffect(state) { if (state is ConnectionState.Connected) back() }
    DisposableEffect(model) { onDispose { model.stopScan() } }
    Menu("Pair iPhone") {
        when (state) {
            is ConnectionState.Connecting -> item { Note("Connecting…") }
            is ConnectionState.Bonding -> item { Note("Accept the pairing request on your iPhone.") }
            else -> {
                item { Note("Open Add Watch in WearBridge on your iPhone.") }
                if (status.isNotBlank()) item { Note(status) }
                item {
                    Button(onClick = { if (scanning) model.stopScan() else model.scanAndConnect() }) {
                        Text(if (scanning) "Stop scanning" else "Start scanning")
                    }
                }
                if (!scanning) item { FilledTonalButton(onClick = withoutApp) { Text("Pair without app") } }
            }
        }
    }
}
