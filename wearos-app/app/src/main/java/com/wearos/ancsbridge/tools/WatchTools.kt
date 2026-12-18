package com.wearos.ancsbridge.tools

import android.content.Context
import android.media.Ringtone
import android.media.RingtoneManager
import android.os.VibrationEffect
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.Vibrator
import android.os.VibratorManager
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.CodingErrorAction
import java.nio.charset.StandardCharsets
import java.security.SecureRandom

/**
 * Watch-side companion tools (protocol v1, see docs/companion-protocol.md).
 * All entry points must be called on the main thread.
 * Session state only; nothing is persisted and nothing is logged.
 */
object WatchTools {
    const val OP_HELLO = 1
    const val OP_STATE = 2
    const val OP_RESULT = 3
    const val OP_CAPTURE = 4
    const val OP_FLIP = 5
    const val OP_CANCEL = 6
    const val OP_RING = 7
    const val OP_STOP = 8
    const val OP_CONTACT = 9
    const val OP_CLEAR = 10
    /** Optional v1 camera extras; absent when the phone does not advertise CAMERA_STATE. */
    const val OP_CAMERA_STATE = 16
    const val OP_COUNTDOWN = 17
    const val OP_ZOOM = 18
    const val OP_FLASH = 19
    const val OP_VIDEO_START = 20
    const val OP_VIDEO_STOP = 21

    const val CAM_VIDEO_ARMED = 1
    const val CAM_RECORDING = 2
    const val CAM_FLASH_SUPPORTED = 4
    const val CAM_FLASH_ON = 8
    const val CAM_BUSY = 16

    const val MASK_TRUSTED = 1
    const val MASK_CAMERA_ALLOWED = 2
    const val MASK_CAMERA_READY = 4
    const val MASK_RING_ALLOWED = 8
    const val MASK_CONTACTS_ALLOWED = 16

    const val RESULT_COMPLETED = 0
    const val RESULT_DENIED = 1
    const val RESULT_UNAVAILABLE = 2
    const val RESULT_FAILED = 3
    const val RESULT_CANCELLED = 4

    const val RING_LIMIT_MS = 30_000L
    const val COMMAND_TIMEOUT_MS = 20_000L
    /** Video START RESULT follows the Photos save: 60 s maximum plus save margin. */
    const val VIDEO_START_TIMEOUT_MS = 90_000L
    const val VIDEO_STOP_TIMEOUT_MS = 20_000L

    const val LABEL_CAPTURE = "Capture"
    const val LABEL_FLIP = "Flip"
    const val LABEL_CANCEL = "Cancel"
    const val LABEL_RING = "Ring phone"
    const val LABEL_ZOOM = "Zoom"
    const val LABEL_FLASH = "Flash"
    const val LABEL_VIDEO = "Video"
    const val LABEL_VIDEO_STOP = "Stop video"

    private val EXTRA_LABELS = setOf(LABEL_ZOOM, LABEL_FLASH, LABEL_VIDEO, LABEL_VIDEO_STOP)

    private const val MAX_ID = 0xFFFF_FFFFL
    private const val MAX_HELLO_ID = 1_000_000_000
    private const val MAX_CONTACT_CHUNKS = 16
    private const val MAX_CONTACT_CHUNK_BYTES = 12
    private const val MAX_CONTACTS = 16
    private const val MAX_SEEN_IDS = 64

    data class Contact(val name: String, val number: String)

    /** HELLO ID shown on both devices for trust confirmation. 0 when not connected. */
    var helloId by mutableStateOf(0L)
        private set
    var mask by mutableStateOf(0)
        private set
    var statusText by mutableStateOf("Not connected")
        private set
    var lastResult by mutableStateOf<String?>(null)
        private set
    var ringLocal by mutableStateOf(false)
        private set
    var ringRemote by mutableStateOf(false)
        private set
    /** Camera extras are usable only after a CAMERA_STATE for the current HELLO while grant and ready hold. */
    var cameraExtrasReady by mutableStateOf(false)
        private set
    var countdownSeconds by mutableStateOf(0)
        private set
    var zoom by mutableStateOf(0)
        private set
    var maxZoom by mutableStateOf(0)
        private set
    var flashOn by mutableStateOf(false)
        private set
    var flashSupported by mutableStateOf(false)
        private set
    var isRecording by mutableStateOf(false)
        private set
    var videoArmed by mutableStateOf(false)
        private set
    var cameraBusy by mutableStateOf(false)
        private set
    val contacts = mutableStateListOf<Contact>()
    /** Outstanding watch commands awaiting RESULT: request ID -> label. */
    val outstanding = mutableStateMapOf<Long, String>()

    private val random = SecureRandom()
    private val handler = Handler(Looper.getMainLooper())
    private var sender: ((ByteArray) -> Unit)? = null
    private var appContext: Context? = null
    private var nextId = 0L
    private var awaitingState = false
    private val timeouts = HashMap<Long, Runnable>()
    /** Phone-originated IDs already handled this session (bounded). */
    private val seenPhoneIds = LinkedHashSet<Long>()
    private var ringtone: Ringtone? = null
    private val stopLocalRunnable = Runnable { stopLocal() }
    private val stopRemoteRunnable = Runnable { stopAllAlerts() }

    private var contactActive = false
    private var contactId = 0L
    private var contactTotal = 0
    private var contactNext = 0
    private val contactChunks = ArrayList<ByteArray>()

    fun allows(bit: Int): Boolean = (mask and bit) != 0

    fun canCapture(): Boolean = canUse(MASK_CAMERA_ALLOWED) && allows(MASK_CAMERA_READY)

    fun canFlip(): Boolean = canUse(MASK_CAMERA_ALLOWED)

    fun canRing(): Boolean = canUse(MASK_RING_ALLOWED) && !ringRemote

    /** Optional zoom, flash and video controls. Requires the current HELLO's CAMERA_STATE. */
    fun canExtras(): Boolean = canCapture() && cameraExtrasReady

    fun cameraOccupied(): Boolean = cameraBusy || isRecording || outstanding.values.any {
        it == LABEL_CAPTURE || it == LABEL_VIDEO || it == LABEL_VIDEO_STOP
    }

    /** Starts a session with a fresh HELLO ID and announces it to the phone. */
    fun connected(context: Context, send: (ByteArray) -> Unit) {
        appContext = context.applicationContext
        beginSession(send)
    }

    internal fun beginSession(send: (ByteArray) -> Unit) {
        resetSession()
        sender = send
        helloId = random.nextInt(MAX_HELLO_ID).toLong() + 1L
        nextId = helloId
        awaitingState = true
        statusText = "Waiting for iPhone"
        send(ToolFrame(OP_HELLO, helloId).encode())
    }

    /** Clears transfers, contacts, pending commands, alerts and the HELLO ID. */
    fun disconnected() {
        resetSession()
        sender = null
        helloId = 0L
        statusText = "Disconnected"
    }

    fun receive(frame: ToolFrame) {
        if (sender == null) return
        when (frame.op) {
            // A restoration request may cross a HELLO already in flight. The
            // first STATE must still match that HELLO; never rotate its ID twice.
            126 -> sender?.let { send ->
                if (awaitingState) send(ToolFrame(OP_HELLO, helloId).encode()) else beginSession(send)
            }
            OP_STATE -> onState(frame)
            OP_RESULT -> onResult(frame)
            OP_RING -> onPhoneRing(frame.id)
            OP_STOP -> onPhoneStop(frame.id)
            OP_CONTACT -> onContactChunk(frame)
            OP_CLEAR -> onClear(frame.id)
            OP_CAMERA_STATE -> onCameraState(frame)
            OP_COUNTDOWN -> onCountdown(frame)
        }
    }

    fun startCapture(delaySeconds: Int, count: Int): Boolean {
        if (!canCapture() || cameraOccupied()) return false
        if (delaySeconds !in intArrayOf(0, 3, 10) || count !in intArrayOf(1, 3)) return false
        return issue(LABEL_CAPTURE, OP_CAPTURE,
            byteArrayOf(delaySeconds.toByte(), count.toByte())) != null
    }

    fun startFlip(): Boolean {
        if (!canFlip() || cameraOccupied()) return false
        return issue(LABEL_FLIP, OP_FLIP) != null
    }

    /** Cancel is allowed while a capture is pending. */
    fun startCancel(): Boolean {
        if (!canFlip()) return false
        if (issue(LABEL_CANCEL, OP_CANCEL) == null) return false
        countdownSeconds = 0
        return true
    }

    /** Zoom factor in 1..maxZoom. The phone confirms through CAMERA_STATE and RESULT. */
    fun startZoom(factor: Int): Boolean {
        if (!canExtras() || cameraOccupied() || factor !in 1..maxZoom || factor !in 1..5) return false
        if (outstanding.values.any { it == LABEL_ZOOM }) return false
        return issue(LABEL_ZOOM, OP_ZOOM, byteArrayOf(factor.toByte())) != null
    }

    /** Requests flash state. Displayed flash changes only after CAMERA_STATE. */
    fun startFlash(enabled: Boolean): Boolean {
        if (!canExtras() || cameraOccupied() || !flashSupported) return false
        if (outstanding.values.any { it == LABEL_FLASH }) return false
        return issue(LABEL_FLASH, OP_FLASH, byteArrayOf(if (enabled) 1 else 0)) != null
    }

    /** Silent opt-in video. RESULT follows the Photos save; 90 s budget. */
    fun startVideo(): Boolean {
        if (!canExtras() || !videoArmed || cameraOccupied()) return false
        return issue(LABEL_VIDEO, OP_VIDEO_START, timeoutMs = VIDEO_START_TIMEOUT_MS) != null
    }

    /** Allowed while recording or while START is pending. Never infers a save from state. */
    fun stopVideo(): Boolean {
        if (!canExtras()) return false
        if (!isRecording && outstanding.values.none { it == LABEL_VIDEO }) return false
        if (outstanding.values.any { it == LABEL_VIDEO_STOP }) return false
        return issue(LABEL_VIDEO_STOP, OP_VIDEO_STOP, timeoutMs = VIDEO_STOP_TIMEOUT_MS) != null
    }

    /** Rings the phone; result tracked. Auto-stops and notifies phone after 30 seconds. */
    fun startRemoteRing(): Boolean {
        if (!canRing()) return false
        if (issue(LABEL_RING, OP_RING) == null) return false
        ringRemote = true
        handler.removeCallbacks(stopRemoteRunnable)
        handler.postDelayed(stopRemoteRunnable, RING_LIMIT_MS)
        return true
    }

    /**
     * Stops local alert and any remote alert. Always notifies the phone when
     * trusted, even for a local-only alert, unless [notifyPhone] is false.
     */
    fun stopAllAlerts(notifyPhone: Boolean = true) {
        stopLocal()
        handler.removeCallbacks(stopRemoteRunnable)
        ringRemote = false
        if (notifyPhone && allows(MASK_TRUSTED)) issue(null, OP_STOP)
    }

    private fun canUse(bit: Int): Boolean = sender != null && allows(MASK_TRUSTED) && allows(bit)

    private fun onState(frame: ToolFrame) {
        if (frame.id != helloId || frame.payload.isEmpty()) return
        awaitingState = false
        mask = frame.payload[0].toInt() and 0xFF
        statusText = if (allows(MASK_TRUSTED)) "Connected" else "Not trusted"
        if (!allows(MASK_TRUSTED) || !allows(MASK_CONTACTS_ALLOWED)) {
            contacts.clear()
            resetTransfer()
        }
        if (!allows(MASK_TRUSTED) || !allows(MASK_RING_ALLOWED)) {
            stopAllAlerts(notifyPhone = false)
        }
        if (!allows(MASK_TRUSTED)) {
            cancelAllTimeouts()
            outstanding.clear()
        }
        if (!canCapture()) clearCameraExtras()
    }

    /** CAMERA_STATE is bound to the current HELLO; stale or untrusted frames are ignored. */
    private fun onCameraState(frame: ToolFrame) {
        if (frame.id != helloId || frame.payload.size != 3) return
        if (!canCapture()) {
            clearCameraExtras()
            return
        }
        val flags = frame.payload[0].toInt() and 0xFF
        if (flags > 31 || frame.payload[1].toInt() !in 1..5 || frame.payload[2].toInt() !in 1..frame.payload[1].toInt()) return
        maxZoom = frame.payload[1].toInt() and 0xFF
        zoom = frame.payload[2].toInt() and 0xFF
        videoArmed = (flags and CAM_VIDEO_ARMED) != 0
        isRecording = (flags and CAM_RECORDING) != 0
        flashSupported = (flags and CAM_FLASH_SUPPORTED) != 0
        flashOn = (flags and CAM_FLASH_ON) != 0
        cameraBusy = (flags and CAM_BUSY) != 0
        cameraExtrasReady = true
    }

    /** Countdown is tied to the photo request, never the session HELLO. */
    private fun onCountdown(frame: ToolFrame) {
        if (!canExtras() || outstanding[frame.id] != LABEL_CAPTURE || outstanding.containsValue(LABEL_CANCEL)) return
        val seconds = frame.payload.singleOrNull()?.toInt() ?: return
        if (seconds in 0..10) countdownSeconds = seconds
    }

    /** Closing the preview can race a submitted Photos save. Keep waiting for
     * its exact result while the same trusted grant and session still exist. */
    private fun clearCameraExtras() {
        cameraExtrasReady = false
        countdownSeconds = 0
        zoom = 0
        maxZoom = 0
        flashOn = false
        flashSupported = false
        isRecording = false
        videoArmed = false
        cameraBusy = false
        val retainVideo = canUse(MASK_CAMERA_ALLOWED)
        outstanding.filterValues {
            it in EXTRA_LABELS && !(retainVideo && (it == LABEL_VIDEO || it == LABEL_VIDEO_STOP))
        }.keys.toList().forEach { id ->
            cancelTimeout(id)
            outstanding.remove(id)
        }
    }

    /** RESULT: frame.id is the original watch request ID; payload is one status byte. */
    private fun onResult(frame: ToolFrame) {
        if (frame.payload.isEmpty()) return
        val code = frame.payload[0].toInt() and 0xFF
        val label = outstanding.remove(frame.id) ?: return
        cancelTimeout(frame.id)
        if (label == LABEL_CAPTURE) countdownSeconds = 0
        if (label == LABEL_RING && code != RESULT_COMPLETED) {
            ringRemote = false
            handler.removeCallbacks(stopRemoteRunnable)
        }
        if (label == LABEL_CAPTURE && code == RESULT_COMPLETED) vibrateSuccess()
        lastResult = if (code == RESULT_COMPLETED && (label == LABEL_VIDEO || label == LABEL_VIDEO_STOP)) {
            "Video saved to Photos"
        } else "$label: ${resultText(code)}"
    }

    private fun onPhoneRing(id: Long) {
        if (!acceptPhoneId(id)) return
        val code = when {
            !allows(MASK_TRUSTED) || !allows(MASK_RING_ALLOWED) -> RESULT_DENIED
            startLocal() -> RESULT_COMPLETED
            else -> RESULT_UNAVAILABLE
        }
        sendResult(id, code)
    }

    private fun onPhoneStop(id: Long) {
        if (!acceptPhoneId(id)) return
        stopLocal()
        handler.removeCallbacks(stopRemoteRunnable)
        ringRemote = false
        sendResult(id, RESULT_COMPLETED)
    }

    private fun onClear(id: Long) {
        if (!acceptPhoneId(id)) return
        contacts.clear()
        resetTransfer()
        sendResult(id, RESULT_COMPLETED)
    }

    private fun onContactChunk(frame: ToolFrame) {
        val id = frame.id
        if (seenPhoneIds.contains(id)) return
        val p = frame.payload
        if (p.size < 3) return
        if (!allows(MASK_TRUSTED) || !allows(MASK_CONTACTS_ALLOWED)) {
            resetTransfer()
            if (acceptPhoneId(id)) sendResult(id, RESULT_DENIED)
            return
        }
        val index = p[0].toInt() and 0xFF
        val total = p[1].toInt() and 0xFF
        val chunk = p.copyOfRange(2, p.size)
        // Stray chunk from another transfer while one is active: ignore, keep active transfer.
        if (contactActive && id != contactId && index != 0) return
        if (total !in 1..MAX_CONTACT_CHUNKS || index >= total ||
            chunk.size !in 1..MAX_CONTACT_CHUNK_BYTES) {
            failTransfer(id)
            return
        }
        if (index == 0) {
            resetTransfer()
            contactActive = true
            contactId = id
            contactTotal = total
        } else if (id != contactId || total != contactTotal || index != contactNext) {
            failTransfer(id)
            return
        }
        contactChunks.add(chunk)
        contactNext++
        if (contactNext == contactTotal) {
            val decoded = decodeContact(contactChunks)
            resetTransfer()
            acceptPhoneId(id)
            when {
                decoded == null -> sendResult(id, RESULT_FAILED)
                decoded in contacts -> sendResult(id, RESULT_COMPLETED)
                contacts.size >= MAX_CONTACTS -> sendResult(id, RESULT_FAILED)
                else -> {
                    contacts.add(decoded)
                    sendResult(id, RESULT_COMPLETED)
                }
            }
        }
    }

    /** Marks an ID handled. Returns false when it was already seen. Bounded set. */
    private fun acceptPhoneId(id: Long): Boolean {
        if (seenPhoneIds.contains(id)) return false
        if (seenPhoneIds.size >= MAX_SEEN_IDS) seenPhoneIds.remove(seenPhoneIds.first())
        seenPhoneIds.add(id)
        return true
    }

    private fun failTransfer(id: Long) {
        val active = contactActive && contactId == id
        resetTransfer()
        if (active && acceptPhoneId(id)) sendResult(id, RESULT_FAILED)
    }

    private fun sendResult(id: Long, code: Int) {
        sender?.invoke(ToolFrame(OP_RESULT, id, byteArrayOf(code.toByte())).encode())
    }

    /** Sends a watch command with the next request ID; tracks it when labelled. */
    private fun issue(
        label: String?,
        op: Int,
        payload: ByteArray = byteArrayOf(),
        timeoutMs: Long = COMMAND_TIMEOUT_MS
    ): Long? {
        val send = sender ?: return null
        val id = nextCommandId()
        if (label != null) {
            outstanding[id] = label
            val timeout = Runnable {
                timeouts.remove(id)
                if (label == LABEL_CAPTURE) countdownSeconds = 0
                if (outstanding.remove(id) != null) lastResult = "$label: no confirmation; check iPhone"
            }
            timeouts[id] = timeout
            handler.postDelayed(timeout, timeoutMs)
        }
        send(ToolFrame(op, id, payload).encode())
        return id
    }

    private fun nextCommandId(): Long {
        nextId = if (nextId <= 0L || nextId >= MAX_ID) 1L else nextId + 1L
        return nextId
    }

    private fun cancelTimeout(id: Long) {
        timeouts.remove(id)?.let { handler.removeCallbacks(it) }
    }

    private fun cancelAllTimeouts() {
        timeouts.values.forEach { handler.removeCallbacks(it) }
        timeouts.clear()
    }

    /** Starts looping ringtone and repeating vibration. Stops at 30 seconds. */
    private fun startLocal(): Boolean {
        stopLocal()
        val ctx = appContext ?: return false
        val tone = RingtoneManager.getRingtone(
            ctx, RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE)
        ) ?: return false
        tone.isLooping = true
        tone.play()
        ringtone = tone
        vibrator()?.vibrate(VibrationEffect.createWaveform(longArrayOf(0, 600, 400), 0))
        ringLocal = true
        handler.removeCallbacks(stopLocalRunnable)
        handler.postDelayed(stopLocalRunnable, RING_LIMIT_MS)
        return true
    }

    private fun stopLocal() {
        handler.removeCallbacks(stopLocalRunnable)
        ringtone?.stop()
        ringtone = null
        if (ringLocal) vibrator()?.cancel()
        ringLocal = false
    }

    private fun vibrateSuccess() {
        vibrator()?.vibrate(VibrationEffect.createWaveform(longArrayOf(0, 40, 60, 40), -1))
    }

    private fun vibrator(): Vibrator? {
        val ctx = appContext ?: return null
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            ctx.getSystemService(VibratorManager::class.java)?.defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            ctx.getSystemService(Vibrator::class.java)
        }
    }

    private fun resetTransfer() {
        contactActive = false
        contactId = 0L
        contactTotal = 0
        contactNext = 0
        contactChunks.clear()
    }

    private fun resetSession() {
        cancelAllTimeouts()
        outstanding.clear()
        seenPhoneIds.clear()
        resetTransfer()
        contacts.clear()
        mask = 0
        lastResult = null
        stopLocal()
        handler.removeCallbacks(stopRemoteRunnable)
        ringRemote = false
        clearCameraExtras()
    }

    private fun decodeContact(chunks: List<ByteArray>): Contact? {
        var size = 0
        for (c in chunks) size += c.size
        val all = ByteArray(size)
        var pos = 0
        for (c in chunks) {
            c.copyInto(all, pos)
            pos += c.size
        }
        val nul = indexOfNul(all, 0)
        if (nul <= 0 || indexOfNul(all, nul + 1) >= 0) return null
        val name = decodeUtf8(all, 0, nul) ?: return null
        val number = decodeUtf8(all, nul + 1, all.size) ?: return null
        if (number.isEmpty()) return null
        return Contact(name, number)
    }

    private fun indexOfNul(bytes: ByteArray, from: Int): Int {
        for (i in from until bytes.size) {
            if (bytes[i] == 0.toByte()) return i
        }
        return -1
    }

    private fun decodeUtf8(bytes: ByteArray, from: Int, to: Int): String? = try {
        StandardCharsets.UTF_8.newDecoder()
            .onMalformedInput(CodingErrorAction.REPORT)
            .onUnmappableCharacter(CodingErrorAction.REPORT)
            .decode(ByteBuffer.wrap(bytes, from, to - from))
            .toString()
    } catch (_: CharacterCodingException) {
        null
    }

    private fun resultText(code: Int): String = when (code) {
        RESULT_COMPLETED -> "done"
        RESULT_DENIED -> "denied"
        RESULT_UNAVAILABLE -> "unavailable"
        RESULT_FAILED -> "failed"
        RESULT_CANCELLED -> "cancelled"
        else -> "unknown"
    }
}
