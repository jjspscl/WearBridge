package com.wearos.ancsbridge.viewmodel

import android.annotation.SuppressLint
import android.content.BroadcastReceiver
import android.content.IntentFilter
import android.app.Application
import android.bluetooth.le.ScanResult
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.os.BatteryManager
import android.util.Log
import androidx.core.content.ContextCompat
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import androidx.room.InvalidationTracker
import com.wearos.ancsbridge.ams.AmsMediaSession
import com.wearos.ancsbridge.ancs.AncsService
import com.wearos.ancsbridge.ble.AncsAdvertiser
import com.wearos.ancsbridge.ble.BleConnectionManager
import com.wearos.ancsbridge.ble.BleScanner
import com.wearos.ancsbridge.ble.ReconnectMode
import com.wearos.ancsbridge.health.HealthDatabase
import com.wearos.ancsbridge.model.ConnectionState
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.flow.catch
import kotlinx.coroutines.flow.conflate
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.emitAll
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.flow.flowOn
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

@SuppressLint("MissingPermission")
class MainViewModel(application: Application) : AndroidViewModel(application) {

    /** Local watch battery snapshot for Device Status. */
    data class WatchBattery(val percent: Int, val charging: Boolean)

    private companion object {
        // Long enough to walk through iPhone Settings -> Bluetooth
        const val PAIRING_WINDOW_MS = 120_000L
    }

    private val scanner = BleScanner(application)
    private val advertiser = AncsAdvertiser(application)

    private val _isScanning = MutableStateFlow(false)
    val isScanning: StateFlow<Boolean> = _isScanning.asStateFlow()

    // Observe the service's shared connection state directly
    val connectionState: StateFlow<ConnectionState> = AncsService.sharedConnectionState
    val healthMtuBlocked = AncsService.healthMtuBlocked

    private val _scanStatus = MutableStateFlow("")
    val scanStatus: StateFlow<String> = _scanStatus.asStateFlow()

    private var scanJob: Job? = null

    val isBluetoothEnabled: Boolean get() = scanner.isBluetoothEnabled

    private val discoveredAppleDevices = mutableMapOf<String, ScanResult>()

    /**
     * Scan for Apple devices for 5 seconds, then connect to the strongest signal.
     * No device list is rendered — the scan runs silently with status updates.
     */
    fun scanAndConnect() {
        if (_isScanning.value) return
        _isScanning.value = true
        _scanStatus.value = "Looking for WearBridge app..."
        discoveredAppleDevices.clear()

        scanJob = viewModelScope.launch {
            // Phase 1: Scan for companion app (10 seconds)
            var found = false
            launch {
                delay(10_000)
                if (_isScanning.value && !found) {
                    _scanStatus.value = "WearBridge app not found.\nOpen it on your iPhone."
                    stopScan()
                }
            }

            try {
                scanner.scanForCompanion().collect { result ->
                    found = true
                    val name = result.device.name ?: result.device.address
                    Log.i("MainViewModel", "Found companion: $name rssi=${result.rssi}")
                    _scanStatus.value = "Found iPhone! Connecting..."
                    stopScan()
                    ReconnectMode.set(getApplication(), ReconnectMode.AUTO_CONNECT)
                    connectToDevice(result.device.address)
                    return@collect
                }
            } catch (e: Exception) {
                _scanStatus.value = "Scan error: ${e.message}"
                _isScanning.value = false
            }
        }
    }

    /**
     * Pair with no companion app on the iPhone: the watch advertises as an ANCS accessory
     * (service solicitation), the user taps it in iPhone Settings -> Bluetooth, and the iPhone
     * connects to the watch. AncsService then attaches as GATT client, bonds and subscribes.
     * From then on the iPhone does the reconnecting ([ReconnectMode.ADVERTISE]).
     */
    fun pairWithoutApp() {
        if (_isScanning.value) return
        _isScanning.value = true
        _scanStatus.value = "On iPhone: Settings →\nBluetooth → tap\n\"${advertiser.advertisedName}\""

        scanJob = viewModelScope.launch {
            try {
                val device = withTimeoutOrNull(PAIRING_WINDOW_MS) { advertiser.advertise().first() }
                if (device == null) {
                    stopScan()
                    _scanStatus.value = "iPhone didn't connect.\nTap Pair Without App\nto try again."
                    return@launch
                }
                Log.i("MainViewModel", "iPhone linked in: ${device.address}")
                _scanStatus.value = "iPhone connected!\nAccept the pairing\nrequest on it."
                ReconnectMode.set(getApplication(), ReconnectMode.ADVERTISE)
                connectToDevice(device.address)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                _scanStatus.value = "Advertising error: ${e.message}"
                _isScanning.value = false
            }
        }
    }

    /** True while the B5 health subscription is live; Sync Now needs it. */
    val healthControlReady = AncsService.healthControlReady

    /** Sync Now for the connected session. False means no live health link: report offline. */
    fun requestHealthSync(): Boolean = AncsService.requestHealthSync()

    /**
     * A loaded value for Device Status. A missing [Reading] (null flow item) means not loaded yet;
     * [value] null means the reading is unavailable.
     */
    data class Reading<out T>(val value: T?)

    /** Observe only while Device Status is visible. Conflate invalidations before
     * COUNT(*) so marking a backlog of sent rows cannot issue a query per write. */
    fun observeBufferedHealthCount(): Flow<Reading<Int>> = flow<Reading<Int>> {
        val db = HealthDatabase.get(getApplication())
        val changes = callbackFlow {
            val observer = object : InvalidationTracker.Observer("health_records") {
                override fun onInvalidated(tables: Set<String>) { trySend(Unit) }
            }
            db.invalidationTracker.addObserver(observer)
            trySend(Unit)
            awaitClose { db.invalidationTracker.removeObserver(observer) }
        }
        emitAll(bufferedCounts(changes, android.os.SystemClock::elapsedRealtime, db.healthDao()::bufferedCount)
            .map { Reading(it) })
    }.flowOn(Dispatchers.IO).catch { e ->
        if (e is CancellationException) throw e
        Log.w("MainViewModel", "Pending count unavailable: ${e.javaClass.simpleName}")
        emit(Reading(null))
    }

    /**
     * Local watch battery from the sticky ACTION_BATTERY_CHANGED broadcast. The receiver exists only
     * while the collector is started and is unregistered when collection stops. Nothing is polled.
     */
    fun observeWatchBattery(): Flow<Reading<WatchBattery>> = callbackFlow<Reading<WatchBattery>> {
        val context = getApplication<Application>()
        val filter = IntentFilter(Intent.ACTION_BATTERY_CHANGED)
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(c: Context, intent: Intent) {
                trySend(Reading(readBattery(intent)))
            }
        }
        // Registration returns the sticky value; avoid a second binder request.
        val initial = ContextCompat.registerReceiver(context, receiver, filter, ContextCompat.RECEIVER_NOT_EXPORTED)
        trySend(Reading(readBattery(initial)))
        awaitClose {
            try {
                context.unregisterReceiver(receiver)
            } catch (e: IllegalArgumentException) {
                Log.w("MainViewModel", "Battery receiver already unregistered")
            }
        }
    }.conflate().distinctUntilChanged().catch { e ->
        if (e is CancellationException) throw e
        Log.w("MainViewModel", "Battery unavailable: ${e.javaClass.simpleName}")
        emit(Reading(null))
    }

    private fun readBattery(intent: Intent?): WatchBattery? {
        if (intent == null) return null
        val level = intent.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
        val scale = intent.getIntExtra(BatteryManager.EXTRA_SCALE, -1)
        if (level !in 0..scale || scale <= 0) return null
        val status = intent.getIntExtra(BatteryManager.EXTRA_STATUS, BatteryManager.BATTERY_STATUS_UNKNOWN)
        val charging = status == BatteryManager.BATTERY_STATUS_CHARGING ||
            status == BatteryManager.BATTERY_STATUS_FULL
        return WatchBattery(percent = (level * 100L / scale).toInt(), charging = charging)
    }

    fun showPairWithoutAppPermissionDenied() {
        _scanStatus.value = "Nearby devices permission is needed\nfor pairing without the app."
    }

    private fun connectToBestDevice() {
        if (discoveredAppleDevices.isEmpty()) {
            _scanStatus.value = "No Apple devices found"
            return
        }

        // Pick the device with the strongest signal
        val best = discoveredAppleDevices.values
            .sortedByDescending { it.rssi }
            .first()

        val name = best.device.name ?: best.device.address
        Log.i("MainViewModel", "Connecting to best Apple device: $name rssi=${best.rssi}")
        _scanStatus.value = "Connecting to $name..."
        connectToDevice(best.device.address)
    }

    fun stopScan() {
        scanJob?.cancel()
        scanJob = null
        _isScanning.value = false
    }

    fun connectToDevice(address: String) {
        stopScan()

        val context = getApplication<Application>()
        val intent = Intent(context, AncsService::class.java).apply {
            action = AncsService.ACTION_CONNECT
            putExtra(AncsService.EXTRA_DEVICE_ADDRESS, address)
        }
        context.startForegroundService(intent)
    }

    /**
     * Connect directly to a device by its Bluetooth MAC address.
     * Used when we know the iPhone's classic BT address from Settings.
     */
    fun connectByAddress(address: String) {
        val context = getApplication<Application>()
        val intent = Intent(context, AncsService::class.java).apply {
            action = AncsService.ACTION_CONNECT
            putExtra(AncsService.EXTRA_DEVICE_ADDRESS, address)
        }
        context.startForegroundService(intent)
    }

    fun startService() {
        val context = getApplication<Application>()
        val intent = Intent(context, AncsService::class.java).apply {
            action = AncsService.ACTION_START
        }
        context.startForegroundService(intent)
    }

    fun stopService() {
        val context = getApplication<Application>()
        val intent = Intent(context, AncsService::class.java).apply {
            action = AncsService.ACTION_STOP
        }
        context.startService(intent)
    }

    fun disconnect() {
        val context = getApplication<Application>()
        val intent = Intent(context, AncsService::class.java).apply {
            action = AncsService.ACTION_DISCONNECT
        }
        context.startService(intent)
    }

    fun hasBondedIPhone(): Boolean = BleConnectionManager.bondedIPhone(getApplication()) != null

    /**
     * Clear all WearBridge notifications from the watch.
     * Frees up slots so new notifications can come through.
     */
    fun clearAllNotifications() {
        val context = getApplication<Application>()
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        // Cancel all except the foreground service (ID 1) and now-playing notifications
        nm.activeNotifications.forEach { sbn ->
            if (sbn.id != 1 && sbn.id != AmsMediaSession.NOTIFICATION_ID) {
                nm.cancel(sbn.id)
            }
        }
        // Also tell the service to reset its tracking
        val intent = Intent(context, AncsService::class.java).apply {
            action = AncsService.ACTION_CLEAR_ALL
        }
        context.startService(intent)
    }

    override fun onCleared() {
        super.onCleared()
        stopScan()
        // The GATT server holds the iPhone's incoming link until AncsService attaches
        advertiser.close()
    }
}
