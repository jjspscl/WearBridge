package com.wearos.ancsbridge.tools

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.wear.compose.foundation.lazy.ScalingLazyColumn
import androidx.wear.compose.foundation.lazy.items
import androidx.wear.compose.material3.Button
import androidx.wear.compose.material3.ListHeader
import androidx.wear.compose.material3.Text

@Composable
fun ToolsScreen(page: String = "tools", onBack: () -> Unit) {
    var timer by remember { mutableIntStateOf(0) }
    var count by remember { mutableIntStateOf(1) }
    val pending = WatchTools.outstanding.containsValue(WatchTools.LABEL_CAPTURE)
    val zoomPending = WatchTools.outstanding.containsValue(WatchTools.LABEL_ZOOM)
    val flashPending = WatchTools.outstanding.containsValue(WatchTools.LABEL_FLASH)
    val videoStarting = WatchTools.outstanding.containsValue(WatchTools.LABEL_VIDEO)
    val videoStopping = WatchTools.outstanding.containsValue(WatchTools.LABEL_VIDEO_STOP)
    val extras = WatchTools.canExtras()
    ScalingLazyColumn(
        modifier = Modifier.fillMaxSize(),
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        item { ListHeader { Text(when (page) { "camera" -> "Camera"; "find" -> "Find phone"; else -> "Tools" }) } }
        item {
            Text(
                WatchTools.statusText,
                modifier = Modifier.padding(horizontal = 18.dp),
                textAlign = TextAlign.Center,
                fontSize = 13.sp
            )
        }
        if (WatchTools.helloId != 0L && !WatchTools.allows(WatchTools.MASK_TRUSTED)) {
            item {
                Text(
                    "Match code ${WatchTools.helloId} in iPhone Tools",
                    modifier = Modifier.padding(horizontal = 18.dp),
                    textAlign = TextAlign.Center,
                    fontSize = 12.sp
                )
            }
        }
        WatchTools.lastResult?.let { result ->
            item {
                Text(
                    result,
                    modifier = Modifier.padding(horizontal = 18.dp),
                    textAlign = TextAlign.Center,
                    fontSize = 12.sp
                )
            }
        }
        if (page != "camera" && (WatchTools.ringLocal || WatchTools.ringRemote)) {
            item {
                Text("Ringing", textAlign = TextAlign.Center, fontSize = 13.sp)
            }
        }
        if (page == "find") {
            if (!WatchTools.canRing() && !WatchTools.ringRemote && !WatchTools.ringLocal) {
                item { Text("Enable Find ring in iPhone Tools", textAlign = TextAlign.Center) }
            }
            ringControls()
            item { Button(onClick = onBack) { Text("Back") } }
            return@ScalingLazyColumn
        }
        if (WatchTools.countdownSeconds > 0) {
            item {
                Text(
                    "Photo in ${WatchTools.countdownSeconds}s",
                    modifier = Modifier.padding(horizontal = 18.dp),
                    textAlign = TextAlign.Center,
                    fontSize = 15.sp
                )
            }
        }
        if (!WatchTools.canCapture()) {
            item { Text("Open WearBridge Camera on iPhone", textAlign = TextAlign.Center) }
        } else if (pending) {
            item { Button(onClick = { WatchTools.startCancel() }) { Text("Cancel capture") } }
        } else if (!WatchTools.cameraOccupied()) {
            item { Button(onClick = { WatchTools.startCapture(timer, count) }) { Text("Take photo") } }
            item {
                Button(onClick = { timer = when (timer) { 0 -> 3; 3 -> 10; else -> 0 } }) {
                    Text(if (timer == 0) "Timer: off" else "Timer: ${timer}s")
                }
            }
            item {
                Button(onClick = { count = if (count == 1) 3 else 1 }) {
                    Text(if (count == 1) "Single shot" else "Burst: 3")
                }
            }
            item { Button(onClick = { WatchTools.startFlip() }) { Text("Flip camera") } }
        }
        if (extras) {
            // Stop stays reachable while recording, even during a capture.
            if (WatchTools.isRecording || videoStarting) {
                item {
                    Text(
                        when {
                            videoStopping -> "Waiting for Photos…"
                            WatchTools.isRecording -> "Recording (silent)"
                            else -> "Waiting for video confirmation…"
                        },
                        textAlign = TextAlign.Center,
                        fontSize = 13.sp
                    )
                }
                item {
                    Button(onClick = { WatchTools.stopVideo() }, enabled = !videoStopping) {
                        Text(if (videoStopping) "Stopping…" else "Stop video")
                    }
                }
            }
            if (!WatchTools.cameraOccupied() && WatchTools.maxZoom > 1) {
                item {
                    Button(
                        onClick = {
                            val next = if (WatchTools.zoom >= WatchTools.maxZoom) 1 else WatchTools.zoom + 1
                            WatchTools.startZoom(next)
                        },
                        enabled = !zoomPending
                    ) {
                        Text(if (zoomPending) "Zoom…" else "Zoom: ${WatchTools.zoom}x")
                    }
                }
            }
            if (!WatchTools.cameraOccupied() && WatchTools.flashSupported) {
                item {
                    Button(
                        onClick = { WatchTools.startFlash(!WatchTools.flashOn) },
                        enabled = !flashPending
                    ) {
                        Text(
                            when {
                                flashPending -> "Flash…"
                                WatchTools.flashOn -> "Flash: on"
                                else -> "Flash: off"
                            }
                        )
                    }
                }
            }
            if (WatchTools.videoArmed && !WatchTools.cameraOccupied()) {
                item {
                    Button(onClick = { WatchTools.startVideo() }, enabled = !WatchTools.cameraBusy) {
                        Text("Silent video · 60s max")
                    }
                }
            }
        }
        if (page == "camera") {
            item { Button(onClick = onBack) { Text("Back") } }
            return@ScalingLazyColumn
        }
        ringControls()
        item { ListHeader { Text("Contacts") } }
        if (WatchTools.contacts.isEmpty()) {
            item {
                Text("No selected contacts", textAlign = TextAlign.Center, fontSize = 12.sp)
            }
        } else {
            items(WatchTools.contacts) { contact ->
                Column(
                    modifier = Modifier.padding(horizontal = 18.dp),
                    horizontalAlignment = Alignment.CenterHorizontally
                ) {
                    Text(contact.name, textAlign = TextAlign.Center, fontSize = 13.sp)
                    Text(contact.number, textAlign = TextAlign.Center, fontSize = 12.sp)
                }
            }
        }
        item { Button(onClick = onBack) { Text("Back") } }
    }
}

private fun androidx.wear.compose.foundation.lazy.ScalingLazyListScope.ringControls() {
    item {
        Button(onClick = { WatchTools.startRemoteRing() }, enabled = WatchTools.canRing()) { Text("Ring phone") }
    }
    item {
        Button(onClick = { WatchTools.stopAllAlerts() }, enabled = WatchTools.ringLocal || WatchTools.ringRemote) {
            Text("Stop alerts")
        }
    }
}
