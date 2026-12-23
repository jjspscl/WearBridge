package com.wearos.ancsbridge.probe

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.pm.PackageManager
import android.os.Bundle
import android.view.Gravity
import android.widget.Button
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import androidx.health.connect.client.HealthConnectClient
import androidx.health.services.client.HealthServices
import androidx.health.services.client.PassiveListenerService
import androidx.health.services.client.data.PassiveListenerConfig
import androidx.health.services.client.data.UserActivityInfo
import androidx.health.services.client.data.UserActivityState

private val Context.report get() = getSharedPreferences("probe", Context.MODE_PRIVATE)

/** Separate package and service registration. Never request sensor data or record event times. */
class CountService : PassiveListenerService() {
    override fun onUserActivityInfoReceived(info: UserActivityInfo) {
        if (!report.getBoolean("counting", false)) return
        val count = report.getInt("callbacks", 0)
        val editor = report.edit().putInt("callbacks", count + 1)
        if (info.userActivityState == UserActivityState.USER_ACTIVITY_ASLEEP) {
            editor.putInt("asleepCallbacks", report.getInt("asleepCallbacks", 0) + 1)
        }
        editor.apply()
    }

    override fun onPermissionLost() {
        report.edit().putBoolean("counting", false).apply()
    }
}

class ProbeActivity : Activity() {
    private val client by lazy { HealthServices.getClient(this).passiveMonitoringClient }
    private lateinit var result: TextView
    private lateinit var toggle: Button
    private val permission = Manifest.permission.ACTIVITY_RECOGNITION
    private var supported = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val pad = (resources.displayMetrics.density * 28).toInt()
        result = TextView(this).apply { gravity = Gravity.CENTER }
        toggle = Button(this).apply {
            setOnClickListener {
                when {
                    report.getBoolean("counting", false) -> register(false)
                    checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED -> register(true)
                    else -> requestPermissions(arrayOf(permission), 1)
                }
            }
        }
        val column = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            setPadding(pad, pad, pad, pad)
            addView(result)
            addView(toggle)
        }
        setContentView(ScrollView(this).apply { addView(column) })
        val hc = runCatching { HealthConnectClient.getSdkStatus(this) }.getOrNull()
        report.edit().putBoolean("hcChecked", hc != null)
            .putBoolean("hcAvailable", hc == HealthConnectClient.SDK_AVAILABLE)
            .putBoolean("hcUpdateRequired", hc == HealthConnectClient.SDK_UNAVAILABLE_PROVIDER_UPDATE_REQUIRED)
            .putBoolean("checked", false).remove("asleep").remove("passive").remove("states").apply()
        val future = client.getCapabilitiesAsync()
        future.addListener({
            val caps = runCatching { future.get() }.getOrNull()
            if (caps != null) {
                supported = UserActivityState.USER_ACTIVITY_ASLEEP in caps.supportedUserActivityStates
                report.edit().putBoolean("checked", true).putBoolean("asleep", supported)
                    .putString("passive", caps.supportedDataTypesPassiveMonitoring.map { it.name }.sorted().joinToString())
                    .putString("states", caps.supportedUserActivityStates.map { it.name }.sorted().joinToString())
                    .apply()
            }
            render()
        }, mainExecutor)
    }

    override fun onResume() {
        super.onResume()
        render()
    }

    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, results: IntArray) {
        super.onRequestPermissionsResult(code, permissions, results)
        if (code == 1 && supported && results.firstOrNull() == PackageManager.PERMISSION_GRANTED) register(true)
    }

    private fun register(start: Boolean) {
        toggle.isEnabled = false
        val operation = if (start) {
            report.edit().putInt("callbacks", 0).putInt("asleepCallbacks", 0).putBoolean("counting", true).apply()
            val config = PassiveListenerConfig.builder().setShouldUserActivityInfoBeRequested(true).build()
            client.setPassiveListenerServiceAsync(CountService::class.java, config)
        } else client.clearPassiveListenerServiceAsync()
        operation.addListener({
            val success = runCatching { operation.get() }.isSuccess
            report.edit().putBoolean("counting", if (success) start else !start)
                .putBoolean("registrationError", !success).apply()
            render()
        }, mainExecutor)
    }

    private fun render() {
        val active = report.getBoolean("counting", false)
        toggle.isEnabled = active || supported
        toggle.text = if (active) "Stop" else "Start counts"
        result.text = buildString {
            appendLine("WearBridge Probe")
            appendLine(when {
                !report.getBoolean("checked", false) -> "Support unknown"
                supported -> "Sleep supported"
                else -> "Sleep unavailable"
            })
            if (report.getBoolean("registrationError", false)) appendLine("Registration failed")
            appendLine("Callbacks: ${report.getInt("callbacks", 0)}")
            appendLine("Asleep: ${report.getInt("asleepCallbacks", 0)}")
            appendLine("Counts only. Stop after one night.")
        }
    }
}
