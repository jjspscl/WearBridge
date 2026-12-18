package com.wearos.ancsbridge.health

import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/**
 * Loader for the shared cross-platform wire fixtures
 * (docs/health/fixtures/wire-v2.json). The same file is read by the Swift
 * loader in ios-app/AncsBridgeTests/WireFixtures.swift.
 *
 * Each vector: name, hex, valid, kind (hello | caps | capsReply). Valid vectors
 * also carry the decimal fields for their kind.
 */
object WireFixtures {
    const val RELATIVE_PATH = "docs/health/fixtures/wire-v2.json"

    data class Vector(
        val name: String,
        val hex: String,
        val valid: Boolean,
        val kind: String,
        val json: JSONObject
    )

    /** Walks up from the Gradle module directory until the repo-relative fixture file is found. */
    fun repoRoot(): File {
        val start = File(System.getProperty("user.dir") ?: ".").absoluteFile
        var dir: File? = start
        while (dir != null) {
            if (File(dir, RELATIVE_PATH).isFile) return dir
            dir = dir.parentFile
        }
        error("$RELATIVE_PATH not found at or above $start")
    }

    fun load(): List<Vector> {
        val array = JSONArray(File(repoRoot(), RELATIVE_PATH).readText())
        return (0 until array.length()).map { i ->
            val o = array.getJSONObject(i)
            Vector(
                name = o.getString("name"),
                hex = o.getString("hex"),
                valid = o.getBoolean("valid"),
                kind = o.getString("kind"),
                json = o
            )
        }
    }

    fun hexToBytes(hex: String): ByteArray {
        require(hex.length % 2 == 0) { "odd hex length" }
        return ByteArray(hex.length / 2) { hex.substring(it * 2, it * 2 + 2).toInt(16).toByte() }
    }

    fun bytesToHex(bytes: ByteArray): String = bytes.joinToString("") { "%02x".format(it) }
}
