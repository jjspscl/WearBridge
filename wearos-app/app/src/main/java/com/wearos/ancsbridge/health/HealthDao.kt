package com.wearos.ancsbridge.health

import androidx.room.ColumnInfo
import androidx.room.Dao
import androidx.room.Database
import androidx.room.Entity
import androidx.room.Insert
import androidx.room.OnConflictStrategy
import androidx.room.PrimaryKey
import androidx.room.Query
import androidx.room.RoomDatabase
import androidx.room.Room
import androidx.room.Transaction
import androidx.room.migration.Migration
import androidx.sqlite.db.SupportSQLiteDatabase
import android.content.Context

/**
 * Buffered health records awaiting delivery to the iPhone companion.
 * Only explicit ACKs and the 14-day retention policy remove queued rows.
 */
@Entity(tableName = "health_records")
data class HealthRecordEntity(
    @PrimaryKey(autoGenerate = true)
    @ColumnInfo(name = "record_id")
    val recordId: Long = 0,

    /** One of HealthTlv.TYPE_* */
    @ColumnInfo(name = "type")
    val type: Int,

    @ColumnInfo(name = "start_epoch_ms")
    val startEpochMs: Long,

    @ColumnInfo(name = "end_epoch_ms")
    val endEpochMs: Long,

    /** Primary numeric value (bpm, step count, battery %) when the type has one. */
    @ColumnInfo(name = "value")
    val value: Double? = null,

    /** Type-specific extras as JSON (sleep stage, workout fields, HR samples). */
    @ColumnInfo(name = "meta_json")
    val metaJson: String? = null,

    /** Epoch ms when selected for this transfer pass; NULL = pending. */
    @ColumnInfo(name = "sent_at")
    val sentAt: Long? = null
)

/**
 * Collector checkpoint (schema v2). One row per named state:
 *  - "steps_bucket": pending_* hold the unfinished steps accumulation.
 *  - "floors" / "distance" / "steps_daily": day, high (high-water mark) and
 *    last_ts (latest accepted sample end) of a DailyCounter.
 * Written in the same transaction as the records it accounts for.
 */
@Entity(tableName = "collector_checkpoint")
data class CollectorCheckpointEntity(
    @PrimaryKey
    @ColumnInfo(name = "name")
    val name: String,

    @ColumnInfo(name = "day")
    val day: Long,

    @ColumnInfo(name = "high")
    val high: Long,

    @ColumnInfo(name = "last_ts")
    val lastTs: Long,

    @ColumnInfo(name = "pending_total")
    val pendingTotal: Long,

    @ColumnInfo(name = "pending_start")
    val pendingStart: Long,

    @ColumnInfo(name = "pending_end")
    val pendingEnd: Long
)

@Dao
interface HealthDao {

    @Insert
    suspend fun insert(record: HealthRecordEntity): Long

    @Insert
    suspend fun insertAll(records: List<HealthRecordEntity>)

    @Query("SELECT * FROM health_records WHERE sent_at IS NULL ORDER BY record_id ASC LIMIT :limit")
    suspend fun oldestUnsent(limit: Int): List<HealthRecordEntity>

    @Query("SELECT MIN(record_id) FROM health_records WHERE sent_at IS NULL")
    suspend fun oldestUnsentId(): Long?

    @Query("UPDATE health_records SET sent_at = :timestampMs WHERE record_id IN (:ids)")
    suspend fun markSent(ids: List<Long>, timestampMs: Long)

    @Query("UPDATE health_records SET sent_at = NULL WHERE record_id IN (:ids)")
    suspend fun clearSentFor(ids: List<Long>)

    @Query("UPDATE health_records SET sent_at = NULL WHERE sent_at IS NOT NULL")
    suspend fun clearAllSent()

    @Query("DELETE FROM health_records WHERE record_id IN (:ids)")
    suspend fun deleteByIds(ids: List<Long>)

    @Query("SELECT COUNT(*) FROM health_records WHERE sent_at IS NULL")
    suspend fun unsentCount(): Int

    /** Every buffered row awaiting an ACK, including held and sent-but-unacknowledged rows. */
    @Query("SELECT COUNT(*) FROM health_records")
    suspend fun bufferedCount(): Int

    @Query("DELETE FROM health_records")
    suspend fun deleteAll()

    /** Safety valve: unsent records older than the cutoff can't grow the DB forever. */
    @Query("DELETE FROM health_records WHERE start_epoch_ms < :cutoffEpochMs")
    suspend fun deleteOlderThan(cutoffEpochMs: Long): Int

    /**
     * Health Connect import unit: seen ids and new records commit or roll back
     * together, so a failed poll cannot mark sessions seen without inserting them.
     */
    @Transaction
    suspend fun importAtomic(records: List<HealthRecordEntity>, seen: SeenHcRecord) {
        if (insertSeenIgnore(seen) != -1L) insertAll(records)
    }

    @Insert(onConflict = OnConflictStrategy.IGNORE)
    suspend fun insertSeenIgnore(seen: SeenHcRecord): Long

    @Query("SELECT * FROM collector_checkpoint")
    suspend fun loadCheckpoints(): List<CollectorCheckpointEntity>

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun upsertCheckpoints(rows: List<CollectorCheckpointEntity>)

    @Query("DELETE FROM collector_checkpoint WHERE name IN (:names)")
    suspend fun deleteCheckpoints(names: List<String>)

    /**
     * Atomic state transition: outgoing rows and the checkpoint that accounts for
     * them (pending bucket, counter high-water marks) commit or roll back together.
     */
    @Transaction
    suspend fun commitTransition(
        records: List<HealthRecordEntity>,
        upserts: List<CollectorCheckpointEntity>,
        deleteNames: List<String>
    ) {
        if (records.isNotEmpty()) insertAll(records)
        if (upserts.isNotEmpty()) upsertCheckpoints(upserts)
        if (deleteNames.isNotEmpty()) deleteCheckpoints(deleteNames)
    }

    /**
     * Same as [commitTransition], plus the private local summaries for the committed rows.
     * Summaries are idempotent (unique key) and never touched by ACK. Sleep summaries
     * skip any interval that overlaps an existing one, so a stage never double-counts.
     */
    @Transaction
    suspend fun commitTransitionWithSummaries(
        records: List<HealthRecordEntity>,
        upserts: List<CollectorCheckpointEntity>,
        deleteNames: List<String>
    ) {
        commitTransition(records, upserts, deleteNames)
        for (row in records.mapNotNull { LocalSummaries.from(it) }) {
            if (row.kind == LocalSummaries.KIND_SLEEP &&
                overlapCount(LocalSummaries.KIND_SLEEP, row.startMs, row.endMs) > 0
            ) continue
            insertSummaryIgnore(row)
        }
    }

    @Insert(onConflict = OnConflictStrategy.IGNORE)
    suspend fun insertSummaryIgnore(row: LocalSummaryEntity): Long

    @Query("SELECT COUNT(*) FROM local_summary WHERE kind = :kind AND start_ms < :endMs AND end_ms > :startMs")
    suspend fun overlapCount(kind: Int, startMs: Long, endMs: Long): Int

    /** Heart rate older than 48 h and activity/sleep older than 14 d are removed. Never ACK-driven. */
    @Query(LocalSummaries.PRUNE_SQL)
    suspend fun pruneSummaries(hrCutoff: Long, activityCutoff: Long): Int

    @Query("SELECT * FROM local_summary WHERE kind = :kind AND end_ms >= :sinceMs ORDER BY start_ms ASC")
    suspend fun summariesSince(kind: Int, sinceMs: Long): List<LocalSummaryEntity>

    @Query("SELECT MAX(id) FROM local_summary")
    fun observeSummaryChanges(): kotlinx.coroutines.flow.Flow<Long?>
}

/**
 * Health Connect record ids already imported into health_records — prevents
 * duplicate Room rows when the same SleepSession/ExerciseSession is read twice.
 */
@Entity(tableName = "seen_hc_records")
data class SeenHcRecord(
    @PrimaryKey
    @ColumnInfo(name = "hc_record_id")
    val hcRecordId: String
)

@Dao
interface SeenHcDao {

    @Insert(onConflict = OnConflictStrategy.IGNORE)
    suspend fun insertAll(records: List<SeenHcRecord>)

    @Query("SELECT hc_record_id FROM seen_hc_records WHERE hc_record_id IN (:ids)")
    suspend fun existingIds(ids: List<String>): List<String>
}

@Database(
    entities = [
        HealthRecordEntity::class,
        SeenHcRecord::class,
        CollectorCheckpointEntity::class,
        LocalSummaryEntity::class
    ],
    version = 3,
    exportSchema = true
)
abstract class HealthDatabase : RoomDatabase() {
    abstract fun healthDao(): HealthDao
    abstract fun seenHcDao(): SeenHcDao

    companion object {
        /** v1 → v2: adds the collector checkpoint table. Existing rows are preserved. */
        val MIGRATION_1_2: Migration = object : Migration(1, 2) {
            override fun migrate(db: SupportSQLiteDatabase) {
                db.execSQL(
                    "CREATE TABLE IF NOT EXISTS `collector_checkpoint` (" +
                        "`name` TEXT NOT NULL, " +
                        "`day` INTEGER NOT NULL, " +
                        "`high` INTEGER NOT NULL, " +
                        "`last_ts` INTEGER NOT NULL, " +
                        "`pending_total` INTEGER NOT NULL, " +
                        "`pending_start` INTEGER NOT NULL, " +
                        "`pending_end` INTEGER NOT NULL, " +
                        "PRIMARY KEY(`name`))"
                )
            }
        }

        /** v2 → v3: adds the private local summary table. Queued rows and checkpoints are untouched. */
        val MIGRATION_2_3: Migration = object : Migration(2, 3) {
            override fun migrate(db: SupportSQLiteDatabase) {
                db.execSQL(
                    "CREATE TABLE IF NOT EXISTS `local_summary` (" +
                        "`id` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, " +
                        "`kind` INTEGER NOT NULL, " +
                        "`start_ms` INTEGER NOT NULL, " +
                        "`end_ms` INTEGER NOT NULL, " +
                        "`value` INTEGER NOT NULL)"
                )
                db.execSQL(
                    "CREATE UNIQUE INDEX IF NOT EXISTS `index_local_summary_kind_start_ms_end_ms` " +
                        "ON `local_summary` (`kind`, `start_ms`, `end_ms`)"
                )
            }
        }

        @Volatile
        private var instance: HealthDatabase? = null

        /** No destructive fallback: an unknown version fails loudly instead of wiping buffered records. */
        fun get(context: Context): HealthDatabase =
            instance ?: synchronized(this) {
                instance ?: Room.databaseBuilder(
                    context.applicationContext,
                    HealthDatabase::class.java,
                    "health_bridge.db"
                ).addMigrations(MIGRATION_1_2, MIGRATION_2_3).build().also { instance = it }
            }
    }
}
