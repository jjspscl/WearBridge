package com.wearos.ancsbridge.tools

import android.content.Context
import android.content.ComponentName
import android.content.Intent
import android.content.IntentFilter
import android.os.BatteryManager
import androidx.wear.protolayout.ActionBuilders
import androidx.wear.protolayout.ColorBuilders
import androidx.wear.protolayout.DimensionBuilders
import androidx.wear.protolayout.LayoutElementBuilders
import androidx.wear.protolayout.ModifiersBuilders
import androidx.wear.protolayout.ResourceBuilders
import androidx.wear.protolayout.TimelineBuilders
import androidx.wear.tiles.RequestBuilders
import androidx.wear.tiles.TileBuilders
import androidx.wear.tiles.TileService
import androidx.wear.watchface.complications.datasource.ComplicationDataSourceUpdateRequester
import com.google.common.util.concurrent.Futures
import com.google.common.util.concurrent.ListenableFuture
import com.wearos.ancsbridge.ancs.AncsService
import com.wearos.ancsbridge.model.ConnectionState
import com.wearos.ancsbridge.ui.MainActivity
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * Shared helpers for the tools tiles and complications.
 * Taps only launch MainActivity with the EXTRA_PAGE value; no services are started here.
 */
object ToolsPages {
    const val EXTRA_PAGE = "wearbridge_page"
    const val PAGE_CAMERA = "camera"
    const val PAGE_FIND = "find"
    const val PAGE_STATUS = "status"

    /** Local watch battery from the sticky ACTION_BATTERY_CHANGED broadcast; null when unknown. */
    fun batteryPercent(context: Context): Int? {
        val intent = context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
            ?: return null
        val level = intent.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
        val scale = intent.getIntExtra(BatteryManager.EXTRA_SCALE, -1)
        if (scale <= 0 || level !in 0..scale) return null
        return (level.toLong() * 100 / scale).toInt()
    }

    /** Full link label for the status tile. */
    fun linkLabel(state: ConnectionState): String = when (state) {
        is ConnectionState.Connected -> "Linked"
        is ConnectionState.Connecting, is ConnectionState.Bonding, is ConnectionState.Scanning -> "Linking"
        is ConnectionState.Disconnected, is ConnectionState.Error -> "Off"
        is ConnectionState.Idle -> "Idle"
    }

    /** Current shared link state, read without starting AncsService. */
    fun currentLink(): ConnectionState = AncsService.sharedConnectionState.value

    /** Event-driven refresh only. A launcher without Tile or complication
     * support must not interrupt ANCS or the health collector. */
    fun refreshStatus(context: Context, battery: Boolean) {
        runCatching { TileService.getUpdater(context).requestUpdate(DeviceStatusTileService::class.java) }
        val source = if (battery) BatteryComplicationService::class.java else ConnectionComplicationService::class.java
        runCatching {
            ComplicationDataSourceUpdateRequester.create(context, ComponentName(context, source)).requestUpdateAll()
        }
    }

    fun timestamp(nowMillis: Long): String =
        SimpleDateFormat("HH:mm", Locale.getDefault()).format(Date(nowMillis))
}

/** Base for single-action tiles that launch MainActivity on one page. */
abstract class ToolsPageTileService(
    private val page: String,
    private val title: String,
    private val subtitle: String,
) : TileService() {

    override fun onTileRequest(
        requestParams: RequestBuilders.TileRequest
    ): ListenableFuture<TileBuilders.Tile> = Futures.immediateFuture(buildTile())

    override fun onTileResourcesRequest(
        requestParams: RequestBuilders.ResourcesRequest
    ): ListenableFuture<ResourceBuilders.Resources> = Futures.immediateFuture(
        ResourceBuilders.Resources.Builder().setVersion(RESOURCES_VERSION).build()
    )

    /** Content rows shown inside the tappable tile. */
    protected open fun rows(): List<LayoutElementBuilders.LayoutElement> = listOf(
        tileText(title, 20f, bold = true),
        tileSpacer(4f),
        tileText(subtitle, 12f, argb = SUBTEXT_ARGB),
    )

    /** Freshness in milliseconds; null keeps the tile static. */
    protected open fun freshnessMillis(): Long? = null

    private fun buildTile(): TileBuilders.Tile {
        val root = tileRoot(this, page, rows())
        val freshness = freshnessMillis()
        val timeline = if (freshness == null) singleEntry(root) else {
            // Wear OS can defer a refresh. Expire the numbers independently of
            // the refresh request and retain a working status shortcut.
            val now = System.currentTimeMillis()
            val fallback = tileRoot(this, page, listOf(
                tileText("Status out of date", 16f, bold = true), tileSpacer(6f), tileText("Tap to check", 13f)
            ))
            TimelineBuilders.Timeline.Builder()
                .addTimelineEntry(TimelineBuilders.TimelineEntry.Builder()
                    .setValidity(TimelineBuilders.TimeInterval.Builder()
                        .setStartMillis(now).setEndMillis(now + 2 * freshness).build())
                    .setLayout(LayoutElementBuilders.Layout.Builder().setRoot(root).build()).build())
                .addTimelineEntry(TimelineBuilders.TimelineEntry.Builder()
                    .setLayout(LayoutElementBuilders.Layout.Builder().setRoot(fallback).build()).build())
                .build()
        }
        val builder = TileBuilders.Tile.Builder()
            .setResourcesVersion(RESOURCES_VERSION)
            .setTileTimeline(timeline)
        freshness?.let { builder.setFreshnessIntervalMillis(it) }
        return builder.build()
    }

    companion object {
        internal const val RESOURCES_VERSION = "3"
        internal const val BACKGROUND_ARGB = 0xFF1E6E5C.toInt()
        internal const val TEXT_ARGB = 0xFFFFFFFF.toInt()
        internal const val SUBTEXT_ARGB = 0xCCFFFFFF.toInt()
    }
}

/** Opens the camera capture page in MainActivity. */
class CameraTileService : ToolsPageTileService(
    page = ToolsPages.PAGE_CAMERA,
    title = "Camera",
    subtitle = "Tap to open",
)

/** Opens the find-phone page in MainActivity. */
class FindPhoneTileService : ToolsPageTileService(
    page = ToolsPages.PAGE_FIND,
    title = "Find phone",
    subtitle = "Tap to open",
)

/** Shows local watch battery and bridge link with the time it was checked. */
class DeviceStatusTileService : ToolsPageTileService(
    page = ToolsPages.PAGE_STATUS,
    title = "Device status",
    subtitle = "Tap to open",
) {
    override fun rows(): List<LayoutElementBuilders.LayoutElement> {
        val now = System.currentTimeMillis()
        val battery = ToolsPages.batteryPercent(this)
        val batteryText = battery?.let { "Watch $it%" } ?: "Watch battery unknown"
        val linkText = "iPhone link: ${ToolsPages.linkLabel(ToolsPages.currentLink())}"
        return listOf(
            tileText("Device status", 18f, bold = true),
            tileSpacer(4f),
            tileText(batteryText, 14f),
            tileText(linkText, 14f),
            tileSpacer(4f),
            tileText("Checked ${ToolsPages.timestamp(now)}", 11f, argb = SUBTEXT_ARGB),
        )
    }

    override fun freshnessMillis(): Long? = STATUS_FRESHNESS_MS

    companion object {
        /** Matches the 5 minute refresh interval for status values. */
        private const val STATUS_FRESHNESS_MS = 5 * 60_000L
    }
}

/** Legacy tile kept for users who already added it. Opens the Tools screen. */
class ToolsTileService : TileService() {

    override fun onTileRequest(
        requestParams: RequestBuilders.TileRequest
    ): ListenableFuture<TileBuilders.Tile> = Futures.immediateFuture(buildTile())

    override fun onTileResourcesRequest(
        requestParams: RequestBuilders.ResourcesRequest
    ): ListenableFuture<ResourceBuilders.Resources> = Futures.immediateFuture(
        ResourceBuilders.Resources.Builder().setVersion(LEGACY_RESOURCES_VERSION).build()
    )

    private fun buildTile(): TileBuilders.Tile {
        val activity = ActionBuilders.AndroidActivity.Builder()
            .setPackageName(packageName)
            .setClassName(MainActivity::class.java.name)
            .addKeyToExtraMapping(
                EXTRA_OPEN_TOOLS,
                ActionBuilders.AndroidBooleanExtra.Builder().setValue(true).build()
            )
            .build()
        val clickable = ModifiersBuilders.Clickable.Builder()
            .setId("camera_find_phone")
            .setOnClick(ActionBuilders.LaunchAction.Builder().setAndroidActivity(activity).build())
            .build()
        val modifiers = ModifiersBuilders.Modifiers.Builder()
            .setClickable(clickable)
            .setBackground(
                ModifiersBuilders.Background.Builder()
                    .setColor(ColorBuilders.argb(ToolsPageTileService.BACKGROUND_ARGB))
                    .setCorner(
                        ModifiersBuilders.Corner.Builder()
                            .setRadius(DimensionBuilders.dp(28f))
                            .build()
                    )
                    .build()
            )
            .setPadding(
                ModifiersBuilders.Padding.Builder().setAll(DimensionBuilders.dp(12f)).build()
            )
            .build()
        val column = LayoutElementBuilders.Column.Builder()
            .setHorizontalAlignment(LayoutElementBuilders.HORIZONTAL_ALIGN_CENTER)
            .addContent(tileText(LEGACY_TILE_LABEL, 20f, bold = true))
            .addContent(tileSpacer(4f))
            .addContent(tileText("Tap to open", 12f, argb = ToolsPageTileService.SUBTEXT_ARGB))
            .build()
        val root = LayoutElementBuilders.Box.Builder()
            .setWidth(DimensionBuilders.expand())
            .setHeight(DimensionBuilders.expand())
            .setHorizontalAlignment(LayoutElementBuilders.HORIZONTAL_ALIGN_CENTER)
            .setVerticalAlignment(LayoutElementBuilders.VERTICAL_ALIGN_CENTER)
            .setModifiers(modifiers)
            .addContent(column)
            .build()
        return TileBuilders.Tile.Builder()
            .setResourcesVersion(LEGACY_RESOURCES_VERSION)
            .setTileTimeline(singleEntry(root))
            .build()
    }

    companion object {
        const val EXTRA_OPEN_TOOLS = "open_tools"
        private const val LEGACY_RESOURCES_VERSION = "2"
        private const val LEGACY_TILE_LABEL = "Camera & Find Phone"
    }
}

private fun tileText(
    value: String,
    sp: Float,
    bold: Boolean = false,
    argb: Int = ToolsPageTileService.TEXT_ARGB,
): LayoutElementBuilders.LayoutElement = LayoutElementBuilders.Text.Builder()
    .setText(value)
    .setMaxLines(2)
    .setMultilineAlignment(LayoutElementBuilders.TEXT_ALIGN_CENTER)
    .setFontStyle(
        LayoutElementBuilders.FontStyle.Builder()
            .setSize(DimensionBuilders.sp(sp))
            .setWeight(
                if (bold) LayoutElementBuilders.FONT_WEIGHT_BOLD
                else LayoutElementBuilders.FONT_WEIGHT_NORMAL
            )
            .setColor(ColorBuilders.argb(argb))
            .build()
    )
    .build()

private fun tileSpacer(dp: Float): LayoutElementBuilders.LayoutElement =
    LayoutElementBuilders.Spacer.Builder().setHeight(DimensionBuilders.dp(dp)).build()

private fun tileRoot(
    context: Context,
    page: String,
    rows: List<LayoutElementBuilders.LayoutElement>,
): LayoutElementBuilders.LayoutElement {
    val activity = ActionBuilders.AndroidActivity.Builder()
        .setPackageName(context.packageName)
        .setClassName(MainActivity::class.java.name)
        .addKeyToExtraMapping(
            ToolsPages.EXTRA_PAGE,
            ActionBuilders.AndroidStringExtra.Builder().setValue(page).build()
        )
        .build()
    val clickable = ModifiersBuilders.Clickable.Builder()
        .setId("tools_$page")
        .setOnClick(ActionBuilders.LaunchAction.Builder().setAndroidActivity(activity).build())
        .build()
    val modifiers = ModifiersBuilders.Modifiers.Builder()
        .setClickable(clickable)
        .setBackground(
            ModifiersBuilders.Background.Builder()
                .setColor(ColorBuilders.argb(ToolsPageTileService.BACKGROUND_ARGB))
                .setCorner(
                    ModifiersBuilders.Corner.Builder().setRadius(DimensionBuilders.dp(28f)).build()
                )
                .build()
        )
        .setPadding(ModifiersBuilders.Padding.Builder().setAll(DimensionBuilders.dp(12f)).build())
        .build()
    val column = LayoutElementBuilders.Column.Builder()
        .setHorizontalAlignment(LayoutElementBuilders.HORIZONTAL_ALIGN_CENTER)
    rows.forEach { column.addContent(it) }
    return LayoutElementBuilders.Box.Builder()
        .setWidth(DimensionBuilders.expand())
        .setHeight(DimensionBuilders.expand())
        .setHorizontalAlignment(LayoutElementBuilders.HORIZONTAL_ALIGN_CENTER)
        .setVerticalAlignment(LayoutElementBuilders.VERTICAL_ALIGN_CENTER)
        .setModifiers(modifiers)
        .addContent(column.build())
        .build()
}

private fun singleEntry(root: LayoutElementBuilders.LayoutElement): TimelineBuilders.Timeline =
    TimelineBuilders.Timeline.Builder()
        .addTimelineEntry(
            TimelineBuilders.TimelineEntry.Builder()
                .setLayout(LayoutElementBuilders.Layout.Builder().setRoot(root).build())
                .build()
        )
        .build()
