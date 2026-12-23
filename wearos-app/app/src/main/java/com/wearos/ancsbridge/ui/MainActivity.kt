package com.wearos.ancsbridge.ui

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Bundle
import android.os.PowerManager
import android.provider.Settings
import android.util.Log
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.viewModels
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.content.ContextCompat
import androidx.health.connect.client.HealthConnectClient
import androidx.health.connect.client.HealthConnectFeatures
import androidx.health.connect.client.PermissionController
import androidx.health.connect.client.permission.HealthPermission
import androidx.health.connect.client.records.ActiveCaloriesBurnedRecord
import androidx.health.connect.client.records.DistanceRecord
import androidx.health.connect.client.records.ExerciseSessionRecord
import androidx.health.connect.client.records.HeartRateRecord
import androidx.health.connect.client.records.SleepSessionRecord
import androidx.lifecycle.lifecycleScope
import com.wearos.ancsbridge.ancs.AncsService
import com.wearos.ancsbridge.ancs.NotificationActionReceiver
import com.wearos.ancsbridge.ui.theme.AncsBridgeTheme
import kotlinx.coroutines.launch
import com.wearos.ancsbridge.viewmodel.MainViewModel

internal val STARTUP_REQUIRED_PERMISSIONS = listOf(
    Manifest.permission.BLUETOOTH_CONNECT,
    Manifest.permission.BLUETOOTH_SCAN,
    Manifest.permission.POST_NOTIFICATIONS,
)

internal fun canStartBridge(granted: (String) -> Boolean): Boolean = STARTUP_REQUIRED_PERMISSIONS.all(granted)

internal fun shortcutPage(page: String?, legacyTools: Boolean): String = when (page) {
    "camera", "find", "status", "health_hub", "sleep" -> page
    null -> if (legacyTools) "tools" else "home"
    else -> "home"
}

class MainActivity : ComponentActivity() {

    private val viewModel: MainViewModel by viewModels()
    private var startupReady by mutableStateOf(false)
    private var launchSequence by mutableStateOf(0)

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        dismissLocalCard(intent)
        setIntent(intent)
        if (intent.hasExtra("wearbridge_page") || intent.getBooleanExtra("open_tools", false)) launchSequence++
    }

    private val permissionLauncher = registerForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions()
    ) {
        refreshStartupAccess()
    }

    /** Optional: background body-sensor consent (API 33+), requested only after foreground BODY_SENSORS. */
    private val backgroundSensorLauncher = registerForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { granted ->
        Log.i("MainActivity", "Background body-sensor consent granted: $granted")
        requestHealthConnectPermissions()
    }

    private val healthConnectLauncher = registerForActivityResult(
        PermissionController.createRequestPermissionResultContract()
    ) { granted ->
        // Count only; grants per metric are read by the reader on each poll.
        Log.i("MainActivity", "Health Connect permissions granted: ${granted.size}")
    }

    private val advertisePermissionLauncher = registerForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { granted ->
        if (granted) viewModel.pairWithoutApp()
        else viewModel.showPairWithoutAppPermissionDenied()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState == null) dismissLocalCard(intent)

        requestPermissionsIfNeeded()

        setContent {
            AncsBridgeTheme {
                if (startupReady) {
                    key(launchSequence) {
                        val destination = shortcutPage(intent.getStringExtra("wearbridge_page"),
                            intent.getBooleanExtra("open_tools", false))
                        MainScreen(viewModel, ::requestAdvertisePermissionAndPair, destination,
                            ::requestHealthAccessFromHome, ::promptBatteryExemptionIfNeeded)
                    }
                } else {
                    StartupPermissionScreen {
                        startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName")))
                    }
                }
            }
        }
    }

    private fun dismissLocalCard(intent: Intent) {
        if (intent.action != NotificationActionReceiver.ACTION_LOCAL_DISMISS) return
        val uid = intent.getLongExtra(NotificationActionReceiver.EXTRA_NOTIFICATION_UID, -1)
        if (uid >= 0) AncsService.onLocalDismiss(uid)
        intent.removeExtra(NotificationActionReceiver.EXTRA_NOTIFICATION_UID)
    }

    override fun onResume() {
        super.onResume()
        refreshStartupAccess()
    }

    // Compose can draw before the permission dialog returns. Keep bond lookup,
    // scanning and foreground service startup behind the same permission check.
    private fun refreshStartupAccess() {
        val allowed = canStartBridge { checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }
        if (allowed && !startupReady) viewModel.startService()
        startupReady = allowed
    }

    private fun requestPermissionsIfNeeded() {
        val needed = STARTUP_REQUIRED_PERMISSIONS.filter {
            ContextCompat.checkSelfPermission(this, it) != PackageManager.PERMISSION_GRANTED
        }

        if (needed.isEmpty()) {
            refreshStartupAccess()
        } else {
            permissionLauncher.launch(needed.toTypedArray())
        }
    }

    private val healthLauncher = registerForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions()
    ) { requestOptionalHealthPermissions() }

    internal fun requestHealthAccessFromHome() {
        val missing = listOf(Manifest.permission.BODY_SENSORS, Manifest.permission.ACTIVITY_RECOGNITION)
            .filter { checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED }
        if (missing.isEmpty()) requestOptionalHealthPermissions()
        else healthLauncher.launch(missing.toTypedArray())
    }

    private fun requestAdvertisePermissionAndPair() {
        if (ContextCompat.checkSelfPermission(
                this,
                Manifest.permission.BLUETOOTH_ADVERTISE
            ) == PackageManager.PERMISSION_GRANTED
        ) {
            viewModel.pairWithoutApp()
        } else {
            advertisePermissionLauncher.launch(Manifest.permission.BLUETOOTH_ADVERTISE)
        }
    }

    /**
     * Optional chain: background body-sensor consent, then Health Connect.
     * Each step is skipped when not applicable, so a denial never blocks the next.
     */
    private fun requestOptionalHealthPermissions() {
        val bodyGranted = ContextCompat.checkSelfPermission(this, Manifest.permission.BODY_SENSORS) ==
            PackageManager.PERMISSION_GRANTED
        val bgGranted = ContextCompat.checkSelfPermission(this, Manifest.permission.BODY_SENSORS_BACKGROUND) ==
            PackageManager.PERMISSION_GRANTED
        if (bodyGranted && !bgGranted) {
            backgroundSensorLauncher.launch(Manifest.permission.BODY_SENSORS_BACKGROUND)
        } else {
            requestHealthConnectPermissions()
        }
    }

    private fun requestHealthConnectPermissions() {
        lifecycleScope.launch {
            try {
                if (HealthConnectClient.getSdkStatus(this@MainActivity) != HealthConnectClient.SDK_AVAILABLE) return@launch
                val client = HealthConnectClient.getOrCreate(this@MainActivity)
                val permissions = mutableSetOf(
                    HealthPermission.getReadPermission(SleepSessionRecord::class),
                    HealthPermission.getReadPermission(ExerciseSessionRecord::class),
                    HealthPermission.getReadPermission(HeartRateRecord::class),
                    HealthPermission.getReadPermission(DistanceRecord::class),
                    // Active energy only; total calories include resting energy.
                    HealthPermission.getReadPermission(ActiveCaloriesBurnedRecord::class)
                )
                if (client.features.getFeatureStatus(HealthConnectFeatures.FEATURE_READ_HEALTH_DATA_IN_BACKGROUND)
                    == HealthConnectFeatures.FEATURE_STATUS_AVAILABLE) {
                    permissions += HealthPermission.PERMISSION_READ_HEALTH_DATA_IN_BACKGROUND
                }
                val granted = client.permissionController.getGrantedPermissions()
                val missing = permissions - granted
                if (missing.isNotEmpty()) {
                    healthConnectLauncher.launch(missing)
                }
            } catch (e: Exception) {
                Log.w("MainActivity", "Health Connect unavailable: ${e.javaClass.simpleName}")
            }
        }
    }

    /**
     * OnePlus Watch 3 battery management kills background BLE unless the app is
     * exempt from battery optimization (the <12h-battery failure mode seen in
     * commercial bridge apps). Prompted once per install.
     */
    private fun promptBatteryExemptionIfNeeded() {
        val pm = getSystemService(PowerManager::class.java)
        if (pm.isIgnoringBatteryOptimizations(packageName)) {
            android.widget.Toast.makeText(this, "Background access already allowed", android.widget.Toast.LENGTH_SHORT).show()
            return
        }
        try {
            startActivity(
                Intent(
                    Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                    Uri.parse("package:$packageName")
                )
            )
        } catch (e: Exception) {
            android.widget.Toast.makeText(this, "Check battery settings on this watch", android.widget.Toast.LENGTH_SHORT).show()
            Log.w("MainActivity", "Battery exemption prompt failed: ${e.javaClass.simpleName}")
        }
    }
}
