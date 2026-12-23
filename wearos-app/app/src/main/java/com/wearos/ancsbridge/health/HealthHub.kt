package com.wearos.ancsbridge.health

import android.content.Context
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.focusable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.rotary.onRotaryScrollEvent
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.LifecycleStartEffect
import androidx.wear.compose.foundation.lazy.ScalingLazyColumn
import androidx.wear.compose.foundation.lazy.rememberScalingLazyListState
import androidx.wear.compose.material3.Button
import androidx.wear.compose.material3.FilledTonalButton
import androidx.wear.compose.material3.ListHeader
import androidx.wear.compose.material3.ScreenScaffold
import androidx.wear.compose.material3.Text
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import kotlin.math.floor
import kotlin.math.roundToInt

private const val CLOCK_REFRESH_MS = 60_000L

/** Which chart the detail page shows. Each value maps to one local-summary source. */
enum class HealthChart(val title: String, val emptyText: String) {
    HEART_RATE("Heart rate", "No readings yet. Check background sensor access."),
    OVERNIGHT("Overnight heart rate", "Needs a detected night and heart readings during sleep."),
    STEPS("Steps today", "No steps yet today"),
    DISTANCE("Distance today", "No distance yet today"),
    FLOORS("Floors today", "No floors yet today"),
    SLEEP("Last night", "No completed night yet. Detection needs watch support and Physical activity access."),
}

/** One real row shown as a bar. Nothing here is interpolated or placeholder. */
data class ChartBar(
    val startMs: Long,
    val endMs: Long,
    /** Plot height value in the chart unit (bpm, steps, metres, floors or minutes). */
    val value: Float,
    /** Value with units, e.g. "62 bpm" or "120 m". */
    val valueText: String,
    /** Time or time range in the device zone, e.g. "08:15" or "23:10–23:40". */
    val timeLabel: String,
)

/** Summary of overnight heart-rate samples. Null when there are no samples. */
data class OvernightStats(val count: Int, val min: Int, val average: Int)

/** Snapshot plus the clock and link state it was read with. */
private data class Loaded(val snap: HealthSnapshot, val nowMs: Long, val linked: Boolean)

private suspend fun readLoaded(context: Context, nowMs: Long): Loaded = withContext(Dispatchers.IO) {
    Loaded(
        HealthSnapshots.load(HealthDatabase.get(context).healthDao(), nowMs),
        nowMs,
        HealthSurfaces.linked(),
    )
}

/**
 * Emits a read when local summaries change or the minute clock ticks, while the caller is started.
 * Conflate bursts of updates, and refresh even without writes at midnight or when HR ages out.
 */
private suspend fun collectLoaded(context: Context, onLoaded: (Loaded) -> Unit) {
    val dao = withContext(Dispatchers.IO) { HealthDatabase.get(context).healthDao() }
    coroutineScope {
        val dirty = Channel<Unit>(Channel.CONFLATED)
        launch { dao.observeSummaryChanges().collect { dirty.trySend(Unit) } }
        launch {
            while (true) {
                dirty.trySend(Unit)
                delay(CLOCK_REFRESH_MS)
            }
        }
        var lastAt: Long? = null
        for (signal in dirty) {
            val last = lastAt
            if (last != null) {
                val wait = last + 1_000L - android.os.SystemClock.elapsedRealtime()
                if (wait > 0) delay(wait)
            }
            val at = System.currentTimeMillis()
            onLoaded(readLoaded(context, at))
            lastAt = android.os.SystemClock.elapsedRealtime()
        }
    }
}

/** Ties [collectLoaded] to the started lifecycle state so nothing runs in the background. */
@Composable
private fun HealthDataEffect(target: MutableState<Loaded?>) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    LifecycleStartEffect(Unit) {
        val job = scope.launch { collectLoaded(context) { target.value = it } }
        onStopOrDispose { job.cancel() }
    }
}

/**
 * Health hub: cards for each local summary, plus the tile/complication visibility toggle.
 * Values come from data stored on this watch, so they stay visible when the iPhone is offline.
 */
@Composable
fun HealthHubScreen(
    syncReady: Boolean,
    onBack: () -> Unit,
    onOpen: (HealthChart) -> Unit,
    onAccess: () -> Unit,
    onSyncStatus: () -> Unit,
) {
    val context = LocalContext.current
    var hide by remember { mutableStateOf(false) }
    val loaded = remember { mutableStateOf<Loaded?>(null) }
    LaunchedEffect(Unit) {
        hide = withContext(Dispatchers.IO) { HealthPrefs.hideValues(context) }
    }
    HealthDataEffect(loaded)
    val current = loaded.value
    val state = rememberScalingLazyListState()
    ScreenScaffold(scrollState = state) {
        ScalingLazyColumn(state = state, modifier = Modifier.fillMaxSize()) {
            item { ListHeader { Text("Health") } }
            if (current == null) {
                item { Text("Loading…", textAlign = TextAlign.Center) }
            } else {
                val snap = current.snap
                val now = current.nowMs
                item {
                    Text(when {
                        syncReady -> "Health sync link ready"
                        current.linked -> "Waiting for health link"
                        else -> "iPhone offline. Showing data saved on this watch."
                    }, textAlign = TextAlign.Center)
                }
                item {
                    HealthCard(
                        title = "Heart rate",
                        value = HealthSnapshots.heartRateText(snap, hide = false, nowMs = now),
                        description = "Heart rate",
                        onClick = { onOpen(HealthChart.HEART_RATE) },
                    )
                }
                item {
                    val stats = overnightStats(HealthSnapshots.overnightHeartRate(snap).map { it.value })
                    HealthCard(
                        title = "Overnight heart rate",
                        value = stats?.let { "Low ${it.min} · Avg ${it.average} bpm" } ?: "No overnight readings",
                        description = "Overnight heart rate",
                        onClick = { onOpen(HealthChart.OVERNIGHT) },
                    )
                }
                item {
                    HealthCard(
                        title = "Steps",
                        value = HealthSnapshots.stepsText(snap, hide = false),
                        description = "Steps today",
                        onClick = { onOpen(HealthChart.STEPS) },
                    )
                }
                item {
                    HealthCard(
                        title = "Distance",
                        value = HealthSnapshots.distanceText(snap, hide = false),
                        description = "Distance today",
                        onClick = { onOpen(HealthChart.DISTANCE) },
                    )
                }
                item {
                    HealthCard(
                        title = "Floors",
                        value = HealthSnapshots.floorsText(snap, hide = false),
                        description = "Floors today",
                        onClick = { onOpen(HealthChart.FLOORS) },
                    )
                }
                item {
                    HealthCard(
                        title = "Last night",
                        value = HealthSnapshots.sleepText(snap, hide = false),
                        description = "Last night sleep",
                        onClick = { onOpen(HealthChart.SLEEP) },
                    )
                }
            }
            item {
                Text(
                    if (hide) "Watch tiles and complication: values hidden" else "Watch tiles and complication: values shown",
                    textAlign = TextAlign.Center,
                )
            }
            item {
                Text(
                    "Changes appear when Wear OS refreshes. The Health hub always shows local data.",
                    textAlign = TextAlign.Center,
                )
            }
            item {
                FilledTonalButton(
                    onClick = {
                        hide = !hide
                        HealthPrefs.setHideValues(context, hide)
                    },
                    modifier = Modifier.fillMaxWidth(),
                ) { Text(if (hide) "Show values on tiles" else "Hide values on tiles") }
            }
            item {
                FilledTonalButton(onClick = onAccess, modifier = Modifier.fillMaxWidth()) { Text("Access") }
            }
            item {
                FilledTonalButton(onClick = onSyncStatus, modifier = Modifier.fillMaxWidth()) { Text("Sync status") }
            }
            item { FilledTonalButton(onClick = onBack, modifier = Modifier.fillMaxWidth()) { Text("Back") } }
        }
    }
}

@Composable
private fun HealthCard(title: String, value: String, description: String, onClick: () -> Unit) {
    Button(
        onClick = onClick,
        modifier = Modifier
            .fillMaxWidth()
            .semantics { contentDescription = "$description. $value." },
    ) {
        Column(horizontalAlignment = Alignment.CenterHorizontally) {
            Text(title)
            Text(value, textAlign = TextAlign.Center)
        }
    }
}

/**
 * Detail page with an interactive bar chart. Tap a bar, turn the rotary, or use Prev/Next.
 * Each item is a separate scrolling row so round screens do not clip. Back returns to the hub.
 */
@Composable
fun HealthDetailScreen(chart: HealthChart, onBack: () -> Unit) {
    val loaded = remember(chart) { mutableStateOf<Loaded?>(null) }
    HealthDataEffect(loaded)
    val current = loaded.value
    val bars = remember(current, chart) { current?.let { chartBars(it.snap, chart) }.orEmpty() }
    var selected by remember(chart) { mutableIntStateOf(-1) }
    var widthPx by remember { mutableIntStateOf(0) }
    val index = selectedIndex(selected, bars.size)
    val focus = remember { FocusRequester() }
    val state = rememberScalingLazyListState()
    ScreenScaffold(scrollState = state) {
        ScalingLazyColumn(state = state, modifier = Modifier.fillMaxSize()) {
            item { ListHeader { Text(chart.title) } }
            if (current == null) {
                item { Text("Loading…", textAlign = TextAlign.Center) }
            } else if (bars.isEmpty()) {
                item { Text(chart.emptyText, textAlign = TextAlign.Center) }
            } else {
                val bar = bars[index]
                item { Text(bar.timeLabel, textAlign = TextAlign.Center) }
                item { Text(bar.valueText, textAlign = TextAlign.Center) }
                item {
                    LaunchedEffect(focus) { focus.requestFocus() }
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(120.dp)
                            .onSizeChanged { widthPx = it.width }
                            .semantics {
                                contentDescription =
                                    "${chart.title} chart, ${bars.size} bars. Selected ${bar.timeLabel}, ${bar.valueText}."
                            }
                            .focusRequester(focus)
                            .pointerInput(bars.size) {
                                detectTapGestures(onTap = { offset ->
                                    selected = chartIndexAt(offset.x, widthPx.toFloat(), bars.size)
                                })
                            }
                            .onRotaryScrollEvent { event ->
                                val next = stepIndex(index, bars.size, rotaryDelta(event.verticalScrollPixels))
                                if (next != index) selected = next
                                next != index
                            }
                            .focusable(),
                    ) {
                        Canvas(modifier = Modifier.fillMaxSize()) {
                            val max = bars.maxOf { it.value }.coerceAtLeast(1f)
                            val barW = size.width / bars.size
                            bars.forEachIndexed { i, b ->
                                drawBar(i, barW, size.height * (b.value / max), size.height, i == index)
                            }
                        }
                    }
                }
                item {
                    Row(modifier = Modifier.fillMaxWidth()) {
                        FilledTonalButton(
                            onClick = { selected = stepIndex(index, bars.size, -1) },
                            modifier = Modifier
                                .weight(1f)
                                .semantics { contentDescription = "Previous bar" },
                        ) { Text("Prev") }
                        FilledTonalButton(
                            onClick = { selected = stepIndex(index, bars.size, 1) },
                            modifier = Modifier
                                .weight(1f)
                                .semantics { contentDescription = "Next bar" },
                        ) { Text("Next") }
                    }
                }
                item { Text("Bar ${index + 1} of ${bars.size}", textAlign = TextAlign.Center) }
                if (chart == HealthChart.OVERNIGHT) {
                    item {
                        Text(
                            overnightStatsText(
                                overnightStats(HealthSnapshots.overnightHeartRate(current.snap).map { it.value }),
                            ),
                            textAlign = TextAlign.Center,
                        )
                    }
                }
                if (chart == HealthChart.SLEEP) {
                    item { Text(HealthSnapshots.sleepText(current.snap, hide = false), textAlign = TextAlign.Center) }
                }
            }
            item { FilledTonalButton(onClick = onBack, modifier = Modifier.fillMaxWidth()) { Text("Back") } }
        }
    }
}

private fun DrawScope.drawBar(index: Int, barWidth: Float, barHeight: Float, fullHeight: Float, selected: Boolean) {
    drawRect(
        color = if (selected) Color.White else Color(0x99FFFFFF),
        topLeft = Offset(index * barWidth + minOf(2f, barWidth / 8), fullHeight - barHeight),
        size = Size(barWidth - minOf(4f, barWidth / 4), barHeight.coerceAtLeast(1f)),
    )
}

// ---- Pure chart representation (JVM-tested) ----

private val timeFormat = DateTimeFormatter.ofPattern("HH:mm")

/** Single time for instants (under a minute), otherwise a start–end range in [zone]. */
internal fun timeRangeLabel(startMs: Long, endMs: Long, zone: ZoneId): String {
    val fmt = timeFormat.withZone(zone)
    return if (endMs - startMs < 60_000L) {
        fmt.format(Instant.ofEpochMilli(endMs))
    } else {
        "${fmt.format(Instant.ofEpochMilli(startMs))}–${fmt.format(Instant.ofEpochMilli(endMs))}"
    }
}

private fun countLabel(n: Long, singular: String, plural: String): String =
    "$n ${if (n == 1L) singular else plural}"

/**
 * Bars for [chart] from real rows only. Empty when there is no data. Gaps are never filled,
 * and sleep draws one bar per stored interval inside last night's session span.
 */
internal fun chartBars(
    snap: HealthSnapshot,
    chart: HealthChart,
    zone: ZoneId = ZoneId.systemDefault(),
): List<ChartBar> = when (chart) {
    HealthChart.HEART_RATE -> snap.heartRateSeries.takeLast(48).map { row ->
        ChartBar(row.startMs, row.endMs, row.value.toFloat(), "${row.value} bpm", timeRangeLabel(row.startMs, row.endMs, zone))
    }
    HealthChart.OVERNIGHT -> HealthSnapshots.overnightHeartRate(snap).map { row ->
        ChartBar(row.startMs, row.endMs, row.value.toFloat(), "${row.value} bpm", timeRangeLabel(row.startMs, row.endMs, zone))
    }
    HealthChart.STEPS -> snap.activitySeriesToday.map { row ->
        ChartBar(row.startMs, row.endMs, row.value.toFloat(), countLabel(row.value, "step", "steps"), timeRangeLabel(row.startMs, row.endMs, zone))
    }
    HealthChart.DISTANCE -> snap.distanceSeries.map { row ->
        val meters = java.math.BigDecimal.valueOf(row.value, 2).stripTrailingZeros().toPlainString()
        ChartBar(row.startMs, row.endMs, row.value / 100f, "$meters m", timeRangeLabel(row.startMs, row.endMs, zone))
    }
    HealthChart.FLOORS -> snap.floorsSeries.map { row ->
        ChartBar(row.startMs, row.endMs, row.value.toFloat(), countLabel(row.value, "floor", "floors"), timeRangeLabel(row.startMs, row.endMs, zone))
    }
    HealthChart.SLEEP -> {
        val night = snap.lastNight
        if (night == null) emptyList() else snap.sleepSeries
            .filter { it.endMs > night.startMs && it.startMs < night.endMs }
            .sortedBy { it.startMs }
            .map { row ->
                val minutes = (row.endMs - row.startMs) / 60_000L
                ChartBar(row.startMs, row.endMs, minutes.toFloat(), "$minutes min asleep", timeRangeLabel(row.startMs, row.endMs, zone))
            }
    }
}

/** Min, rounded average and count of overnight bpm values. Null when empty. */
internal fun overnightStats(bpms: List<Long>): OvernightStats? {
    if (bpms.isEmpty()) return null
    val sum = bpms.sum().toDouble()
    return OvernightStats(
        count = bpms.size,
        min = bpms.min().toInt(),
        average = (sum / bpms.size).roundToInt(),
    )
}

internal fun overnightStatsText(stats: OvernightStats?): String =
    if (stats == null) "No overnight readings" else "Min ${stats.min} · Avg ${stats.average} · ${stats.count} samples"

/** Selected index for [count] bars. -1 selects the last bar by default; -1 when there are none. */
internal fun selectedIndex(selected: Int, count: Int): Int = when {
    count <= 0 -> -1
    selected < 0 -> count - 1
    else -> selected.coerceIn(0, count - 1)
}

/** Moves the selection by [delta] and clamps to the bar range. */
internal fun stepIndex(current: Int, count: Int, delta: Int): Int {
    if (count <= 0) return -1
    val base = selectedIndex(current, count)
    return (base + delta).coerceIn(0, count - 1)
}

/** Rotary scroll direction: positive is forward (+1), negative is back (-1), otherwise 0. */
internal fun rotaryDelta(verticalScrollPixels: Float): Int = when {
    verticalScrollPixels > 0f -> 1
    verticalScrollPixels < 0f -> -1
    else -> 0
}

/** Maps a tap x position to a bar index. Clamped to the first and last bar; -1 when empty. */
internal fun chartIndexAt(x: Float, widthPx: Float, count: Int): Int {
    if (count <= 0) return -1
    if (widthPx <= 0f) return 0
    return floor(x / widthPx * count).toInt().coerceIn(0, count - 1)
}
