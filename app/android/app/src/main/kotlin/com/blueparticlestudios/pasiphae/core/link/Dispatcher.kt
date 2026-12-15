package com.blueparticlestudios.pasiphae.core.link

import android.os.BatteryManager
import android.os.Build
import com.blueparticlestudios.pasiphae.core.Core
import com.blueparticlestudios.pasiphae.core.PasiphaeService
import com.blueparticlestudios.pasiphae.core.StepError
import com.blueparticlestudios.pasiphae.core.act.Apps
import com.blueparticlestudios.pasiphae.core.bool
import com.blueparticlestudios.pasiphae.core.int
import com.blueparticlestudios.pasiphae.core.norm
import com.blueparticlestudios.pasiphae.core.notify.PasiphaeNotifications
import com.blueparticlestudios.pasiphae.core.now
import com.blueparticlestudios.pasiphae.core.store.MemoryStore
import com.blueparticlestudios.pasiphae.core.store.Trust
import com.blueparticlestudios.pasiphae.core.str
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.supervisorScope
import kotlinx.coroutines.isActive
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

/**
 * Transport-independent request handling: the USB dev link and the relay link
 * both call [handle], so every tool behaves identically however Claude connects.
 *
 * Request:  {"id": "7", "tool": "observe" | "act" | "status" | "notifications" | "apps" | "memory" | "voice_notes" | "listen", "args": {...}}
 * Response: {"id": "7", "ok": true, "result": {...}, "ms": 41}
 *           {"id": "7", "ok": false, "error": {"code": "NOT_FOUND", "message": "..."}}
 * Text-only tools put their answer in result.text.
 */
class Dispatcher(private val svc: PasiphaeService) {

    suspend fun handle(line: String, source: String = "devlink"): String {
        val t0 = now()
        val req = try {
            Json.parseToJsonElement(line) as? JsonObject
        } catch (e: Exception) {
            null
        } ?: return error(null, "BAD_JSON", "Send one JSON object per line", t0)
        val id = req["id"]
        val args = req["args"] as? JsonObject ?: JsonObject(emptyMap())
        return try {
            val result = haltable { when (val tool = req.str("tool")) {
                "observe" -> svc.executor.observe(args, source)
                "act" -> svc.executor.act(args, source)
                "status" -> status()
                "notifications" -> text(
                    PasiphaeNotifications.handle(
                        mapOf("action" to args.str("action"), "key" to args.str("key"), "text" to args.str("text"), "app" to args.str("app")),
                        allowDuplicate = args.bool("allow_duplicate") == true,
                    ),
                )
                "apps" -> text(apps(args.str("query")))
                "memory" -> text(memory(args))
                "voice_notes" -> com.blueparticlestudios.pasiphae.core.act.VoiceNotes.handle(args)
                "listen" -> com.blueparticlestudios.pasiphae.core.listen.ScreenAudio.handle(svc, args)
                else -> throw StepError("UNKNOWN_TOOL", "Unknown tool \"$tool\"")
            } }
            buildJsonObject {
                id?.let { put("id", it) }
                put("ok", true)
                put("result", result)
                put("ms", now() - t0)
            }.toString()
        } catch (e: StepError) {
            error(req, e.code, e.message ?: "", t0)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            error(req, "INTERNAL", e.toString(), t0)
        }
    }

    /**
     * Runs one tool call where Stop can reach it, whichever link brought it (relay
     * or USB). Stop cancels it where it stands and the caller hears STOPPED at
     * once; if the caller itself went away, that cancellation passes on as usual.
     */
    private suspend fun <T> haltable(block: suspend () -> T): T = supervisorScope {
        val job = async { block() }
        running += job
        try {
            job.await()
        } catch (e: CancellationException) {
            if (job in halted && isActive) throw StepError("STOPPED", STOPPED_MESSAGE)
            throw e
        } finally {
            running -= job
            halted -= job
        }
    }

    private fun status(): JsonObject {
        val (w, h) = svc.reader.screenSize()
        val battery = svc.getSystemService(BatteryManager::class.java)
        val fg = svc.rootInActiveWindow?.packageName?.toString()
        return buildJsonObject {
            put("service", "connected")
            put("paused", Core.config.paused)
            put("device", RelayLink.deviceName())
            put("android", Build.VERSION.RELEASE)
            put("sdk", Build.VERSION.SDK_INT)
            put("screen", "${w}x$h")
            put("foreground", if (fg != null && Core.gate.level(fg) == Trust.BLOCKED) "(blocked app)" else fg)
            put("battery_percent", battery.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY))
            put("charging", battery.isCharging)
            put("notification_access", PasiphaeNotifications.instance != null)
            put("keyboard_api", Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU && svc.inputMethod != null)
        }
    }

    private fun apps(query: String?): String {
        val q = query?.let(::norm)
        val list = Apps.launchable(svc)
            .filter { Core.gate.level(it.pkg) != Trust.BLOCKED }
            .filter { q == null || norm(it.label).contains(q) || it.pkg.contains(q) }
            .sortedBy { it.label.lowercase() }
        if (list.isEmpty()) return "No installed apps match \"$query\"."
        return list.take(80).joinToString("\n") { "${it.label} (${it.pkg})" } +
            if (list.size > 80) "\n… ${list.size - 80} more; search with a query." else ""
    }

    private fun memory(args: JsonObject): String {
        val scope = args.str("app")?.takeIf { it.isNotBlank() } ?: MemoryStore.ME
        val mem = Core.memory
        return when (args.str("action") ?: "get") {
            "get" -> {
                val notes = mem.notes(scope)
                if (notes.isEmpty()) "No notes for $scope yet." else notes.mapIndexed { i, n -> "$i. $n" }.joinToString("\n")
            }
            "add" -> {
                val note = args.str("note") ?: throw StepError("BAD_ARGS", "add needs a note")
                mem.add(scope, note)
                "Saved for $scope."
            }
            "remove" -> {
                val index = args.int("index") ?: throw StepError("BAD_ARGS", "remove needs an index (from get)")
                if (mem.remove(scope, index)) "Removed note $index from $scope." else throw StepError("NOT_FOUND", "No note $index for $scope.")
            }
            else -> throw StepError("BAD_ARGS", "action must be get, add or remove")
        }
    }

    private fun text(s: String) = buildJsonObject { put("text", s) }

    private fun error(req: JsonObject?, code: String, message: String, t0: Long) = buildJsonObject {
        req?.get("id")?.let { put("id", it) }
        put("ok", false)
        put("error", buildJsonObject { put("code", code); put("message", message) })
        put("ms", now() - t0)
    }.toString()

    companion object {
        /** Tool calls running now, from every link. */
        private val running = java.util.concurrent.ConcurrentHashMap.newKeySet<Job>()

        /** The ones Stop cut off (not those cancelled for any other reason). */
        private val halted = java.util.concurrent.ConcurrentHashMap.newKeySet<Job>()

        /** Stop: every call in flight is cancelled where it stands and answers STOPPED. */
        fun cancelAll() {
            for (j in running) {
                halted += j
                j.cancel()
            }
        }

        const val STOPPED_MESSAGE = "Stopped by the user: they pressed Stop on the phone. End the task now; don't retry."
    }
}
