package com.wearos.ancsbridge.ui

import android.content.Context
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.wear.compose.foundation.lazy.ScalingLazyColumn
import androidx.wear.compose.material3.Button
import androidx.wear.compose.material3.ButtonDefaults
import androidx.wear.compose.material3.FilledTonalButton
import androidx.wear.compose.material3.Text

/**
 * Pure validation rules for local decline-call replies. No Android dependencies.
 * Replies are stored locally on the watch only; nothing is sent until the user taps one.
 */
internal object CallReplyPolicy {
    const val MAX_REPLIES = 8
    const val MAX_BYTES = 80

    /** Defaults shared with the incoming-call quick reply list. */
    val DEFAULT_REPLIES: List<String>
        get() = IncomingCallActivity.QUICK_REPLIES

    /** Trims and validates. Returns null if invalid (empty, '|', line break, control char, > 80 UTF-8 bytes). */
    fun normalize(input: String): String? {
        val trimmed = input.trim()
        if (trimmed.isEmpty()) return null
        if (trimmed.any { it == '|' || it.isISOControl() || it == '\u2028' || it == '\u2029' }) return null
        if (byteLength(trimmed) > MAX_BYTES) return null
        return trimmed
    }

    /** True if [input] normalizes, the list has room, and the reply is not already present. */
    fun canAdd(existing: List<String>, input: String): Boolean {
        val normalized = normalize(input) ?: return false
        return existing.size < MAX_REPLIES && normalized !in existing
    }

    fun byteLength(s: String): Int = s.toByteArray(Charsets.UTF_8).size
}

/**
 * Local persistence for decline replies (SharedPreferences, no network).
 * Entries are joined with '|', which normalize() forbids, so the separator is unambiguous.
 */
internal class CallReplyStore(context: Context) {
    private val prefs = context.applicationContext
        .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    /** Returns sanitized saved replies, or defaults when nothing valid is stored. Never empty. */
    fun load(): List<String> {
        val raw = prefs.getString(KEY_REPLIES, null) ?: return CallReplyPolicy.DEFAULT_REPLIES
        val parsed = raw.split(SEPARATOR)
            .mapNotNull { CallReplyPolicy.normalize(it) }
            .distinct()
            .take(CallReplyPolicy.MAX_REPLIES)
        return parsed.ifEmpty { CallReplyPolicy.DEFAULT_REPLIES }
    }

    /** Saves a sanitized list. Returns false (and writes nothing) if the result would be empty. */
    fun save(replies: List<String>): Boolean {
        val clean = replies
            .mapNotNull { CallReplyPolicy.normalize(it) }
            .distinct()
            .take(CallReplyPolicy.MAX_REPLIES)
        if (clean.isEmpty()) return false
        prefs.edit().putString(KEY_REPLIES, clean.joinToString(SEPARATOR)).apply()
        return true
    }

    /** Removes saved replies so [load] returns defaults again. */
    fun reset() {
        prefs.edit().remove(KEY_REPLIES).apply()
    }

    private companion object {
        const val PREFS_NAME = "call_reply_settings"
        const val KEY_REPLIES = "replies"
        const val SEPARATOR = "|"
    }
}

/**
 * Settings screen to edit decline-call replies. Changes persist immediately on save.
 * Editing does not send anything; replies are only sent from the incoming-call screen on tap.
 */
@Composable
fun CallReplySettings(onBack: () -> Unit) {
    val context = LocalContext.current
    val store = remember(context) { CallReplyStore(context) }
    val replies = remember { mutableStateListOf<String>().apply { addAll(store.load()) } }

    // null = list view; -1 = adding; >= 0 = editing that index
    var editIndex by remember { mutableStateOf<Int?>(null) }
    var draft by remember { mutableStateOf("") }
    var error by remember { mutableStateOf<String?>(null) }
    var confirmReset by remember { mutableStateOf(false) }

    fun persist() {
        store.save(replies.toList())
    }

    fun commit(target: Int) {
        val normalized = CallReplyPolicy.normalize(draft)
        if (normalized == null) {
            error = "Use 1-80 bytes. No | or line breaks."
            return
        }
        if (target < 0) {
            if (replies.size >= CallReplyPolicy.MAX_REPLIES) {
                error = "Limit is ${CallReplyPolicy.MAX_REPLIES} replies."
                return
            }
            if (!CallReplyPolicy.canAdd(replies.toList(), normalized)) {
                error = "Already in list."
                return
            }
            replies.add(normalized)
        } else {
            val others = replies.filterIndexed { i, _ -> i != target }
            if (normalized in others) {
                error = "Already in list."
                return
            }
            replies[target] = normalized
        }
        persist()
        editIndex = null
        error = null
    }

    BackHandler(enabled = editIndex != null || confirmReset) {
        editIndex = null
        confirmReset = false
    }
    key(editIndex) { ScalingLazyColumn(
        modifier = Modifier
            .fillMaxWidth()
            .padding(8.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(6.dp)
    ) {
        item {
            Text(
                text = "Decline replies",
                fontSize = 14.sp,
                fontWeight = FontWeight.Bold,
                textAlign = TextAlign.Center,
                color = Color.White
            )
        }

        val editing = editIndex
        if (editing != null) {
            item {
                BasicTextField(
                    value = draft,
                    onValueChange = {
                        draft = it
                        error = null
                    },
                    singleLine = true,
                    textStyle = TextStyle(
                        color = Color.White,
                        fontSize = 13.sp,
                        textAlign = TextAlign.Center
                    ),
                    cursorBrush = SolidColor(Color.White),
                    modifier = Modifier
                        .fillMaxWidth(0.9f)
                        .background(Color(0xFF1F2937))
                        .padding(8.dp)
                )
            }
            item {
                Text(
                    text = "${CallReplyPolicy.byteLength(draft)}/${CallReplyPolicy.MAX_BYTES} bytes",
                    fontSize = 11.sp,
                    color = Color.Gray,
                    textAlign = TextAlign.Center
                )
            }
            error?.let { message ->
                item {
                    Text(
                        text = message,
                        fontSize = 11.sp,
                        color = Color(0xFFEF4444),
                        textAlign = TextAlign.Center
                    )
                }
            }
            item { Button(onClick = { commit(editing) }) { Text("Save") } }
            item { FilledTonalButton(onClick = { editIndex = null }) { Text("Cancel") } }
            if (editing > 0) {
                item {
                    FilledTonalButton(onClick = {
                        replies.add(0, replies.removeAt(editing))
                        persist()
                        editIndex = null
                    }, enabled = draft == replies[editing]) { Text("Move to top") }
                }
            }
            if (editing >= 0 && replies.size > 1) {
                item {
                    Button(onClick = {
                        replies.removeAt(editing)
                        persist()
                        editIndex = null
                    }, colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF7F1D1D))) { Text("Delete reply") }
                }
            }
        } else {
            item { Text("Tap a reply to edit it on this watch.", fontSize = 12.sp, textAlign = TextAlign.Center) }
            items(replies.size) { index ->
                val reply = replies[index]
                FilledTonalButton(onClick = {
                    draft = reply
                    error = null
                    confirmReset = false
                    editIndex = index
                }, modifier = Modifier.fillMaxWidth(0.95f)) { Text(reply, fontSize = 12.sp) }
            }
        }

        if (editing == null) {
            if (replies.size < CallReplyPolicy.MAX_REPLIES) {
                item {
                    Button(
                        onClick = {
                            draft = ""
                            error = null
                            editIndex = -1
                        },
                        modifier = Modifier.fillMaxWidth(0.7f),
                        colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF3B82F6))
                    ) {
                        Text("Add reply", fontSize = 12.sp)
                    }
                }
            }

            item {
                if (!confirmReset) {
                    Button(
                        onClick = { confirmReset = true },
                        modifier = Modifier.fillMaxWidth(0.7f),
                        colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF374151))
                    ) {
                        Text("Reset defaults", fontSize = 12.sp)
                    }
                } else {
                    Column(horizontalAlignment = Alignment.CenterHorizontally) {
                        Text(
                            text = "Restore default replies?",
                            fontSize = 11.sp,
                            textAlign = TextAlign.Center
                        )
                        Column(horizontalAlignment = Alignment.CenterHorizontally) {
                            Button(
                                onClick = {
                                    store.reset()
                                    replies.clear()
                                    replies.addAll(store.load())
                                    confirmReset = false
                                },
                                colors = ButtonDefaults.buttonColors(containerColor = Color(0xFFEF4444))
                            ) {
                                Text("Confirm", fontSize = 11.sp)
                            }
                            Button(
                                onClick = { confirmReset = false },
                                colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF374151))
                            ) {
                                Text("Cancel", fontSize = 11.sp)
                            }
                        }
                    }
                }
            }

            item {
                Button(
                    onClick = onBack,
                    modifier = Modifier.fillMaxWidth(0.7f),
                    colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF374151))
                ) {
                    Text("Back", fontSize = 13.sp)
                }
            }
        }
    } }
}
