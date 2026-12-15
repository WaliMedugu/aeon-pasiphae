package com.blueparticlestudios.pasiphae.core.act

import android.media.MediaMetadataRetriever
import android.os.Environment
import android.util.Base64
import com.blueparticlestudios.pasiphae.core.Core
import com.blueparticlestudios.pasiphae.core.StepError
import com.blueparticlestudios.pasiphae.core.int
import com.blueparticlestudios.pasiphae.core.store.Trust
import com.blueparticlestudios.pasiphae.core.str
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import java.io.File

/**
 * Voice notes the phone has saved (WhatsApp keeps every one on shared storage),
 * so the relay can transcribe them. The screen only ever says "0:12"; this is
 * how Pasiphae hears what was said.
 *
 *   {"action":"list","count":5}  → newest first: id, app, at, seconds, bytes
 *   {"action":"get","id":"…"}    → that note's audio, base64 (the relay transcribes it;
 *                                   the audio itself never reaches the AI)
 *
 * Needs "All files access" (WhatsApp's folder is under Android/media).
 */
object VoiceNotes {

    private class Source(val pkg: String, val app: String, val dir: String)

    private val SOURCES = listOf(
        Source("com.whatsapp", "WhatsApp", "Android/media/com.whatsapp/WhatsApp/Media/WhatsApp Voice Notes"),
        Source("com.whatsapp.w4b", "WhatsApp Business", "Android/media/com.whatsapp.w4b/WhatsApp Business/Media/WhatsApp Business Voice Notes"),
    )
    private val AUDIO = setOf("opus", "ogg", "m4a", "aac", "mp3", "amr", "wav")

    /** ~30 min of WhatsApp opus: plenty, and well inside one relay message and the transcriber's limit. */
    private const val MAX_BYTES = 4L * 1024 * 1024

    private class Note(val file: File, val src: Source)

    fun handle(args: JsonObject): JsonObject {
        Core.gate.requireActive()
        if (!Environment.isExternalStorageManager()) {
            throw StepError(
                "NEEDS_PERMISSION",
                "Pasiphae can't open voice notes yet. Ask the user to open Pasiphae › menu › Status and tap Voice notes (it asks for \"All files access\").",
            )
        }
        return when (args.str("action") ?: "list") {
            "list" -> list((args.int("count") ?: 5).coerceIn(1, 30))
            "get" -> get(args.str("id") ?: throw StepError("BAD_ARGS", "get needs an id from list"))
            else -> throw StepError("BAD_ARGS", "action must be list or get")
        }
    }

    private fun notes(): List<Note> {
        val root = Environment.getExternalStorageDirectory()
        return SOURCES
            .filter { Core.gate.level(it.pkg) != Trust.BLOCKED }
            .flatMap { src ->
                File(root, src.dir).walkTopDown().maxDepth(3)
                    .filter { it.isFile && it.extension.lowercase() in AUDIO && it.length() > 0 }
                    .map { Note(it, src) }
                    .toList()
            }
            .sortedByDescending { it.file.lastModified() }
    }

    private fun list(count: Int): JsonObject {
        val all = notes()
        return buildJsonObject {
            put("notes", buildJsonArray {
                for (n in all.take(count)) add(buildJsonObject {
                    put("id", n.file.name)
                    put("app", n.src.app)
                    put("at", n.file.lastModified())
                    seconds(n.file)?.let { put("seconds", it) }
                    put("bytes", n.file.length())
                    // WhatsApp files your own recordings under Sent/.
                    put("sent", n.file.parentFile?.name == "Sent")
                })
            })
            put("total", all.size)
        }
    }

    private fun get(id: String): JsonObject {
        if (id.contains('/') || id.contains('\\') || id.startsWith(".")) throw StepError("BAD_ARGS", "Use an id from list.")
        val n = notes().firstOrNull { it.file.name == id } ?: throw StepError("NOT_FOUND", "No voice note \"$id\". List them again.")
        if (n.file.length() > MAX_BYTES) throw StepError("TOO_LONG", "That voice note is too long to transcribe (${n.file.length() / 1024 / 1024} MB).")
        Core.audit.add(org.json.JSONObject().put("op", "voice_note").put("app", n.src.pkg).put("detail", id).put("ok", true))
        return buildJsonObject {
            put("id", id)
            put("app", n.src.app)
            put("at", n.file.lastModified())
            put("mime", mime(n.file.extension.lowercase()))
            put("audio_base64", Base64.encodeToString(n.file.readBytes(), Base64.NO_WRAP))
        }
    }

    private fun seconds(f: File): Int? = try {
        MediaMetadataRetriever().use { r ->
            r.setDataSource(f.path)
            r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull()?.let { ((it + 500) / 1000).toInt() }
        }
    } catch (e: Exception) {
        null
    }

    private fun mime(ext: String) = when (ext) {
        "opus", "ogg" -> "audio/ogg"
        "m4a", "aac" -> "audio/mp4"
        "mp3" -> "audio/mpeg"
        "amr" -> "audio/amr"
        "wav" -> "audio/wav"
        else -> "application/octet-stream"
    }
}
