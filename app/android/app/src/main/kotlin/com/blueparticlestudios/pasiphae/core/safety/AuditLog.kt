package com.blueparticlestudios.pasiphae.core.safety

import android.content.Context
import org.json.JSONObject
import java.io.File

/**
 * Every action Claude takes, on the phone only (never sent to the relay).
 * JSON lines; trimmed to the newest half when it passes [MAX_BYTES].
 */
class AuditLog(context: Context) {
    private val file = File(context.filesDir, "audit.jsonl")

    @Synchronized
    fun add(entry: JSONObject) {
        entry.put("t", System.currentTimeMillis())
        file.appendText(entry.toString() + "\n")
        if (file.length() > MAX_BYTES) {
            val lines = file.readLines()
            file.writeText(lines.drop(lines.size / 2).joinToString("\n", postfix = "\n"))
        }
    }

    /** Newest first. */
    @Synchronized
    fun recent(limit: Int): List<String> =
        if (!file.exists()) emptyList() else file.readLines().filter { it.isNotBlank() }.takeLast(limit).reversed()

    @Synchronized
    fun clear() {
        file.delete()
    }

    companion object {
        const val MAX_BYTES = 1_000_000L
    }
}
