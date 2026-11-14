package com.blueparticlestudios.pasiphae.core.store

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/**
 * Notes that make Claude faster next time, kept on the phone.
 *  - scope = a package: how that app works ("search is top-right", "send = paper plane").
 *  - scope = "me": how the user writes, nicknames, sign-offs.
 */
class MemoryStore(context: Context) {
    private val file = File(context.filesDir, "memory.json")

    @Synchronized
    fun notes(scope: String): List<String> {
        val arr = load().optJSONArray(scope) ?: return emptyList()
        return (0 until arr.length()).map { arr.getString(it) }
    }

    @Synchronized
    fun all(): Map<String, List<String>> {
        val o = load()
        return o.keys().asSequence().associateWith { k ->
            val a = o.getJSONArray(k)
            (0 until a.length()).map { a.getString(it) }
        }
    }

    @Synchronized
    fun add(scope: String, note: String) {
        val clean = note.trim().take(MAX_NOTE)
        require(clean.isNotEmpty()) { "Empty note" }
        val o = load()
        val arr = o.optJSONArray(scope) ?: JSONArray()
        if ((0 until arr.length()).any { arr.getString(it) == clean }) return
        if (arr.length() >= MAX_NOTES) arr.remove(0)
        arr.put(clean)
        o.put(scope, arr)
        save(o)
    }

    @Synchronized
    fun remove(scope: String, index: Int): Boolean {
        val o = load()
        val arr = o.optJSONArray(scope) ?: return false
        if (index !in 0 until arr.length()) return false
        arr.remove(index)
        if (arr.length() == 0) o.remove(scope) else o.put(scope, arr)
        save(o)
        return true
    }

    private fun load(): JSONObject = try {
        if (file.exists()) JSONObject(file.readText()) else JSONObject()
    } catch (e: Exception) {
        JSONObject()
    }

    private fun save(o: JSONObject) {
        val tmp = File(file.parentFile, "${file.name}.tmp")
        tmp.writeText(o.toString())
        tmp.renameTo(file)
    }

    companion object {
        const val ME = "me"
        const val MAX_NOTES = 25
        const val MAX_NOTE = 300
    }
}
