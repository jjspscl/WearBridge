package com.wearos.ancsbridge.health

import androidx.room.ColumnInfo
import androidx.room.Entity
import androidx.room.Index
import androidx.room.PrimaryKey

/**
 * Private on-watch history for the Health hub and tiles. Rows are written in the same
 * transaction as the outgoing records they summarise, but ACK never deletes them.
 * Retention: heart rate 48 h, activity and sleep 14 days. The unique key makes
 * replayed commits idempotent.
 */
@Entity(
    tableName = "local_summary",
    indices = [Index(value = ["kind", "start_ms", "end_ms"], unique = true)]
)
data class LocalSummaryEntity(
    @PrimaryKey(autoGenerate = true)
    @ColumnInfo(name = "id")
    val id: Long = 0,

    /** One of LocalSummaries.KIND_* */
    @ColumnInfo(name = "kind")
    val kind: Int,

    @ColumnInfo(name = "start_ms")
    val startMs: Long,

    @ColumnInfo(name = "end_ms")
    val endMs: Long,

    /** bpm for heart rate, step count for activity, 0 for sleep (duration is end − start). */
    @ColumnInfo(name = "value")
    val value: Long
)

object LocalSummaries {
    const val KIND_HEART_RATE = 1
    const val KIND_ACTIVITY = 2
    const val KIND_SLEEP = 3
    const val KIND_DISTANCE_CM = 4
    const val KIND_FLOORS = 5

    const val HR_RETENTION_MS = 48L * 60 * 60 * 1000
    const val ACTIVITY_RETENTION_MS = 14L * 24 * 60 * 60 * 1000
    const val PRUNE_SQL = "DELETE FROM local_summary WHERE " +
        "(kind = $KIND_HEART_RATE AND end_ms < :hrCutoff) OR " +
        "(kind <> $KIND_HEART_RATE AND end_ms < :activityCutoff)"

    /** Maps a committed outgoing row to its local summary, or null when the type has no summary. */
    fun from(record: HealthRecordEntity): LocalSummaryEntity? = when (record.type) {
        HealthTlv.TYPE_HEART_RATE -> LocalSummaryEntity(
            kind = KIND_HEART_RATE,
            startMs = record.startEpochMs,
            endMs = record.endEpochMs,
            value = record.value?.toLong() ?: 0L
        )
        HealthTlv.TYPE_STEPS -> LocalSummaryEntity(
            kind = KIND_ACTIVITY,
            startMs = record.startEpochMs,
            endMs = record.endEpochMs,
            value = record.value?.toLong() ?: 0L
        )
        HealthTlv.TYPE_DISTANCECM -> LocalSummaryEntity(
            kind = KIND_DISTANCE_CM,
            startMs = record.startEpochMs,
            endMs = record.endEpochMs,
            value = record.value?.toLong() ?: 0L
        )
        HealthTlv.TYPE_FLOORS -> LocalSummaryEntity(
            kind = KIND_FLOORS,
            startMs = record.startEpochMs,
            endMs = record.endEpochMs,
            value = record.value?.toLong() ?: 0L
        )
        HealthTlv.TYPE_DETECTED_SLEEP -> LocalSummaryEntity(
            kind = KIND_SLEEP,
            startMs = record.startEpochMs,
            endMs = record.endEpochMs,
            value = 0L
        )
        else -> null
    }

    fun hrCutoff(nowMs: Long) = nowMs - HR_RETENTION_MS
    fun activityCutoff(nowMs: Long) = nowMs - ACTIVITY_RETENTION_MS
}
