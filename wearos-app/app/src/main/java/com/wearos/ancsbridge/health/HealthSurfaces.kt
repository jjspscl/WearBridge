package com.wearos.ancsbridge.health

import android.content.ComponentName
import android.content.Context
import androidx.wear.protolayout.ActionBuilders
import androidx.wear.protolayout.ColorBuilders
import androidx.wear.protolayout.DimensionBuilders
import androidx.wear.protolayout.LayoutElementBuilders
import androidx.wear.protolayout.ModifiersBuilders
import androidx.wear.protolayout.TimelineBuilders
import androidx.wear.protolayout.material3.MaterialScope
import androidx.wear.protolayout.material3.primaryLayout
import androidx.wear.protolayout.material3.text
import androidx.wear.protolayout.material3.textEdgeButton
import androidx.wear.protolayout.types.layoutString
import androidx.wear.tiles.Material3TileService
import androidx.wear.tiles.RequestBuilders
import androidx.wear.tiles.TileBuilders
import androidx.wear.tiles.TileService
import androidx.wear.watchface.complications.data.ComplicationData
import androidx.wear.watchface.complications.data.ComplicationType
import androidx.wear.watchface.complications.data.NoDataComplicationData
import androidx.wear.watchface.complications.datasource.ComplicationDataSourceService
import androidx.wear.watchface.complications.datasource.ComplicationDataSourceUpdateRequester
import androidx.wear.watchface.complications.datasource.ComplicationRequest
import com.wearos.ancsbridge.model.ConnectionState
import com.wearos.ancsbridge.tools.ShortSpec
import com.wearos.ancsbridge.tools.ToolsPages
import com.wearos.ancsbridge.tools.buildShortTextData
import com.wearos.ancsbridge.ui.MainActivity
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.text.SimpleDateFormat
import java.time.Instant
import java.time.ZoneId
import java.util.Date
import java.util.Locale
import java.util.concurrent.atomic.AtomicLong

/** Shortcut targets understood by MainActivity (see shortcutPage). */
object HealthPages {
    const val EXTRA_PAGE = ToolsPages.EXTRA_PAGE
    const val HUB = "health_hub"
    const val SLEEP = "sleep"
}

/**
 * Surface refresh after committed writes. Bounded to one request per [MIN_INTERVAL_MS] so a
 * busy collector cannot storm the tile or complication updaters. Failures are ignored because
 * the tile freshness interval still bounds staleness.
 */
object HealthSurfaces {
    private const val MIN_INTERVAL_MS = 60_000L
    private val lastRequest = AtomicLong(0L)

    fun notifyChanged(context: Context, force: Boolean = false) {
        val now = android.os.SystemClock.elapsedRealtime()
        val last = lastRequest.get()
        if (!force && last != 0L && now - last < MIN_INTERVAL_MS) return
        lastRequest.set(now)
        runCatching { TileService.getUpdater(context).requestUpdate(HealthTileService::class.java) }
        runCatching { TileService.getUpdater(context).requestUpdate(SleepTileService::class.java) }
        runCatching {
            ComplicationDataSourceUpdateRequester
                .create(context, ComponentName(context, HealthComplicationService::class.java))
                .requestUpdateAll()
        }
    }

    /** True when an iPhone link is active. Idle and unpaired states show neutral health text. */
    fun linked(): Boolean = ToolsPages.currentLink() is ConnectionState.Connected
}

private const val TILE_RESOURCES_VERSION = "1"
private const val TILE_FRESHNESS_MS = 5 * 60_000L

private fun hText(value: String, sp: Float, bold: Boolean = false, argb: Int = 0xFFFFFFFF.toInt()) =
    LayoutElementBuilders.Text.Builder()
        .setText(value)
        .setMaxLines(2)
        .setMultilineAlignment(LayoutElementBuilders.TEXT_ALIGN_CENTER)
        .setFontStyle(
            LayoutElementBuilders.FontStyle.Builder()
                .setSize(DimensionBuilders.sp(sp))
                .setWeight(if (bold) LayoutElementBuilders.FONT_WEIGHT_BOLD else LayoutElementBuilders.FONT_WEIGHT_NORMAL)
                .setColor(ColorBuilders.argb(argb))
                .build()
        )
        .build()

private fun hSpacer(dp: Float): LayoutElementBuilders.LayoutElement =
    LayoutElementBuilders.Spacer.Builder().setHeight(DimensionBuilders.dp(dp)).build()

private fun MaterialScope.healthRoot(
    context: Context,
    page: String,
    rows: List<LayoutElementBuilders.LayoutElement>,
): LayoutElementBuilders.LayoutElement {
    val activity = ActionBuilders.AndroidActivity.Builder()
        .setPackageName(context.packageName)
        .setClassName(MainActivity::class.java.name)
        .addKeyToExtraMapping(
            HealthPages.EXTRA_PAGE,
            ActionBuilders.AndroidStringExtra.Builder().setValue(page).build()
        )
        .build()
    val clickable = ModifiersBuilders.Clickable.Builder()
        .setId("health_$page")
        .setOnClick(ActionBuilders.LaunchAction.Builder().setAndroidActivity(activity).build())
        .build()
    val column = LayoutElementBuilders.Column.Builder()
        .setHorizontalAlignment(LayoutElementBuilders.HORIZONTAL_ALIGN_CENTER)
    rows.forEach { column.addContent(it) }
    return primaryLayout(
        mainSlot = { column.build() },
        bottomSlot = { textEdgeButton(onClick = clickable) { text("Open".layoutString) } },
        onClick = clickable
    )
}

/** A deferred refresh must not keep yesterday's totals or a stale heart value on screen. */
internal fun surfaceValidityMs(nowMs: Long, heartMs: Long?, zone: ZoneId = ZoneId.systemDefault()): Long {
    val midnight = Instant.ofEpochMilli(nowMs).atZone(zone).toLocalDate().plusDays(1)
        .atStartOfDay(zone).toInstant().toEpochMilli()
    val heartRemaining = heartMs?.let { HealthSnapshots.STALE_HR_MS - (nowMs - it) }
    return minOf(2 * TILE_FRESHNESS_MS, midnight - nowMs, heartRemaining ?: Long.MAX_VALUE).coerceAtLeast(1)
}

private fun MaterialScope.healthTile(
    context: Context, page: String, now: Long, snapshot: HealthSnapshot?
): TileBuilders.Tile {
    val title = if (page == HealthPages.HUB) "Health" else "Sleep"
    val timeline = TimelineBuilders.Timeline.Builder()
    val show = snapshot != null && visible(context)
    if (show) {
        val rows = buildList {
            add(hText(title, 18f, bold = true))
            add(hSpacer(4f))
            if (page == HealthPages.HUB) {
                add(hText(HealthSnapshots.heartRateText(snapshot, false, now), 14f))
                add(hText(HealthSnapshots.stepsText(snapshot, false), 14f))
            } else {
                add(hText(HealthSnapshots.sleepText(snapshot, false), 14f))
            }
            add(hSpacer(4f))
            add(hText("Checked ${checkedAt(now)}", 11f, argb = 0xCCFFFFFF.toInt()))
        }
        val heart = snapshot.latestHeartRateEndMs?.takeIf {
            page == HealthPages.HUB && !HealthSnapshots.isStale(snapshot, now)
        }
        timeline.addTimelineEntry(TimelineBuilders.TimelineEntry.Builder()
            .setValidity(TimelineBuilders.TimeInterval.Builder().setStartMillis(now)
                .setEndMillis(now + surfaceValidityMs(now, heart)).build())
            .setLayout(LayoutElementBuilders.Layout.Builder().setRoot(healthRoot(context, page, rows)).build())
            .build())
    }
    val fallback = healthRoot(context, page, listOf(
        hText(title, 18f, bold = true), hSpacer(4f), hText(if (show) "Open to check" else "Values hidden", 14f)
    ))
    timeline.addTimelineEntry(TimelineBuilders.TimelineEntry.Builder()
        .setLayout(LayoutElementBuilders.Layout.Builder().setRoot(fallback).build()).build())
    return TileBuilders.Tile.Builder()
        .setResourcesVersion(TILE_RESOURCES_VERSION)
        .setTileTimeline(timeline.build())
        .setFreshnessIntervalMillis(TILE_FRESHNESS_MS)
        .build()
}

private fun checkedAt(nowMs: Long): String =
    SimpleDateFormat("HH:mm", Locale.getDefault()).format(Date(nowMs))

private fun visible(context: Context): Boolean =
    HealthSnapshots.visible(HealthPrefs.hideValues(context), HealthSurfaces.linked())

private suspend fun loadForSurface(context: Context, nowMs: Long): HealthSnapshot? =
    withContext(Dispatchers.IO) {
        if (visible(context)) HealthSnapshots.load(HealthDatabase.get(context).healthDao(), nowMs) else null
    }

/** Health hub summary: latest heart rate and steps today. Opens the hub. */
class HealthTileService : Material3TileService() {
    override suspend fun MaterialScope.tileResponse(requestParams: RequestBuilders.TileRequest): TileBuilders.Tile {
        val now = System.currentTimeMillis()
        return healthTile(this@HealthTileService, HealthPages.HUB, now, loadForSurface(this@HealthTileService, now))
    }
}

/** Last night's sleep only. Opens the sleep detail page. Shows no stages. */
class SleepTileService : Material3TileService() {
    override suspend fun MaterialScope.tileResponse(requestParams: RequestBuilders.TileRequest): TileBuilders.Tile {
        val now = System.currentTimeMillis()
        return healthTile(this@SleepTileService, HealthPages.SLEEP, now, loadForSurface(this@SleepTileService, now))
    }
}

/** Short-text complication with latest heart rate. Tap opens the hub. */
class HealthComplicationService : ComplicationDataSourceService() {

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    override fun onComplicationRequest(
        request: ComplicationRequest,
        listener: ComplicationDataSourceService.ComplicationRequestListener
    ) {
        if (request.complicationType != ComplicationType.SHORT_TEXT) {
            listener.onComplicationData(NoDataComplicationData())
            return
        }
        scope.launch {
            val data = runCatching {
                val now = System.currentTimeMillis()
                val snap = loadForSurface(this@HealthComplicationService, now)
                if (snap?.latestHeartRateBpm != null && snap.latestHeartRateBpm in 1..999 &&
                    !HealthSnapshots.isStale(snap, now) && visible(this@HealthComplicationService)) {
                    val text = "${snap.latestHeartRateBpm} bpm"
                    buildShort(text, "Latest heart rate $text", surfaceValidityMs(now, snap.latestHeartRateEndMs))
                } else buildShort("--", "Health: no visible reading")
            }.getOrElse { buildShort("--", "Health unavailable") }
            listener.onComplicationData(data)
        }
    }

    override fun getPreviewData(type: ComplicationType): ComplicationData? =
        if (type == ComplicationType.SHORT_TEXT) buildShort("72 bpm", "Latest heart rate (preview)") else null

    private fun buildShort(text: String, description: String, validMs: Long? = null): ComplicationData =
        buildShortTextData(ShortSpec(text, description, HealthPages.HUB, REQUEST_HEALTH, validMs))

    override fun onDestroy() {
        scope.cancel()
        super.onDestroy()
    }

    companion object {
        private const val REQUEST_HEALTH = 0x7201
    }
}
