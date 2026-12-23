package com.wearos.ancsbridge.health

import androidx.sqlite.db.SupportSQLiteDatabase
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Test
import java.io.File
import java.lang.reflect.Proxy
import java.sql.DriverManager
import java.sql.Statement

/** Run the production SQL on synthetic v2 rows without an emulator or any on-device database. */
class HealthMigrationTest {
    private fun migrate(sql: Statement) {
        val type = SupportSQLiteDatabase::class.java
        val db = Proxy.newProxyInstance(type.classLoader, arrayOf(type)) { _, method, args ->
            check(method.name == "execSQL")
            sql.execute(args.single() as String)
            null
        } as SupportSQLiteDatabase
        HealthDatabase.MIGRATION_1_2.migrate(db)
        sql.execute("INSERT INTO collector_checkpoint VALUES ('bucket', 0, 0, 0, 42, 100, 200)")
        HealthDatabase.MIGRATION_2_3.migrate(db)
    }

    private fun Statement.scalar(sql: String): String = executeQuery(sql).use { rows ->
        check(rows.next())
        rows.getString(1)
    }

    @Test
    fun migrationPreservesQueueSeenIdsCheckpointsAndSequence() {
        DriverManager.getConnection("jdbc:sqlite::memory:").use { connection ->
            connection.createStatement().use { sql ->
                sql.execute("CREATE TABLE health_records(record_id INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL," +
                    "type INTEGER NOT NULL, start_epoch_ms INTEGER NOT NULL, end_epoch_ms INTEGER NOT NULL," +
                    "value REAL, meta_json TEXT, sent_at INTEGER)")
                sql.execute("CREATE TABLE seen_hc_records(hc_record_id TEXT PRIMARY KEY NOT NULL)")
                sql.execute("INSERT INTO health_records VALUES (7,2,100,200,10,NULL,NULL),(9,9,300,400,3,NULL,500)")
                sql.execute("INSERT INTO seen_hc_records VALUES ('synthetic')")
                migrate(sql)
                assertEquals("7", sql.scalar("SELECT record_id FROM health_records WHERE sent_at IS NULL"))
                assertEquals("500", sql.scalar("SELECT sent_at FROM health_records WHERE record_id=9"))
                assertEquals("42", sql.scalar("SELECT pending_total FROM collector_checkpoint WHERE name='bucket'"))
                assertEquals("synthetic", sql.scalar("SELECT hc_record_id FROM seen_hc_records"))
                sql.execute("INSERT INTO health_records(type,start_epoch_ms,end_epoch_ms) VALUES(11,500,600)")
                assertEquals("10", sql.scalar("SELECT MAX(record_id) FROM health_records"))

                val schema = File(WireFixtures.repoRoot(),
                    "wearos-app/app/schemas/com.wearos.ancsbridge.health.HealthDatabase/3.json")
                val entities = JSONObject(schema.readText()).getJSONObject("database").getJSONArray("entities")
                val summary = (0 until entities.length()).map { entities.getJSONObject(it) }
                    .single { it.getString("tableName") == "local_summary" }
                val index = summary.getJSONArray("indices").getJSONObject(0)
                for ((name, item) in listOf("local_summary" to summary, index.getString("name") to index)) {
                    val expected = item.getString("createSql").replace("\${TABLE_NAME}", "local_summary")
                        .replace(" IF NOT EXISTS", "")
                    assertEquals(expected, sql.scalar("SELECT sql FROM sqlite_master WHERE name='$name'"))
                }

                sql.execute("INSERT OR IGNORE INTO local_summary(kind,start_ms,end_ms,value) VALUES " +
                    "(1,99,99,60),(1,100,100,61),(1,100,100,61),(2,10,19,7),(3,10,20,0),(4,10,20,90),(5,10,20,1)")
                sql.execute("DELETE FROM health_records WHERE record_id IN (7,10)")
                assertEquals("6", sql.scalar("SELECT COUNT(*) FROM local_summary"))
                connection.prepareStatement(LocalSummaries.PRUNE_SQL).use { prune ->
                    prune.setLong(1, 100)
                    prune.setLong(2, 20)
                    assertEquals(2, prune.executeUpdate())
                }
                assertEquals("1,3,4,5", sql.scalar("SELECT group_concat(kind) FROM (SELECT kind FROM local_summary ORDER BY kind)"))
                assertEquals("9", sql.scalar("SELECT record_id FROM health_records"))
            }
        }
    }
}
