package com.wearos.ancsbridge.ui

import android.content.ActivityNotFoundException
import android.content.Intent
import android.provider.Settings
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.wear.compose.foundation.lazy.ScalingLazyColumn
import androidx.wear.compose.foundation.lazy.rememberScalingLazyListState
import androidx.wear.compose.material3.Button
import androidx.wear.compose.material3.ButtonDefaults
import androidx.wear.compose.material3.ListHeader
import androidx.wear.compose.material3.ScreenScaffold
import androidx.wear.compose.material3.Text
import com.wearos.ancsbridge.model.ConnectionState
import com.wearos.ancsbridge.viewmodel.MainViewModel

private val Muted = Color(0xFF9CA3AF)
private val Good = Color(0xFF34D399)
private val Warn = Color(0xFFFBBF24)
private val CardBg = Color(0xFF1F2937)
private val ButtonBg = Color(0xFF374151)

/**
 * Device Status: truthful link, health readiness, local battery and buffered health rows.
 * Sync Now only reaches a live, negotiated session; offline never claims a sync happened.
 * Battery and pending rows are lifecycle-aware flows: collected only while the screen is started.
 * Manual Refresh and Sync Now re-key the flows to re-read immediately.
 */
@Composable
fun DeviceStatusScreen(viewModel: MainViewModel, onBack: () -> Unit) {
    val connectionState by viewModel.connectionState.collectAsStateWithLifecycle()
    val healthReady by viewModel.healthControlReady.collectAsStateWithLifecycle()

    var refreshKey by remember { mutableIntStateOf(0) }
    var syncMessage by remember { mutableStateOf<String?>(null) }
    var btSettingsFailed by remember { mutableStateOf(false) }

    val pendingFlow = remember(viewModel, refreshKey) { viewModel.observeBufferedHealthCount() }
    val batteryFlow = remember(viewModel, refreshKey) { viewModel.observeWatchBattery() }
    // Null = not loaded yet; Reading(null) = unavailable.
    val pendingReading by pendingFlow.collectAsStateWithLifecycle<MainViewModel.Reading<Int>?>(initialValue = null)
    val batteryReading by batteryFlow.collectAsStateWithLifecycle<MainViewModel.Reading<MainViewModel.WatchBattery>?>(initialValue = null)

    val connected = connectionState is ConnectionState.Connected
    val connecting = connectionState is ConnectionState.Connecting || connectionState is ConnectionState.Bonding
    val bonded = viewModel.hasBondedIPhone()
    val context = LocalContext.current
    val listState = rememberScalingLazyListState()

    ScreenScaffold(scrollState = listState) { contentPadding ->
        ScalingLazyColumn(
            state = listState,
            contentPadding = contentPadding,
            modifier = Modifier.fillMaxSize(),
            horizontalAlignment = Alignment.CenterHorizontally
        ) {
            item { ListHeader { Text("Device Status") } }

            // Link card
            item {
                val (title, detail, color) = when {
                    connected -> Triple(
                        "Connected to ${(connectionState as ConnectionState.Connected).deviceName ?: "iPhone"}",
                        if (healthReady) "Health sync link ready" else "Waiting for health link",
                        if (healthReady) Good else Warn
                    )
                    connecting -> Triple("Connecting…", "Link is being set up", Warn)
                    connectionState is ConnectionState.Error ->
                        Triple("Offline", (connectionState as ConnectionState.Error).message, Warn)
                    connectionState is ConnectionState.Disconnected ->
                        Triple("Offline", (connectionState as ConnectionState.Disconnected).reason ?: "iPhone not in range", Warn)
                    else -> Triple("Offline", "No active iPhone link", Muted)
                }
                StatusCard("Link", title, detail, color)
            }

            // Paired iPhone card
            item {
                val name = (connectionState as? ConnectionState.Connected)?.deviceName
                StatusCard(
                    "Paired iPhone",
                    when {
                        name != null -> name
                        bonded -> "Paired"
                        else -> "Not paired"
                    },
                    if (bonded) "Bluetooth pairing on this watch" else "Pair from Home",
                    if (bonded) Good else Muted
                )
            }

            // Local battery card
            item {
                val text = when (val r = batteryReading) {
                    null -> "Checking…"
                    else -> r.value?.let { "${it.percent}%" + if (it.charging) ", charging" else "" } ?: "Unavailable"
                }
                StatusCard("Watch battery", text, null, Muted)
            }

            // Buffered health rows card
            item {
                val text = when (val r = pendingReading) {
                    null -> "Checking…"
                    else -> r.value?.let { "$it buffered (incl. held)" } ?: "Unavailable"
                }
                StatusCard("Health records", text, null, Muted)
            }

            // Sync Now (connected session only)
            if (connected) {
                item {
                    Button(
                        onClick = {
                            syncMessage = if (viewModel.requestHealthSync())
                                "Sync requested. Pending rows will be retried."
                            else "Health link not ready. Try again shortly."
                            refreshKey++
                        },
                        enabled = healthReady,
                        modifier = Modifier.fillMaxWidth(0.9f).height(48.dp)
                    ) { Text("Sync Now", fontSize = 13.sp) }
                }
            }

            syncMessage?.let { msg ->
                item {
                    Text(msg, fontSize = 12.sp, color = Muted, textAlign = TextAlign.Center,
                        modifier = Modifier.padding(horizontal = 16.dp))
                }
            }

            // Offline guidance and manual reconnect
            if (!connected && !connecting) {
                item {
                    Text(
                        if (bonded)
                            "Keep iPhone Bluetooth on and in range. Tap Reconnect. If it keeps failing, remove the watch in iPhone Bluetooth settings and pair again."
                        else "No iPhone paired. Tap Pair iPhone on Home.",
                        fontSize = 12.sp, color = Muted, textAlign = TextAlign.Center,
                        modifier = Modifier.padding(horizontal = 16.dp)
                    )
                }
                if (bonded) {
                    item {
                        Button(
                            onClick = { viewModel.startService() },
                            modifier = Modifier.fillMaxWidth(0.9f).height(48.dp)
                        ) { Text("Reconnect", fontSize = 13.sp) }
                    }
                }
            }

            // Bluetooth settings link. Falls back to guidance when no settings activity resolves.
            item {
                Button(
                    onClick = {
                        btSettingsFailed = !openBluetoothSettings(context)
                    },
                    modifier = Modifier.fillMaxWidth(0.9f).height(48.dp),
                    colors = ButtonDefaults.buttonColors(containerColor = ButtonBg)
                ) { Text("Bluetooth settings", fontSize = 13.sp) }
            }
            if (btSettingsFailed) {
                item {
                    Text(
                        "Open Settings › Bluetooth on this watch.",
                        fontSize = 12.sp, color = Warn, textAlign = TextAlign.Center,
                        modifier = Modifier.padding(horizontal = 16.dp)
                    )
                }
            }

            item {
                Button(
                    onClick = { refreshKey++ },
                    modifier = Modifier.fillMaxWidth(0.9f).height(48.dp),
                    colors = ButtonDefaults.buttonColors(containerColor = ButtonBg)
                ) { Text("Refresh", fontSize = 13.sp) }
            }
            item {
                Button(
                    onClick = onBack,
                    modifier = Modifier.fillMaxWidth(0.9f).height(48.dp),
                    colors = ButtonDefaults.buttonColors(containerColor = ButtonBg)
                ) { Text("Back", fontSize = 13.sp) }
            }
            item { Spacer(modifier = Modifier.height(8.dp)) }
        }
    }
}

/** Opens the watch's Bluetooth settings. Returns false when no activity can handle it. */
private fun openBluetoothSettings(context: android.content.Context): Boolean {
    return try {
        context.startActivity(
            Intent(Settings.ACTION_BLUETOOTH_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        )
        true
    } catch (_: ActivityNotFoundException) {
        false
    } catch (_: SecurityException) {
        false
    }
}

@Composable
private fun StatusCard(title: String, detail: String, detailNote: String?, color: Color) {
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        modifier = Modifier
            .fillMaxWidth(0.9f)
            .padding(vertical = 4.dp)
            .background(CardBg, RoundedCornerShape(16.dp))
            .padding(horizontal = 10.dp, vertical = 8.dp)
    ) {
        Text(title, fontSize = 12.sp, color = Muted, textAlign = TextAlign.Center)
        Text(detail, fontSize = 14.sp, fontWeight = FontWeight.Medium, color = color, textAlign = TextAlign.Center)
        detailNote?.let {
            Text(it, fontSize = 12.sp, color = Muted, textAlign = TextAlign.Center)
        }
    }
}
