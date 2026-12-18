package com.wearos.ancsbridge.ui

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.wear.compose.foundation.lazy.ScalingLazyColumn
import androidx.wear.compose.material3.Button
import androidx.wear.compose.material3.ButtonDefaults
import androidx.wear.compose.material3.ListHeader
import androidx.wear.compose.material3.Text
import com.wearos.ancsbridge.model.ConnectionState
import com.wearos.ancsbridge.viewmodel.MainViewModel

private val Muted = Color(0xFF9CA3AF)
private val Good = Color(0xFF34D399)
private val Warn = Color(0xFFFBBF24)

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

    val pendingFlow = remember(viewModel, refreshKey) { viewModel.observeBufferedHealthCount() }
    val batteryFlow = remember(viewModel, refreshKey) { viewModel.observeWatchBattery() }
    // Null = not loaded yet; Reading(null) = unavailable.
    val pendingReading by pendingFlow.collectAsStateWithLifecycle<MainViewModel.Reading<Int>?>(initialValue = null)
    val batteryReading by batteryFlow.collectAsStateWithLifecycle<MainViewModel.Reading<MainViewModel.WatchBattery>?>(initialValue = null)

    val connected = connectionState is ConnectionState.Connected
    val connecting = connectionState is ConnectionState.Connecting || connectionState is ConnectionState.Bonding

    ScalingLazyColumn(
        modifier = Modifier.fillMaxSize(),
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        item { ListHeader { Text("Device Status") } }

        // Link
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
            StatusLine(title, detail, color)
        }

        // Local battery
        item {
            val text = when (val r = batteryReading) {
                null -> "Checking…"
                else -> r.value?.let { "${it.percent}%" + if (it.charging) ", charging" else "" } ?: "Unavailable"
            }
            StatusLine("Watch battery", text, Muted)
        }

        // Buffered health rows
        item {
            val text = when (val r = pendingReading) {
                null -> "Checking…"
                else -> r.value?.let { "$it buffered (incl. held)" } ?: "Unavailable"
            }
            StatusLine("Health records", text, Muted)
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
                    modifier = Modifier.fillMaxWidth(0.9f)
                ) { Text("Sync Now", fontSize = 12.sp) }
            }
        }

        syncMessage?.let { msg ->
            item {
                Text(msg, fontSize = 11.sp, color = Muted, textAlign = TextAlign.Center,
                    modifier = Modifier.padding(horizontal = 16.dp))
            }
        }

        // Offline guidance and manual reconnect
        if (!connected && !connecting) {
            item {
                Text(
                    if (viewModel.hasBondedIPhone())
                        "Keep iPhone Bluetooth on and in range. Tap Reconnect. If it keeps failing, remove the watch in iPhone Bluetooth settings and pair again."
                    else "No iPhone paired. Pair from Pair New Device on Home.",
                    fontSize = 11.sp, color = Muted, textAlign = TextAlign.Center,
                    modifier = Modifier.padding(horizontal = 16.dp)
                )
            }
            if (viewModel.hasBondedIPhone()) {
                item {
                    Button(
                        onClick = { viewModel.startService() },
                        modifier = Modifier.fillMaxWidth(0.9f)
                    ) { Text("Reconnect", fontSize = 12.sp) }
                }
            }
        }

        item {
            Button(
                onClick = { refreshKey++ },
                modifier = Modifier.fillMaxWidth(0.9f),
                colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF374151))
            ) { Text("Refresh", fontSize = 12.sp) }
        }
        item {
            Button(
                onClick = onBack,
                modifier = Modifier.fillMaxWidth(0.9f),
                colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF374151))
            ) { Text("Back", fontSize = 12.sp) }
        }
        item { Spacer(modifier = Modifier.height(8.dp)) }
    }
}

@Composable
private fun StatusLine(title: String, detail: String, color: Color) {
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        modifier = Modifier.fillMaxWidth(0.9f).padding(vertical = 4.dp)
    ) {
        Text(title, fontSize = 13.sp, textAlign = TextAlign.Center)
        Text(detail, fontSize = 11.sp, color = color, textAlign = TextAlign.Center)
    }
}
