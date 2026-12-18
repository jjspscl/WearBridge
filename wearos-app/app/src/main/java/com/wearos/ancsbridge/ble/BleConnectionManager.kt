package com.wearos.ancsbridge.ble

import android.annotation.SuppressLint
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothStatusCodes
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import com.wearos.ancsbridge.ams.AmsClient
import com.wearos.ancsbridge.ams.AmsConstants
import com.wearos.ancsbridge.model.ConnectionState
import com.wearos.ancsbridge.tools.ToolFrame
import com.wearos.ancsbridge.tools.WatchTools
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.util.LinkedList
import java.util.UUID

/**
 * Manages the BLE GATT connection to an iPhone and the ANCS subscription lifecycle.
 *
 * Flow: connect → bond → discover services → subscribe DS → subscribe NS → active
 */
@SuppressLint("MissingPermission")
class BleConnectionManager(private val context: Context) {

    companion object {
        private const val TAG = "BleConnectionManager"
        private const val MAX_RECONNECT_DELAY_MS = 30_000L
        private const val INITIAL_RECONNECT_DELAY_MS = 3_000L
        private const val TARGET_MTU = 512
        private const val MAX_SERVICE_DISCOVERY_RETRIES = 2
        private const val PREFS_NAME = "wearbridge"
        private const val KEY_PAIRED_IPHONE = "paired_iphone_address"

        /**
         * The bonded device that last gave us an ANCS session. Name matching alone misses
         * iPhones that were renamed, or that bonded without a name (paired from iPhone
         * Settings -> Bluetooth), so getBondedIPhone() returned null after a reboot.
         */
        fun savedIPhone(context: Context): BluetoothDevice? {
            val address = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .getString(KEY_PAIRED_IPHONE, null) ?: return null
            val adapter = (context.getSystemService(Context.BLUETOOTH_SERVICE) as BluetoothManager).adapter
            return adapter?.bondedDevices?.firstOrNull { it.address == address }
        }
        fun bondedIPhone(context: Context): BluetoothDevice? {
            if (context.checkSelfPermission(android.Manifest.permission.BLUETOOTH_CONNECT) !=
                android.content.pm.PackageManager.PERMISSION_GRANTED) return null
            savedIPhone(context)?.let { return it }
            val manager = context.getSystemService(Context.BLUETOOTH_SERVICE) as BluetoothManager
            return manager.adapter?.bondedDevices?.firstOrNull { device ->
                val name = device.name.orEmpty()
                name.contains("iPhone", ignoreCase = true) || name.contains("AncsBrid", ignoreCase = true) ||
                    name.contains("AppleToWe", ignoreCase = true) || name.contains("WearBrid", ignoreCase = true)
            }
        }
        private const val MAX_WRITE_ATTEMPTS = 5
        private const val WRITE_RETRY_DELAY_MS = 150L

        // Link watchdog (protocol §Link watchdog): PING every 180 s while the
        // B5 subscription is active; two consecutive unanswered PINGs = zombie
        // link → hard teardown so the reconnect machinery takes over. B7: the
        // interval was 60 s — every PING wakes the BLE radio, so the slower
        // cadence trades zombie-detection latency (~6–9 min instead of ~3)
        // for battery. Acceptable for a personal tool.
        private const val PING_INTERVAL_MS = 180_000L
        private const val MAX_MISSED_PONGS = 2

        // Control command bytes on B5 (mirrors HealthTlv.CMD_*; local copies
        // keep the BLE layer decoupled from the health codec).
        private const val CMD_PING_BYTE = 0x04
        private const val CMD_PONG_BYTE = 0x05
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private var toolsChannel: BluetoothGattCharacteristic? = null
    private var toolsTimedOut = false

    private val _connectionState = MutableStateFlow<ConnectionState>(ConnectionState.Idle)
    val connectionState: StateFlow<ConnectionState> = _connectionState.asStateFlow()

    private val _notificationSourceEvents = MutableSharedFlow<ByteArray>(extraBufferCapacity = 64)
    val notificationSourceEvents: SharedFlow<ByteArray> = _notificationSourceEvents.asSharedFlow()

    private val _dataSourceEvents = MutableSharedFlow<ByteArray>(extraBufferCapacity = 64)
    val dataSourceEvents: SharedFlow<ByteArray> = _dataSourceEvents.asSharedFlow()

    private val _callStateEvents = MutableSharedFlow<ByteArray>(extraBufferCapacity = 16)
    val callStateEvents: SharedFlow<ByteArray> = _callStateEvents.asSharedFlow()

    // Health bridge: control messages (ACK/READY) pushed by the iOS companion
    private val _healthControlEvents = MutableSharedFlow<ByteArray>(extraBufferCapacity = 16)
    val healthControlEvents: SharedFlow<ByteArray> = _healthControlEvents.asSharedFlow()

    // Health bridge: fired when the …B5 CCCD subscription is active (safe to send HELLO)
    private val _healthControlReady = MutableStateFlow(false)
    val healthControlReady: StateFlow<Boolean> = _healthControlReady.asStateFlow()

    /** Negotiated ATT MTU; effective health batch cap = min(negotiatedMtu − 3, 509). */
    var negotiatedMtu: Int = 23
        private set

    private var gatt: BluetoothGatt? = null

    /** Apple Media Service client (music control), sharing this GATT connection. */
    val ams = AmsClient(scope, ::writeInteractive)
    private var targetDevice: BluetoothDevice? = null
    private var reconnectJob: Job? = null
    private var reconnectDelay = INITIAL_RECONNECT_DELAY_MS
    private var autoReconnect = true
    /** The user chose Disconnect: Bluetooth coming back on must not reconnect. */
    private var userDisconnected = false
    val isUserDisconnected: Boolean get() = userDisconnected

    /** Reconnect was asked for again (app opened, Reconnect tapped) without a connect() call. */
    fun allowReconnect() {
        userDisconnected = false
    }

    // CCCD write queue — must serialize descriptor writes
    private val descriptorWriteQueue = LinkedList<Pair<BluetoothGattCharacteristic, BluetoothGattDescriptor>>()
    private var isWritingDescriptor = false
    private var descriptorTimeout: Job? = null
    private var descriptorAttempts = 0

    // One outstanding characteristic write across ANCS, AMS, replies and health.
    // BLE allows one outstanding GATT operation; onCharacteristicWritten completes each entry.
    private data class QueuedWrite(
        val characteristic: BluetoothGattCharacteristic,
        val payload: ByteArray,
        val attempts: Int,
        val enqueuedAt: Long = android.os.SystemClock.elapsedRealtime(),
        val toolsSession: Long = if (characteristic.uuid == AncsConstants.TOOLS_UUID) WatchTools.helloId else 0L,
        val onResult: (Boolean) -> Unit
    ) {
        val uuid: UUID get() = characteristic.uuid
        val health: Boolean get() = uuid == AncsConstants.HEALTH_CONTROL_CHARACTERISTIC_UUID ||
            uuid == AncsConstants.HEALTH_DATA_CHARACTERISTIC_UUID
    }

    private val characteristicWriteQueue = LinkedList<QueuedWrite>()
    private var currentWrite: QueuedWrite? = null
    private var writeTimeout: Job? = null

    // Link watchdog state (see companion docs). pongSinceLastPing is set from
    // the GATT Binder thread — volatile boolean write/read only.
    private var watchdogJob: Job? = null
    @Volatile private var pongSinceLastPing = false
    private var missedPongs = 0

    private var serviceDiscoveryRetries = 0
    private var notificationSourceChar: BluetoothGattCharacteristic? = null
    private var controlPointChar: BluetoothGattCharacteristic? = null
    private var dataSourceChar: BluetoothGattCharacteristic? = null

    // Bond events come for every device the watch pairs with (earbuds...): only the iPhone's matter.
    private fun isTarget(device: BluetoothDevice) = device.address == targetDevice?.address

    val bondStateReceiver = BondStateReceiver(
        onBonded = { device ->
            if (!isTarget(device)) return@BondStateReceiver
            // When the iPhone starts the pairing (no-app pairing), ANCS is visible and gets
            // subscribed before the bond completes, and iOS drops those subscriptions: no
            // notifications arrive until the next connection. Forget them so the rediscovery
            // below subscribes again on the bonded link.
            if (notificationSourceChar != null || dataSourceChar != null) {
                Log.i(TAG, "ANCS was subscribed before the bond completed: subscribing again")
                notificationSourceChar = null
                controlPointChar = null
                dataSourceChar = null
            }
            Log.i(TAG, "Bond completed, re-discovering services")
            // Small delay after bonding before service discovery
            scope.launch {
                delay(1000)
                gatt?.discoverServices()
            }
        },
        onBondFailed = { device ->
            if (!isTarget(device)) return@BondStateReceiver
            Log.e(TAG, "Bond failed")
            _connectionState.value = ConnectionState.Error("Pairing failed")
            disconnect()
        }
    )

    private val gattCallback = GattCallback(
        isCurrent = { it === gatt },
        onConnected = { gatt ->
            reconnectDelay = INITIAL_RECONNECT_DELAY_MS
            val displayName = if (isTruncatedBleName(gatt.device.name ?: "")) "iPhone" else (gatt.device.name ?: "iPhone")
            _connectionState.value = ConnectionState.Connecting(displayName)

            // Request higher MTU for less fragmentation
            if (!gatt.requestMtu(TARGET_MTU)) gatt.discoverServices()
        },
        onDisconnected = { gatt, status ->
            Log.i(TAG, "Disconnected, status=$status")
            _connectionState.value = ConnectionState.Disconnected()
            clearCharacteristics()
            gatt.close()
            this.gatt = null

            if (autoReconnect && targetDevice != null) {
                scheduleReconnect()
            }
        },
        onServicesDiscoveredCallback = { gatt, status ->
            if (status != BluetoothGatt.GATT_SUCCESS) {
                Log.e(TAG, "Service discovery failed: $status")
                _connectionState.value = ConnectionState.Error("Service discovery failed")
                // Drop the link so the normal reconnect starts over, instead of
                // leaving a live link with nothing subscribed.
                gatt.disconnect()
                return@GattCallback
            }

            val ancsService = gatt.getService(AncsConstants.ANCS_SERVICE_UUID)
            if (ancsService == null) {
                // ANCS not visible — likely not bonded yet
                if (gatt.device.bondState != BluetoothDevice.BOND_BONDED) {
                    Log.i(TAG, "ANCS not found, initiating bonding")
                    val bondDisplayName = if (isTruncatedBleName(gatt.device.name ?: "")) "iPhone" else (gatt.device.name ?: "iPhone")
                    _connectionState.value = ConnectionState.Bonding(bondDisplayName)
                    gatt.device.createBond()
                } else {
                    // Bonded but ANCS still not visible — retry once, then give up
                    // (this device may not be an iPhone)
                    serviceDiscoveryRetries++
                    if (serviceDiscoveryRetries <= MAX_SERVICE_DISCOVERY_RETRIES) {
                        Log.w(TAG, "Bonded but ANCS not found, retry $serviceDiscoveryRetries/$MAX_SERVICE_DISCOVERY_RETRIES")
                        scope.launch {
                            gatt.disconnect()
                            delay(2000)
                            connect(gatt.device, autoReconnect = false)
                        }
                    } else {
                        Log.e(TAG, "ANCS not found after $MAX_SERVICE_DISCOVERY_RETRIES retries — not an iPhone?")
                        _connectionState.value = ConnectionState.Error("Not an iPhone (no ANCS)")
                        scope.launch {
                            gatt.disconnect()
                            gatt.close()
                            this@BleConnectionManager.gatt = null
                        }
                    }
                }
                return@GattCallback
            }

            // ANCS service found — get characteristics
            Log.i(TAG, "ANCS service found!")
            serviceDiscoveryRetries = 0

            // Service rediscovery can replace the characteristic objects on the
            // same link. Refresh handles while keeping existing ANCS subscriptions.
            if (notificationSourceChar != null && dataSourceChar != null) {
                Log.i(TAG, "ANCS already subscribed, checking companion service")
                notificationSourceChar = ancsService.getCharacteristic(AncsConstants.NOTIFICATION_SOURCE_UUID)
                controlPointChar = ancsService.getCharacteristic(AncsConstants.CONTROL_POINT_UUID)
                dataSourceChar = ancsService.getCharacteristic(AncsConstants.DATA_SOURCE_UUID)
                ams.attach(gatt)
                _healthControlReady.value = false
                watchdogJob?.cancel()
                scope.launch {
                    if (this@BleConnectionManager.gatt !== gatt) return@launch
                    readCompanionStatus()
                    subscribeToHealthControl()
                    subscribeToTools()
                }
                return@GattCallback
            }

            notificationSourceChar = ancsService.getCharacteristic(AncsConstants.NOTIFICATION_SOURCE_UUID)
            controlPointChar = ancsService.getCharacteristic(AncsConstants.CONTROL_POINT_UUID)
            dataSourceChar = ancsService.getCharacteristic(AncsConstants.DATA_SOURCE_UUID)

            if (notificationSourceChar == null || dataSourceChar == null) {
                Log.e(TAG, "Missing ANCS characteristics")
                _connectionState.value = ConnectionState.Error("ANCS characteristics missing")
                return@GattCallback
            }

            // Subscribe to Data Source FIRST (Apple recommendation),
            // then Notification Source
            subscribeToCharacteristic(dataSourceChar!!)
        },
        onNotificationSourceChanged = { data ->
            _notificationSourceEvents.tryEmit(data)
        },
        onDataSourceChanged = { data ->
            _dataSourceEvents.tryEmit(data)
        },
        onDescriptorWritten = { descriptor, status ->
            if (toolsTimedOut && descriptor.characteristic.uuid == AncsConstants.TOOLS_UUID) return@GattCallback
            descriptorTimeout?.cancel()
            descriptorAttempts = 0
            isWritingDescriptor = false
            if (status != BluetoothGatt.GATT_SUCCESS) {
                Log.e(TAG, "Descriptor write failed: $status for ${descriptor.characteristic.uuid}")
                when (descriptor.characteristic.uuid) {
                    // Without these there is no ANCS session: start over.
                    AncsConstants.DATA_SOURCE_UUID, AncsConstants.NOTIFICATION_SOURCE_UUID -> gatt?.disconnect()
                    AncsConstants.TOOLS_UUID -> {
                        clearTools()
                        processDescriptorWriteQueue()
                    }
                    // Companion subscriptions are optional: carry on with the queue.
                    else -> processDescriptorWriteQueue()
                }
                return@GattCallback
            }

            val charUuid = descriptor.characteristic.uuid
            when (charUuid) {
                AncsConstants.TOOLS_UUID -> {
                    val channel = descriptor.characteristic
                    if (toolsChannel == null) {
                        toolsChannel = channel
                        WatchTools.connected(context.applicationContext) { data ->
                            val current = toolsChannel ?: return@connected
                            val session = WatchTools.helloId
                            scope.launch {
                                if (toolsChannel === current && session == WatchTools.helloId) writeInteractive(current, data)
                            }
                        }
                    } else {
                        toolsChannel = channel // Rediscovery on the same connection.
                    }
                }
                AncsConstants.HEALTH_CONTROL_CHARACTERISTIC_UUID -> {
                    Log.i(TAG, "Subscribed to health control — health sync can start")
                    startLinkWatchdog()
                    _healthControlReady.value = true
                }
                AncsConstants.DATA_SOURCE_UUID -> {
                    Log.i(TAG, "Subscribed to Data Source, now subscribing to Notification Source")
                    notificationSourceChar?.let { subscribeToCharacteristic(it) }
                }
                AncsConstants.NOTIFICATION_SOURCE_UUID -> {
                    Log.i(TAG, "Subscribed to Notification Source — ANCS session active!")
                    gatt?.device?.address?.let { address ->
                        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                            .edit().putString(KEY_PAIRED_IPHONE, address).apply()
                    }
                    // The bonded-but-no-ANCS retry connects with autoReconnect off; a working
                    // session should reconnect on its own again.
                    if (targetDevice != null) autoReconnect = true
                    // Show initial name (may be truncated BLE name)
                    val deviceName = resolveDeviceName()
                    _connectionState.value = ConnectionState.Connected(deviceName)
                    // Read the real iPhone name from GAP service
                    readGapDeviceName()
                    // Read companion status to notify iPhone app
                    readCompanionStatus()
                    // Subscribe to call state and health control from companion app (if available)
                    scope.launch {
                        delay(500) // Small delay to avoid GATT queue congestion
                        subscribeToCallState()
                        // Then set up music control (AMS), once the reads above have settled
                        delay(1000)
                        this@BleConnectionManager.gatt?.let { g ->
                            ams.attach(g).forEach { subscribeToCharacteristic(it) }
                        }
                        subscribeToHealthControl()
                        subscribeToTools()
                    }
                }
                AmsConstants.ENTITY_UPDATE_UUID -> ams.onEntityUpdateSubscribed()
            }

            // Process next queued descriptor write
            processDescriptorWriteQueue()
        },
        onCharacteristicWritten = { characteristic, status ->
            if (status != BluetoothGatt.GATT_SUCCESS) {
                Log.e(TAG, "Characteristic write failed: $status for ${characteristic.uuid}")
            }
            // connectGatt supplies the main looper; finish before another link can start.
            completeCurrentWrite(characteristic.uuid, status)
        },
        onMtuChanged = { mtu, status ->
            Log.i(TAG, "MTU negotiated: $mtu (status=$status)")
            negotiatedMtu = if (status == BluetoothGatt.GATT_SUCCESS) mtu else 23
            // After MTU negotiation, discover services
            gatt?.discoverServices()
        },
        onCharacteristicReadCallback = { characteristic, value ->
            onCharacteristicRead(characteristic.uuid, value)
        },
        onCallStateChanged = { data ->
            _callStateEvents.tryEmit(data)
        },
        onOtherCharacteristicChanged = { uuid, data ->
            if (uuid == AncsConstants.TOOLS_UUID.toString().uppercase()) {
                if (toolsChannel != null) ToolFrame.decode(data)?.let(WatchTools::receive)
                true
            } else ams.onCharacteristicChanged(uuid, data)
        },
        onHealthControlChanged = { data ->
            if (data.isNotEmpty() && data[0].toInt() == CMD_PONG_BYTE) pongSinceLastPing = true
            _healthControlEvents.tryEmit(data)
        }
    )

    /**
     * Connect to a BLE device (iPhone).
     */
    fun connect(device: BluetoothDevice, autoReconnect: Boolean = true) {
        // Guard: skip if already connected or connecting to this device
        val currentState = _connectionState.value
        if (gatt != null && gatt?.device?.address == device.address &&
            (currentState is ConnectionState.Connected || currentState is ConnectionState.Connecting)) {
            Log.d(TAG, "Already connected/connecting to ${device.address}, skipping")
            return
        }

        reconnectJob?.cancel()
        this.autoReconnect = autoReconnect
        this.userDisconnected = false
        this.targetDevice = device
        this.serviceDiscoveryRetries = 0

        _connectionState.value = ConnectionState.Connecting(if (isTruncatedBleName(device.name ?: "")) "iPhone" else (device.name ?: "iPhone"))

        // A new link starts from scratch: stale characteristics would make it skip the ANCS subscription.
        clearCharacteristics()
        gatt?.close()
        gatt = connectGatt(device, autoConnect = false) // faster initial connection
    }

    /**
     * Reconnect to a previously bonded device using autoConnect.
     */
    fun reconnect(device: BluetoothDevice) {
        // Guard: skip if already connected or connecting to this device
        val currentState = _connectionState.value
        if (gatt != null && gatt?.device?.address == device.address &&
            (currentState is ConnectionState.Connected || currentState is ConnectionState.Connecting)) {
            Log.d(TAG, "Already connected/connecting to ${device.address}, skipping reconnect")
            return
        }

        reconnectJob?.cancel()
        this.targetDevice = device
        this.autoReconnect = true
        this.userDisconnected = false
        this.serviceDiscoveryRetries = 0

        _connectionState.value = ConnectionState.Connecting(if (isTruncatedBleName(device.name ?: "")) "iPhone" else (device.name ?: "iPhone"))

        clearCharacteristics()
        gatt?.close()
        gatt = connectGatt(device, autoConnect = true) // chipset whitelist, battery efficient
    }

    /**
     * GATT callbacks run on the main thread, like the coroutines that share this
     * class's state (characteristics, descriptor queue, reconnect job).
     * Null (Bluetooth off) is treated like a disconnect.
     */
    private fun connectGatt(device: BluetoothDevice, autoConnect: Boolean): BluetoothGatt? {
        val connection = device.connectGatt(
            context,
            autoConnect,
            gattCallback,
            BluetoothDevice.TRANSPORT_LE,
            BluetoothDevice.PHY_LE_1M_MASK,
            Handler(Looper.getMainLooper())
        )
        if (connection == null) {
            Log.w(TAG, "connectGatt failed (Bluetooth off?)")
            _connectionState.value = ConnectionState.Disconnected()
            if (autoReconnect) scheduleReconnect()
        }
        return connection
    }

    /**
     * Bluetooth was turned back on: reconnect right away instead of waiting for the backoff.
     * Falls back to the bonded iPhone when there is no target yet: a service started with
     * Bluetooth off sees no bonded devices, so it never set one.
     */
    fun onBluetoothOn() {
        if (userDisconnected || reconnectsByAdvertising) return
        val device = targetDevice ?: getBondedIPhone() ?: return
        reconnectDelay = INITIAL_RECONNECT_DELAY_MS
        reconnect(device)
    }

    /** The stack is gone: our BluetoothGatt is dead and no disconnect callback will come. */
    fun onBluetoothOff() {
        reconnectJob?.cancel()
        clearCharacteristics()
        gatt?.close()
        gatt = null
        _connectionState.value = ConnectionState.Disconnected("Bluetooth off")
    }

    /**
     * Write to the ANCS Control Point characteristic.
     */
    suspend fun writeControlPoint(data: ByteArray): Boolean {
        return writeInteractive(controlPointChar ?: return false, data)
    }

    /** Preserve interactive FIFO order ahead of background batches, even without B5. */
    private suspend fun writeInteractive(char: BluetoothGattCharacteristic, data: ByteArray): Boolean {
        if (gatt?.getService(char.service.uuid)?.getCharacteristic(char.uuid) !== char) return false
        val result = CompletableDeferred<Boolean>()
        val req = QueuedWrite(char, data, 0) { result.complete(it) }
        val firstHealth = characteristicWriteQueue.indexOfFirst { it.health }
        if (firstHealth < 0) characteristicWriteQueue.add(req) else characteristicWriteQueue.add(firstHealth, req)
        processCharacteristicWriteQueue()
        return result.await()
    }

    /** Cached real device name read from GAP characteristic */
    private var cachedDeviceName: String? = null

    /**
     * Resolve a user-friendly device name from the bonded device list or GATT connection.
     * BLE advertised names are often truncated (e.g., "AncsBrid" instead of "iPhone").
     */
    private fun resolveDeviceName(): String {
        // Return cached GAP name if available
        cachedDeviceName?.let { return it }

        // Check bonded devices for a full name
        val bluetoothManager = context.getSystemService(Context.BLUETOOTH_SERVICE) as BluetoothManager
        val adapter = bluetoothManager.adapter
        val bondedName = adapter?.bondedDevices?.firstOrNull { device ->
            device.address == gatt?.device?.address
        }?.name

        // Prefer the bonded name, fall back to GATT device name
        val rawName = bondedName ?: gatt?.device?.name ?: "iPhone"

        // If the name is a truncated BLE name, show "iPhone" instead
        return if (isTruncatedBleName(rawName)) "iPhone" else rawName
    }

    private fun isTruncatedBleName(name: String): Boolean {
        return name.startsWith("AncsBrid", ignoreCase = true) ||
            name.startsWith("AppleToWe", ignoreCase = true) ||
            name.startsWith("WearBrid", ignoreCase = true) ||
            name.startsWith("WearBridge", ignoreCase = true)
    }

    /**
     * Read the real device name from the GAP (Generic Access Profile) service.
     * The Device Name characteristic (0x2A00) contains the actual iPhone name
     * (e.g., "Karthik's iPhone Max") rather than the truncated BLE advertising name.
     */
    fun readGapDeviceName() {
        val gatt = this.gatt ?: return
        val gapServiceUuid = java.util.UUID.fromString("00001800-0000-1000-8000-00805f9b34fb")
        val deviceNameUuid = java.util.UUID.fromString("00002A00-0000-1000-8000-00805f9b34fb")
        val service = gatt.getService(gapServiceUuid) ?: return
        val char = service.getCharacteristic(deviceNameUuid) ?: return
        gatt.readCharacteristic(char)
        Log.i(TAG, "Reading GAP Device Name characteristic")
    }

    /**
     * Called from GattCallback when a characteristic read completes.
     * If it's the GAP Device Name, cache and broadcast it.
     */
    fun onCharacteristicRead(characteristicUuid: java.util.UUID, value: ByteArray) {
        val deviceNameUuid = java.util.UUID.fromString("00002A00-0000-1000-8000-00805f9b34fb")
        if (characteristicUuid == deviceNameUuid) {
            val name = String(value, Charsets.UTF_8)
            if (name.isNotBlank() && !isTruncatedBleName(name)) {
                cachedDeviceName = name
                Log.i(TAG, "GAP Device Name: $name")
                _connectionState.value = ConnectionState.Connected(name)
                onDeviceNameResolved?.invoke(name)
            }
        }
    }

    /** Callback to notify the UI when the real device name is resolved */
    var onDeviceNameResolved: ((String) -> Unit)? = null

    /**
     * Read the companion app's status characteristic to notify the iPhone app
     * that the watch has connected. This triggers didReceiveRead on the iOS side.
     */
    private fun readCompanionStatus() {
        val gatt = this.gatt ?: return
        val companionServiceUuid = java.util.UUID.fromString("A0E3D5B1-4C6F-4E8A-9B2D-7F1E3A5C8D0B")
        val statusCharUuid = java.util.UUID.fromString("A0E3D5B2-4C6F-4E8A-9B2D-7F1E3A5C8D0B")
        val service = gatt.getService(companionServiceUuid)
        if (service != null) {
            val char = service.getCharacteristic(statusCharUuid)
            if (char != null) {
                gatt.readCharacteristic(char)
                Log.i(TAG, "Reading companion status characteristic to notify iPhone app")
            } else {
                Log.d(TAG, "Companion status characteristic not found")
            }
        } else {
            Log.d(TAG, "Companion service not found — iPhone companion app may not be running")
        }
    }

    private fun subscribeToTools() {
        if (toolsTimedOut) return
        val channel = gatt?.getService(AncsConstants.COMPANION_SERVICE_UUID)
            ?.getCharacteristic(AncsConstants.TOOLS_UUID)
        if (channel != null) subscribeToCharacteristic(channel) else clearTools()
    }

    private fun clearTools() {
        if (toolsChannel != null) WatchTools.disconnected()
        toolsChannel = null
    }

    // Quarantine B7 until a fresh GATT instance. A late B7 callback cannot
    // complete another operation; Android still serializes submissions.
    private fun disableTimedOutTools() {
        toolsTimedOut = true
        clearTools()
        descriptorWriteQueue.removeAll { it.first.uuid == AncsConstants.TOOLS_UUID }
        processDescriptorWriteQueue()
    }

    fun subscribeToCallState() {
        val gatt = this.gatt ?: return
        val service = gatt.getService(AncsConstants.COMPANION_SERVICE_UUID) ?: run {
            Log.d(TAG, "subscribeToCallState: companion service not found")
            return
        }
        val char = service.getCharacteristic(AncsConstants.CALL_STATE_CHARACTERISTIC_UUID) ?: run {
            Log.d(TAG, "subscribeToCallState: call state characteristic not found")
            return
        }
        subscribeToCharacteristic(char)
        Log.i(TAG, "Subscribing to call state characteristic")
    }

    /**
     * Subscribe to the health control characteristic (…B5) from the iOS companion app.
     * Subsequent calls on a live subscription leave its sender running.
     */
    fun subscribeToHealthControl() {
        if (_healthControlReady.value) return
        val gatt = this.gatt ?: return
        val service = gatt.getService(AncsConstants.COMPANION_SERVICE_UUID) ?: run {
            Log.d(TAG, "subscribeToHealthControl: companion service not found")
            return
        }
        val char = service.getCharacteristic(AncsConstants.HEALTH_CONTROL_CHARACTERISTIC_UUID) ?: run {
            Log.d(TAG, "subscribeToHealthControl: health control characteristic not found")
            return
        }
        subscribeToCharacteristic(char)
        Log.i(TAG, "Subscribing to health control characteristic")
    }

    /**
     * Queue a serialized write to a companion-service characteristic (health bridge).
     * BLE permits one outstanding GATT operation; writes complete via
     * onCharacteristicWritten, which drives the queue.
     *
     * GATT callbacks use the main looper. Enqueue from any caller on Main.
     */
    fun enqueueWrite(characteristicUuid: UUID, payload: ByteArray, onResult: (Boolean) -> Unit = {}) {
        val link = gatt
        scope.launch {
            if (link == null || gatt !== link || !_healthControlReady.value) {
                onResult(false)
                return@launch
            }
            val char = link.getService(AncsConstants.COMPANION_SERVICE_UUID)?.getCharacteristic(characteristicUuid)
            if (char == null) {
                onResult(false)
                return@launch
            }
            characteristicWriteQueue.add(QueuedWrite(char, payload, 0, onResult = onResult))
            processCharacteristicWriteQueue()
        }
    }

    /** Main-confined completion of the in-flight queued write. */
    private fun completeCurrentWrite(uuid: UUID, status: Int) {
        val req = currentWrite ?: return
        if (req.uuid != uuid) return
        writeTimeout?.cancel()
        currentWrite = null
        req.onResult(status == BluetoothGatt.GATT_SUCCESS)
        processDescriptorWriteQueue()
    }

    private fun processCharacteristicWriteQueue() {
        if (currentWrite != null || isWritingDescriptor) return
        val gatt = this.gatt ?: run {
            failAllQueuedWrites("no GATT connection")
            return
        }
        var next = characteristicWriteQueue.poll() ?: return
        // Never execute delayed shutter/ring actions after a congested GATT queue drains.
        while (next.uuid == AncsConstants.TOOLS_UUID && (next.characteristic !== toolsChannel ||
                next.toolsSession != WatchTools.helloId ||
                android.os.SystemClock.elapsedRealtime() - next.enqueuedAt > 5_000)) {
            next.onResult(false)
            next = characteristicWriteQueue.poll() ?: return
        }
        val req = next
        currentWrite = req
        val accepted = gatt.writeCharacteristic(
            req.characteristic, req.payload, BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT
        ) == BluetoothStatusCodes.SUCCESS
        if (accepted) {
            // A late callback cannot be attributed to a second write of the same
            // UUID. Reset the link before retrying on a fresh GATT instance.
            writeTimeout = scope.launch {
                delay(30_000)
                if (currentWrite === req && this@BleConnectionManager.gatt === gatt) {
                    if (req.uuid == AncsConstants.TOOLS_UUID) {
                        currentWrite = null
                        req.onResult(false)
                        disableTimedOutTools()
                    } else forceLinkReset()
                }
            }
        } else {
            // Reads or subscriptions may still occupy the stack.
            currentWrite = null
            if (req.attempts < MAX_WRITE_ATTEMPTS) {
                characteristicWriteQueue.addFirst(req.copy(attempts = req.attempts + 1))
                scope.launch {
                    delay(WRITE_RETRY_DELAY_MS)
                    processCharacteristicWriteQueue()
                }
            } else {
                failWrite(req, "writeCharacteristic rejected after $MAX_WRITE_ATTEMPTS attempts")
                processCharacteristicWriteQueue()
            }
        }
    }

    private fun failWrite(req: QueuedWrite, reason: String) {
        Log.e(TAG, "Write to ${req.uuid} failed: $reason")
        req.onResult(false)
    }

    private fun failAllQueuedWrites(reason: String) {
        writeTimeout?.cancel()
        val active = currentWrite
        currentWrite = null
        if (active != null) failWrite(active, reason)
        while (characteristicWriteQueue.isNotEmpty()) {
            failWrite(characteristicWriteQueue.poll()!!, reason)
        }
    }

    /**
     * Write quick reply payload to the iPhone companion app via BLE.
     * Format: "callerName|replyMessage"
     */
    fun writeQuickReply(payload: String) {
        val gatt = this.gatt ?: run {
            Log.e(TAG, "writeQuickReply: no GATT connection")
            return
        }
        val service = gatt.getService(AncsConstants.COMPANION_SERVICE_UUID) ?: run {
            Log.e(TAG, "writeQuickReply: companion service not found")
            return
        }
        val char = service.getCharacteristic(AncsConstants.QUICK_REPLY_CHARACTERISTIC_UUID) ?: run {
            Log.e(TAG, "writeQuickReply: quick reply characteristic not found")
            return
        }
        val data = payload.toByteArray(Charsets.UTF_8)
        scope.launch {
            if (!writeInteractive(char, data)) Log.w(TAG, "Quick reply write failed")
        }
    }

    fun disconnect() {
        autoReconnect = false
        userDisconnected = true
        reconnectJob?.cancel()
        gatt?.disconnect()
        gatt?.close()
        gatt = null
        clearCharacteristics()
        targetDevice = null
        _connectionState.value = ConnectionState.Idle
    }

    /**
     * Link watchdog (protocol §Link watchdog). Runs while the …B5 subscription
     * is active: sends PING every 60 s; after two consecutive unanswered PINGs
     * the link is treated as a zombie (silently dead — no disconnect callback,
     * observed on hardware) and force-reset so the reconnect machinery takes
     * over. Restarting is idempotent (each B5 subscription re-arms it).
     */
    private fun startLinkWatchdog() {
        scope.launch {
            watchdogJob?.cancel()
            pongSinceLastPing = true // grace: a PONG from the HELLO-time PING counts
            missedPongs = 0
            watchdogJob = launch {
                while (isActive) {
                    delay(PING_INTERVAL_MS)
                    if (_connectionState.value !is ConnectionState.Connected) break
                    if (pongSinceLastPing) missedPongs = 0 else missedPongs++
                    pongSinceLastPing = false
                    if (missedPongs >= MAX_MISSED_PONGS) {
                        Log.w(TAG, "Link watchdog: no PONG after $missedPongs pings — forcing reconnect")
                        forceLinkReset()
                        break
                    }
                    enqueueWrite(
                        AncsConstants.HEALTH_CONTROL_CHARACTERISTIC_UUID,
                        byteArrayOf(CMD_PING_BYTE.toByte())
                    )
                }
            }
        }
    }

    /**
     * Zombie-link recovery: a silently dead GATT link never delivers
     * onDisconnected, so a plain disconnect() goes nowhere (observed on
     * hardware — the app believed it was connected forever). Do everything
     * onDisconnected would have done, plus a hard close, then reconnect.
     * Keeps autoReconnect and the target device; iOS state-restores its app
     * when we connect again.
     */
    fun forceLinkReset() {
        val g = gatt
        Log.w(TAG, "Watchdog zombie-link reset: hard teardown + reconnect")
        try { g?.disconnect() } catch (e: Exception) {
            Log.w(TAG, "disconnect() during reset: ${e.message}")
        }
        try { g?.close() } catch (e: Exception) {
            Log.w(TAG, "close() during reset: ${e.message}")
        }
        gatt = null
        clearCharacteristics()
        _connectionState.value = ConnectionState.Disconnected()
        if (autoReconnect && targetDevice != null) {
            scheduleReconnect()
        }
    }

    /**
     * Get the bonded iPhone device if one exists.
     */
    fun getBondedIPhone(): BluetoothDevice? = bondedIPhone(context)

    private fun subscribeToCharacteristic(characteristic: BluetoothGattCharacteristic) {
        val gatt = this.gatt ?: return

        gatt.setCharacteristicNotification(characteristic, true)

        val descriptor = characteristic.getDescriptor(AncsConstants.CCCD_UUID)
        if (descriptor == null) {
            Log.e(TAG, "CCCD not found for ${characteristic.uuid}")
            return
        }

        // Queue the write since BLE only allows one outstanding GATT operation at a time
        descriptorWriteQueue.add(characteristic to descriptor)
        if (!isWritingDescriptor) {
            processDescriptorWriteQueue()
        }
    }

    private fun processDescriptorWriteQueue() {
        if (isWritingDescriptor || currentWrite != null) return
        if (descriptorWriteQueue.isEmpty()) return processCharacteristicWriteQueue()
        val gatt = this.gatt ?: return
        val entry = descriptorWriteQueue.poll() ?: return
        isWritingDescriptor = true
        if (gatt.writeDescriptor(entry.second, BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE) == BluetoothStatusCodes.SUCCESS) {
            descriptorTimeout = scope.launch {
                delay(30_000)
                if (isWritingDescriptor && this@BleConnectionManager.gatt === gatt) {
                    if (entry.first.uuid == AncsConstants.TOOLS_UUID) {
                        descriptorAttempts = 0
                        isWritingDescriptor = false
                        disableTimedOutTools()
                    } else forceLinkReset()
                }
            }
        } else if (++descriptorAttempts <= MAX_WRITE_ATTEMPTS) {
            // A discovery read may still be in progress. Rejection has no callback.
            Log.w(TAG, "writeDescriptor rejected for ${entry.first.uuid}, retrying")
            scope.launch {
                delay(300)
                if (this@BleConnectionManager.gatt === gatt) {
                    descriptorWriteQueue.addFirst(entry)
                    isWritingDescriptor = false
                    processDescriptorWriteQueue()
                }
            }
        } else {
            descriptorAttempts = 0
            isWritingDescriptor = false
            when (entry.first.uuid) {
                AncsConstants.DATA_SOURCE_UUID, AncsConstants.NOTIFICATION_SOURCE_UUID -> gatt.disconnect()
                else -> processDescriptorWriteQueue()
            }
        }
    }

    /** In [ReconnectMode.ADVERTISE] the iPhone reconnects to us; AncsService advertises for it. */
    private val reconnectsByAdvertising: Boolean
        get() = ReconnectMode.get(context) == ReconnectMode.ADVERTISE

    private fun scheduleReconnect() {
        if (reconnectsByAdvertising) return
        reconnectJob?.cancel()
        reconnectJob = scope.launch {
            Log.i(TAG, "Scheduling reconnect in ${reconnectDelay}ms")
            delay(reconnectDelay)
            reconnectDelay = (reconnectDelay * 2).coerceAtMost(MAX_RECONNECT_DELAY_MS)
            targetDevice?.let { reconnect(it) }
        }
    }

    private fun clearCharacteristics() {
        toolsTimedOut = false
        clearTools()
        notificationSourceChar = null
        controlPointChar = null
        dataSourceChar = null
        _healthControlReady.value = false
        negotiatedMtu = 23
        watchdogJob?.cancel()
        failAllQueuedWrites("link closed")
        descriptorWriteQueue.clear()
        descriptorTimeout?.cancel()
        descriptorAttempts = 0
        isWritingDescriptor = false
        ams.reset()
    }

    fun destroy() {
        clearCharacteristics()
        autoReconnect = false
        reconnectJob?.cancel()
        watchdogJob?.cancel()
        watchdogJob = null
        gatt?.disconnect()
        gatt?.close()
        gatt = null
    }
}
