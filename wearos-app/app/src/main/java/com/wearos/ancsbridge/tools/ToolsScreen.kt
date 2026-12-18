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
fun ToolsScreen(onBack: () -> Unit) {
    var timer by remember { mutableIntStateOf(0) }
    var count by remember { mutableIntStateOf(1) }
    val pending = WatchTools.outstanding.containsValue(WatchTools.LABEL_CAPTURE)
    ScalingLazyColumn(
        modifier = Modifier.fillMaxSize(),
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        item { ListHeader { Text("Tools") } }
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
        if (WatchTools.ringLocal || WatchTools.ringRemote) {
            item {
                Text("Ringing", textAlign = TextAlign.Center, fontSize = 13.sp)
            }
        }
        if (!WatchTools.canCapture()) {
            item { Text("Open WearBridge Camera on iPhone", textAlign = TextAlign.Center) }
        } else if (pending) {
            item { Button(onClick = { WatchTools.startCancel() }) { Text("Cancel capture") } }
        } else {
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
        item {
            Button(onClick = { WatchTools.startRemoteRing() }, enabled = WatchTools.canRing() && !WatchTools.ringRemote) {
                Text("Ring phone")
            }
        }
        item {
            Button(
                onClick = { WatchTools.stopAllAlerts() },
                enabled = WatchTools.ringLocal || WatchTools.ringRemote
            ) {
                Text("Stop alerts")
            }
        }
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
