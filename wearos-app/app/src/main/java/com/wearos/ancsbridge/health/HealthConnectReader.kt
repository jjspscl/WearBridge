package com.wearos.ancsbridge.health

import android.content.Context
import android.util.Log
import androidx.health.connect.client.HealthConnectClient
import androidx.health.connect.client.permission.HealthPermission
import androidx.health.connect.client.records.ActiveCaloriesBurnedRecord
import androidx.health.connect.client.records.DistanceRecord
import androidx.health.connect.client.records.ExerciseRouteResult
import androidx.health.connect.client.records.ExerciseSessionRecord
import androidx.health.connect.client.records.HeartRateRecord
import androidx.health.connect.client.records.Record
import androidx.health.connect.client.records.SleepSessionRecord
import androidx.health.connect.client.records.metadata.DataOrigin
import androidx.health.connect.client.request.AggregateRequest
import androidx.health.connect.client.request.ReadRecordsRequest
import androidx.health.connect.client.time.TimeRangeFilter
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.time.Instant

/**
 * Maps an AndroidX Health Connect sleep stage (SleepSessionRecord.STAGE_TYPE_*)
 * to a HealthTlv.SLEEP_* value. null = skip the stage.
 *
 * Generic SLEEPING and UNKNOWN carry no stage detail, so they are skipped
 * rather than coerced to LIGHT (that would invent light-sleep minutes).
 */
internal fun mapSleepStage(hcStage: Int): Int? = when (hcStage) {
    SleepSessionRecord.STAGE_TYPE_AWAKE,
    SleepSessionRecord.STAGE_TYPE_AWAKE_IN_BED,
    SleepSessionRecord.STAGE_TYPE_OUT_OF_BED -> HealthTlv.SLEEP_AWAKE
    SleepSessionRecord.STAGE_TYPE_LIGHT -> HealthTlv.SLEEP_LIGHT
    SleepSessionRecord.STAGE_TYPE_DEEP -> HealthTlv.SLEEP_DEEP
    SleepSessionRecord.STAGE_TYPE_REM -> HealthTlv.SLEEP_REM
    else -> null
}

/**
 * Shared per-session import loop for sleep and workouts.
 *
 * For each session not already in [seen]:
 *  - [build] failure: skipped, ID not marked seen (retried next poll).
 *  - empty build result: skipped, ID not marked seen.
 *  - [commit] failure: skipped, ID not marked seen. Earlier successes stay committed.
 *  - success: ID added to [seen], [signal] called once for this commit.
 *
 * CancellationException is always rethrown. Returns the number of records committed.
 */
internal suspend fun <T> importSessions(
    sessions: List<T>,
    idOf: (T) -> String,
    seen: MutableSet<String>,
    build: suspend (T) -> List<HealthRecordEntity>,
    commit: suspend (List<HealthRecordEntity>, String) -> Unit,
    signal: () -> Unit
): Int {
    var imported = 0
    for (session in sessions) {
        currentCoroutineContext().ensureActive()
        val id = idOf(session)
        if (id in seen) continue
        val entities = try {
            build(session)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Log.w("HealthConnectReader", "Session build failed, retrying next poll: ${e.javaClass.simpleName}")
            continue
        }
        if (entities.isEmpty()) continue
        try {
            commit(entities, id)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Log.w("HealthConnectReader", "Session commit failed, retrying next poll: ${e.javaClass.simpleName}")
            continue
        }
        seen += id
        imported += entities.size
        signal()
    }
    return imported
}

/** Query the indexed IDs in the current import window only. Keep each query
 * below SQLite's bind limit. The durable seen ledger is never pruned here. */
internal suspend fun seenSessionIds(
    ids: List<String>, lookup: suspend (List<String>) -> List<String>
): MutableSet<String> {
    val seen = mutableSetOf<String>()
    for (batch in ids.distinct().chunked(500)) {
        currentCoroutineContext().ensureActive()
        seen.addAll(lookup(batch))
    }
    return seen
}

/**
 * Reads sleep sessions and workouts if a Health Connect provider is available
 * and turns them into health_records for the BLE bridge.
 *
 * Failure model:
 *  - Each metric (sleep, exercise) is isolated. A failed read skips only that metric.
 *  - Each session is isolated via [importSessions]. A failed build or commit
 *    skips that session only and is retried next poll.
 *  - Optional inputs are omitted only when their grant was absent at poll start.
 *    That omission is intentional, so the session is marked seen.
 *  - Each session commits its records and seen id in one transaction via
 *    HealthDao.importAtomic.
 *  - CancellationException is always rethrown.
 *
 * Pagination follows pageToken for sleep and exercise sessions and for each
 * workout's heart-rate input. HR reads are scoped to the session's data origin.
 */
class HealthConnectReader(
    private val context: Context,
    private val dao: HealthDao,
    private val seenDao: SeenHcDao,
    private val scope: CoroutineScope,
    private val onRecordsAvailable: () -> Unit
) {

    companion object {
        private const val TAG = "HealthConnectReader"
        private const val POLL_INTERVAL_MS = 30 * 60 * 1000L
        private const val WINDOW_DAYS = 7L

        /** Upper bound on pages per read, so a misbehaving provider cannot loop forever. */
        private const val MAX_PAGES = 500

        // Include the batch count, TLV framing, record ID and sample count.
        private const val RECORD_BUDGET_BYTES = 182
        private const val CHUNK_OVERHEAD_BYTES = 1 + 3 + 9
        private const val HR_SAMPLE_BYTES = 10
        private const val GPS_POINT_BYTES = 20
        private const val HR_SAMPLES_PER_CHUNK = (RECORD_BUDGET_BYTES - CHUNK_OVERHEAD_BYTES) / HR_SAMPLE_BYTES
        private const val GPS_POINTS_PER_CHUNK = (RECORD_BUDGET_BYTES - CHUNK_OVERHEAD_BYTES) / GPS_POINT_BYTES
    }

    /** Per-poll snapshot of which optional workout inputs were granted at poll start. */
    private data class WorkoutGrants(
        val heartRate: Boolean,
        val distance: Boolean,
        val activeCalories: Boolean
    )

    private var pollJob: Job? = null
    private var client: HealthConnectClient? = null

    private val sleepPermission = HealthPermission.getReadPermission(SleepSessionRecord::class)
    private val exercisePermission = HealthPermission.getReadPermission(ExerciseSessionRecord::class)
    private val heartRatePermission = HealthPermission.getReadPermission(HeartRateRecord::class)
    private val distancePermission = HealthPermission.getReadPermission(DistanceRecord::class)
    private val activeCaloriesPermission = HealthPermission.getReadPermission(ActiveCaloriesBurnedRecord::class)

    fun start() {
        // Session mapping, GPS chunking and duplicate checks must not occupy
        // the main dispatcher used by BLE and watch controls.
        pollJob = scope.launch(Dispatchers.Default) {
            while (isActive) {
                try {
                    // Re-evaluate on bridge startup. Watches without a provider need no polling timer.
                    if (HealthConnectClient.getSdkStatus(context) != HealthConnectClient.SDK_AVAILABLE) return@launch
                    pollOnce()
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    Log.w(TAG, "Health Connect poll failed: ${e.javaClass.simpleName}")
                }
                delay(POLL_INTERVAL_MS)
            }
        }
    }

    fun stop() {
        pollJob?.cancel()
        pollJob = null
    }

    private suspend fun pollOnce() {
        // getOrCreate throws when the provider is unavailable; runCatching turns
        // that into a null client (supported API surface only).
        val hc = client ?: runCatching { HealthConnectClient.getOrCreate(context) }.getOrNull()?.also { client = it }
        if (hc == null) {
            Log.i(TAG, "Health Connect unavailable — skipping staged sleep and workouts")
            return
        }

        val granted = hc.permissionController.getGrantedPermissions()
        val readSleep = sleepPermission in granted
        val readWorkouts = exercisePermission in granted
        if (!readSleep && !readWorkouts) {
            Log.i(TAG, "Health Connect sleep/exercise permissions not granted — nothing to collect")
            return
        }

        val now = Instant.now()
        val filter = TimeRangeFilter.between(now.minusSeconds(WINDOW_DAYS * 24 * 3600), now)
        val grants = WorkoutGrants(
            heartRate = heartRatePermission in granted,
            distance = distancePermission in granted,
            activeCalories = activeCaloriesPermission in granted
        )

        // Isolated: a revoked or failing sleep read does not stop exercise import.
        if (readSleep) runIsolated("sleep") { importSleep(hc, filter) }
        if (readWorkouts) runIsolated("exercise") { importWorkouts(hc, filter, grants) }
    }

    /** Runs one metric's import and returns the number of records committed. */
    private suspend fun runIsolated(label: String, block: suspend () -> Int): Int {
        return try {
            block()
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Log.w(TAG, "$label read incomplete, retrying next poll: ${e.javaClass.simpleName}")
            0
        }
    }

    private suspend fun importSleep(hc: HealthConnectClient, filter: TimeRangeFilter): Int {
        val sessions = readAll<SleepSessionRecord>(hc, filter, emptySet())
        return importSessions(
            sessions = sessions,
            idOf = { it.metadata.id },
            seen = seenSessionIds(sessions.map { it.metadata.id }, seenDao::existingIds),
            build = { sleepEntities(it) },
            commit = { entities, id -> dao.importAtomic(entities, SeenHcRecord(id)) },
            signal = onRecordsAvailable
        )
    }

    private suspend fun importWorkouts(
        hc: HealthConnectClient,
        filter: TimeRangeFilter,
        grants: WorkoutGrants
    ): Int {
        val sessions = readAll<ExerciseSessionRecord>(hc, filter, emptySet())
        return importSessions(
            sessions = sessions,
            idOf = { it.metadata.id },
            seen = seenSessionIds(sessions.map { it.metadata.id }, seenDao::existingIds),
            build = { buildWorkoutRecords(hc, it, grants) },
            commit = { entities, id -> dao.importAtomic(entities, SeenHcRecord(id)) },
            signal = onRecordsAvailable
        )
    }

    /**
     * Reads every page of a record type. Throws on a repeated token or a page
     * overflow, so a partial result is never returned as complete.
     */
    private suspend inline fun <reified T : Record> readAll(
        hc: HealthConnectClient,
        filter: TimeRangeFilter,
        origins: Set<DataOrigin>
    ): List<T> {
        val out = mutableListOf<T>()
        var token: String? = null
        var pages = 0
        do {
            currentCoroutineContext().ensureActive()
            val page = hc.readRecords(
                ReadRecordsRequest<T>(filter, dataOriginFilter = origins, pageToken = token)
            )
            out += page.records
            val next = page.pageToken
            check(next == null || next != token) { "repeated page token" }
            token = next
            check(++pages <= MAX_PAGES) { "page limit exceeded" }
        } while (token != null)
        return out
    }

    /** A second, aggregate timeline would overlap the actual stage intervals. */
    private fun sleepEntities(session: SleepSessionRecord): List<HealthRecordEntity> {
        return session.stages.mapNotNull { stage ->
            val mapped = mapSleepStage(stage.stage) ?: return@mapNotNull null
            val startMs = stage.startTime.toEpochMilli()
            val endMs = stage.endTime.toEpochMilli()
            if (endMs <= startMs) null else HealthRecordMapper.sleepStage(mapped, startMs, endMs)
        }
    }

    private suspend fun buildWorkoutRecords(
        hc: HealthConnectClient,
        session: ExerciseSessionRecord,
        grants: WorkoutGrants
    ): List<HealthRecordEntity> {
        val startMs = session.startTime.toEpochMilli()
        val endMs = session.endTime.toEpochMilli()
        val window = TimeRangeFilter.between(session.startTime, session.endTime)
        val origin = setOf(session.metadata.dataOrigin)
        val activity = mapExerciseType(session.exerciseType)

        // HR is scoped to this session's origin and paginated.
        val hrSamples = if (grants.heartRate) {
            readAll<HeartRateRecord>(hc, window, origin)
                .flatMap { it.samples }
                .filter { it.time >= session.startTime && it.time <= session.endTime }
                .sortedBy { it.time.toEpochMilli() }
                .map { HealthTlv.HrSample(it.time.toEpochMilli(), it.beatsPerMinute.toInt()) }
        } else {
            emptyList()
        }

        // Only import routes Health Connect already made available. Never launch a
        // per-session consent UI from a background service.
        val gpsPoints = (session.exerciseRouteResult as? ExerciseRouteResult.Data)
                ?.exerciseRoute?.route
                ?.map {
                    HealthTlv.GpsPoint(
                        (it.latitude * 1e7).toInt(),
                        (it.longitude * 1e7).toInt(),
                        it.altitude?.inMeters?.toFloat() ?: 0f,
                        it.time.toEpochMilli()
                    )
                }
                ?: emptyList()

        val hrChunks = hrSamples.chunked(HR_SAMPLES_PER_CHUNK)
        val gpsChunks = gpsPoints.chunked(GPS_POINTS_PER_CHUNK)
        require(hrChunks.size <= 0xFFFF && gpsChunks.size <= 0xFFFF) { "Workout exceeds wire chunk count" }

        val avgHr = hrSamples.takeIf { it.isNotEmpty() }?.let { list -> list.sumOf { it.bpm } / list.size } ?: 0
        val maxHr = hrSamples.maxOfOrNull { it.bpm } ?: 0

        // Walking and running distance is already emitted by passive DistanceCm
        // records. Reporting it again in the header would double-count it on iOS.
        val separateDistance = activity == HealthTlv.ACTIVITY_CYCLING || activity == HealthTlv.ACTIVITY_SWIMMING
        // Bound aggregates to this session and source. Raw overlapping records
        // from multiple providers can count an entire day against one workout.
        val distance = DistanceRecord.DISTANCE_TOTAL
        val energy = ActiveCaloriesBurnedRecord.ACTIVE_CALORIES_TOTAL
        val metrics = setOfNotNull(
            distance.takeIf { grants.distance && separateDistance },
            energy.takeIf { grants.activeCalories }
        )
        val totals = if (metrics.isEmpty()) null else hc.aggregate(
            AggregateRequest(metrics = metrics, timeRangeFilter = window, dataOriginFilter = origin)
        )
        val distanceMeters = totals?.get(distance)?.inMeters?.toLong()?.coerceIn(0L, 0xFFFFFFFFL) ?: 0L
        val activeKcal = totals?.get(energy)?.inKilocalories ?: 0.0

        val entities = mutableListOf<HealthRecordEntity>()
        entities += HealthRecordMapper.workoutHeader(
            activity = activity,
            startEpochMs = startMs,
            endEpochMs = endMs,
            activeMinutes = (endMs - startMs) / 60_000L,
            caloriesTenths = (activeKcal * 10).toInt().coerceIn(0, 0xFFFF),
            distanceMeters = distanceMeters,
            avgHrBpm = avgHr,
            maxHrBpm = maxHr,
            hrRecordCount = hrChunks.size,
            gpsRecordCount = gpsChunks.size
        )
        hrChunks.forEach { entities += HealthRecordMapper.workoutHrStream(it) }
        gpsChunks.forEach { entities += HealthRecordMapper.workoutGps(it) }
        return entities
    }

    private fun mapExerciseType(hcType: Int): Int = when (hcType) {
        ExerciseSessionRecord.EXERCISE_TYPE_RUNNING, ExerciseSessionRecord.EXERCISE_TYPE_RUNNING_TREADMILL -> HealthTlv.ACTIVITY_RUNNING
        ExerciseSessionRecord.EXERCISE_TYPE_WALKING -> HealthTlv.ACTIVITY_WALKING
        ExerciseSessionRecord.EXERCISE_TYPE_BIKING, ExerciseSessionRecord.EXERCISE_TYPE_BIKING_STATIONARY -> HealthTlv.ACTIVITY_CYCLING
        ExerciseSessionRecord.EXERCISE_TYPE_SWIMMING_POOL, ExerciseSessionRecord.EXERCISE_TYPE_SWIMMING_OPEN_WATER -> HealthTlv.ACTIVITY_SWIMMING
        ExerciseSessionRecord.EXERCISE_TYPE_STRENGTH_TRAINING, ExerciseSessionRecord.EXERCISE_TYPE_WEIGHTLIFTING -> HealthTlv.ACTIVITY_STRENGTH
        ExerciseSessionRecord.EXERCISE_TYPE_YOGA -> HealthTlv.ACTIVITY_YOGA
        ExerciseSessionRecord.EXERCISE_TYPE_HIKING -> HealthTlv.ACTIVITY_HIKING
        ExerciseSessionRecord.EXERCISE_TYPE_ELLIPTICAL -> HealthTlv.ACTIVITY_ELLIPTICAL
        ExerciseSessionRecord.EXERCISE_TYPE_ROWING, ExerciseSessionRecord.EXERCISE_TYPE_ROWING_MACHINE -> HealthTlv.ACTIVITY_ROWING
        ExerciseSessionRecord.EXERCISE_TYPE_HIGH_INTENSITY_INTERVAL_TRAINING -> HealthTlv.ACTIVITY_HIIT
        ExerciseSessionRecord.EXERCISE_TYPE_DANCING -> HealthTlv.ACTIVITY_DANCE
        ExerciseSessionRecord.EXERCISE_TYPE_BOXING -> HealthTlv.ACTIVITY_BOXING
        ExerciseSessionRecord.EXERCISE_TYPE_PILATES -> HealthTlv.ACTIVITY_PILATES
        ExerciseSessionRecord.EXERCISE_TYPE_GYMNASTICS -> HealthTlv.ACTIVITY_GYMNASTICS
        ExerciseSessionRecord.EXERCISE_TYPE_GOLF -> HealthTlv.ACTIVITY_GOLF
        ExerciseSessionRecord.EXERCISE_TYPE_TENNIS -> HealthTlv.ACTIVITY_TENNIS
        ExerciseSessionRecord.EXERCISE_TYPE_BASKETBALL -> HealthTlv.ACTIVITY_BASKETBALL
        ExerciseSessionRecord.EXERCISE_TYPE_SOCCER, ExerciseSessionRecord.EXERCISE_TYPE_FOOTBALL_AMERICAN -> HealthTlv.ACTIVITY_SOCCER
        ExerciseSessionRecord.EXERCISE_TYPE_RUGBY -> HealthTlv.ACTIVITY_RUGBY
        ExerciseSessionRecord.EXERCISE_TYPE_CRICKET -> HealthTlv.ACTIVITY_CRICKET
        ExerciseSessionRecord.EXERCISE_TYPE_SKIING -> HealthTlv.ACTIVITY_SKIING
        ExerciseSessionRecord.EXERCISE_TYPE_SNOWBOARDING -> HealthTlv.ACTIVITY_SNOWBOARDING
        ExerciseSessionRecord.EXERCISE_TYPE_SKATING, ExerciseSessionRecord.EXERCISE_TYPE_ICE_SKATING -> HealthTlv.ACTIVITY_SKATING
        ExerciseSessionRecord.EXERCISE_TYPE_ROCK_CLIMBING -> HealthTlv.ACTIVITY_CLIMBING
        else -> HealthTlv.ACTIVITY_OTHER
    }
}
