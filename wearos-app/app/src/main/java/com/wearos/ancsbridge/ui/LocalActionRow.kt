package com.wearos.ancsbridge.ui

import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Delete
import androidx.compose.material.icons.rounded.Star
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.wear.compose.material3.*
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

private val Pending = staticCompositionLocalOf<androidx.compose.runtime.snapshots.SnapshotStateMap<Any, () -> Unit>> {
    error("LocalActions required")
}
private val ActionScope = staticCompositionLocalOf<kotlinx.coroutines.CoroutineScope> { error("LocalActions required") }

@Composable
internal fun LocalActions(content: @Composable () -> Unit) {
    val pending = remember { mutableStateMapOf<Any, () -> Unit>() }
    val scope = rememberCoroutineScope()
    DisposableEffect(Unit) {
        onDispose { pending.values.toList().forEach { it() } }
    }
    CompositionLocalProvider(Pending provides pending, ActionScope provides scope, content = content)
}

/** Stage the local change while Undo is visible. Never restore a cleared session. */
@Composable
internal fun LocalActionRow(id: Any, label: String, commit: () -> Unit, favorite: (() -> Unit)? = null,
                            content: @Composable (() -> Unit) -> Unit) {
    val pending = Pending.current
    val scope = ActionScope.current
    if (id in pending) {
        FilledTonalButton(onClick = { pending.remove(id) }, modifier = Modifier.fillMaxWidth()) {
            Text("Undo $label")
        }
    } else {
        val stage: () -> Unit = {
            val action = { commit() }
            pending[id] = action
            scope.launch {
                delay(5000)
                if (pending[id] === action) pending.remove(id)?.invoke()
            }
        }
        SwipeToReveal(
            primaryAction = {
                PrimaryActionButton(onClick = stage, icon = { Icon(Icons.Rounded.Delete, label) },
                    text = { Text(label) })
            },
            onSwipePrimaryAction = stage,
            secondaryAction = if (favorite == null) null else ({
                SecondaryActionButton(favorite, { Icon(Icons.Rounded.Star, "Toggle favorite") })
            })
        ) { content(stage) }
    }
}
