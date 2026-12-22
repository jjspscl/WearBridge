package com.wearos.ancsbridge.tools

import androidx.compose.foundation.clickable
import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.ui.draw.clip
import androidx.compose.runtime.Composable
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.rotary.onRotaryScrollEvent
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.wear.compose.foundation.lazy.ScalingLazyColumn
import androidx.wear.compose.foundation.lazy.items
import androidx.wear.compose.foundation.lazy.rememberScalingLazyListState
import androidx.wear.compose.material3.Button
import androidx.wear.compose.material3.ButtonDefaults
import androidx.wear.compose.material3.ListHeader
import androidx.wear.compose.material3.ScreenScaffold
import androidx.wear.compose.material3.Text

private val ShutterRing = Color(0xFFF9FAFB)
private val CardBg = Color(0xFF1F2937)
private val Muted = Color(0xFF9CA3AF)
private val Alarm = Color(0xFFEF4444)

/** Rotary travel (px) per zoom step; keeps one detent from jumping several factors. */
private const val ROTARY_STEP_PX = 40f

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
    val listState = rememberScalingLazyListState()
    ScreenScaffold(scrollState = listState) { contentPadding ->
        ScalingLazyColumn(
            state = listState,
            contentPadding = contentPadding,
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
                    Text("Ringing", textAlign = TextAlign.Center, fontSize = 13.sp, fontWeight = FontWeight.Bold)
                }
            }
            if (page == "find") {
                if (!WatchTools.canRing() && !WatchTools.ringRemote && !WatchTools.ringLocal) {
                    item {
                        Text("Enable Find ring in iPhone Tools", textAlign = TextAlign.Center, fontSize = 12.sp,
                            modifier = Modifier.padding(horizontal = 18.dp))
                    }
                }
                findToggle()
                item { Button(onClick = onBack) { Text("Back") } }
                return@ScalingLazyColumn
            }
            if (WatchTools.countdownSeconds > 0) {
                item {
                    Column(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalAlignment = Alignment.CenterHorizontally
                    ) {
                        Text(
                            "${WatchTools.countdownSeconds}",
                            fontSize = 44.sp,
                            fontWeight = FontWeight.Bold,
                            textAlign = TextAlign.Center
                        )
                        Text("Photo countdown", fontSize = 12.sp, color = Muted, textAlign = TextAlign.Center)
                    }
                }
            }
            if (!WatchTools.canCapture()) {
                item { Text("Open WearBridge Camera on iPhone", textAlign = TextAlign.Center, fontSize = 12.sp,
                    modifier = Modifier.padding(horizontal = 18.dp)) }
            } else if (pending) {
                item { Button(onClick = { WatchTools.startCancel() }) { Text("Cancel capture") } }
            } else if (!WatchTools.cameraOccupied()) {
                item { Shutter(onClick = { WatchTools.startCapture(timer, count) }) }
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
                    item { ZoomControls(zoomPending) }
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
}

/** Large central shutter. 72dp keeps a comfortable target on small round faces. */
@Composable
private fun Shutter(onClick: () -> Unit) {
    Button(
        onClick = onClick,
        modifier = Modifier.size(72.dp),
        shape = CircleShape,
        colors = ButtonDefaults.buttonColors(containerColor = ShutterRing)
    ) {
        Box(
            modifier = Modifier.size(56.dp).clip(CircleShape).background(Color(0xFF111827)),
            contentAlignment = Alignment.Center
        ) {
            Text("●", fontSize = 22.sp, color = Color.White, textAlign = TextAlign.Center)
        }
    }
}

/** Touch −/+ plus a rotary-focusable dial. Both paths clamp to 1..maxZoom and CAMERA rules. */
@Composable
private fun ZoomControls(zoomPending: Boolean) {
    val focus = remember { FocusRequester() }
    var rotaryAccum by remember { mutableFloatStateOf(0f) }
    val current = WatchTools.zoom.coerceAtLeast(1)
    val upper = WatchTools.maxZoom
    fun zoomBy(delta: Int) {
        val next = (current + delta).coerceIn(1, upper)
        if (next != current && !zoomPending) WatchTools.startZoom(next)
    }
    var adjusting by remember { mutableStateOf(false) }
    val focusManager = androidx.compose.ui.platform.LocalFocusManager.current

    Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.fillMaxWidth()) {
        Row(
            horizontalArrangement = Arrangement.Center,
            verticalAlignment = Alignment.CenterVertically
        ) {
            Button(
                onClick = { zoomBy(-1) },
                enabled = !zoomPending && current > 1,
                modifier = Modifier.size(48.dp),
                shape = CircleShape
            ) { Text("−", fontSize = 20.sp) }
            Spacer(Modifier.width(8.dp))
            Text(
                if (zoomPending) "Zoom…" else "${current}x",
                fontSize = 16.sp,
                fontWeight = FontWeight.Bold,
                textAlign = TextAlign.Center,
                modifier = Modifier.width(42.dp)
            )
            Spacer(Modifier.width(8.dp))
            Button(
                onClick = { zoomBy(1) },
                enabled = !zoomPending && current < upper,
                modifier = Modifier.size(48.dp),
                shape = CircleShape
            ) { Text("+", fontSize = 20.sp) }
        }
        // Only take rotary focus after explicit activation.
        Box(
            modifier = Modifier
                .fillMaxWidth(0.8f)
                .height(48.dp)
                .focusRequester(focus)
                .onRotaryScrollEvent { event ->
                    if (!adjusting) return@onRotaryScrollEvent false
                    rotaryAccum += event.verticalScrollPixels
                    if (rotaryAccum >= ROTARY_STEP_PX) {
                        rotaryAccum = 0f
                        zoomBy(1)
                    } else if (rotaryAccum <= -ROTARY_STEP_PX) {
                        rotaryAccum = 0f
                        zoomBy(-1)
                    }
                    true
                }
                .clickable {
                    adjusting = !adjusting
                    rotaryAccum = 0f
                    if (adjusting) focus.requestFocus() else focusManager.clearFocus()
                }
                .focusable(),
            contentAlignment = Alignment.Center
        ) {
            Text(if (adjusting) "Done zooming" else "Use bezel to zoom", color = Muted, textAlign = TextAlign.Center)
        }
    }
}

/** One toggle: ring when idle, stop when ringing. Stop always reaches the phone. */
private fun androidx.wear.compose.foundation.lazy.ScalingLazyListScope.findToggle() {
    val ringing = WatchTools.ringLocal || WatchTools.ringRemote
    item {
        if (ringing) {
            Button(
                onClick = { WatchTools.stopAllAlerts() },
                colors = ButtonDefaults.buttonColors(containerColor = Alarm),
                modifier = Modifier.size(width = 150.dp, height = 52.dp)
            ) { Text("Stop ringing", fontSize = 14.sp) }
        } else {
            Button(
                onClick = { WatchTools.startRemoteRing() },
                enabled = WatchTools.canRing(),
                modifier = Modifier.size(width = 150.dp, height = 52.dp)
            ) { Text("Ring phone", fontSize = 14.sp) }
        }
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
