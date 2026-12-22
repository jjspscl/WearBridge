package com.wearos.ancsbridge.ui.theme

import androidx.compose.runtime.Composable
import androidx.wear.compose.material3.MaterialTheme
import androidx.wear.compose.material3.dynamicColorScheme
import androidx.wear.compose.material3.ColorScheme
import androidx.compose.ui.platform.LocalContext

@Composable
fun AncsBridgeTheme(content: @Composable () -> Unit) {
    MaterialTheme(colorScheme = dynamicColorScheme(LocalContext.current) ?: ColorScheme(), content = content)
}
