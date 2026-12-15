package com.blueparticlestudios.pasiphae.core.listen

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioPlaybackCaptureConfiguration
import android.media.AudioRecord
import android.media.MediaRecorder
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.util.Base64
import com.blueparticlestudios.pasiphae.R
import com.blueparticlestudios.pasiphae.core.Core
import com.blueparticlestudios.pasiphae.core.PasiphaeService
import com.blueparticlestudios.pasiphae.core.act.DrivingOverlay
import com.blueparticlestudios.pasiphae.core.act.PointerKind
import com.blueparticlestudios.pasiphae.core.bool
import com.blueparticlestudios.pasiphae.core.StepError
import com.blueparticlestudios.pasiphae.core.int
import com.blueparticlestudios.pasiphae.core.str
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * "What is this video saying?": records what the phone is playing (TikTok,
 * YouTube, a voice note, anything) for a few seconds and hands it to the relay
 * to transcribe.
 *
 *   {"seconds": 15}                      → the microphone hears the speaker, like a
 *                                          person in the room would (no prompt)
 *   {"seconds": 15, "source":"playback"} → the phone's own audio, straight from the app
 *                                          (Android asks the user to tap Start first;
 *                                          only for headphones, where the mic hears nothing)
 *
 * Playback capture's OK is held for [IDLE_MS] after use, and the status bar shows
 * the cast icon while it is. Nothing is recorded until asked, and only for the
 * seconds asked.
 */
object ScreenAudio {
    private const val RATE = 16_000
    private const val MAX_SECONDS = 60
    private const val DEFAULT_MAX_S = 30
    private const val MIN_MS = 2_500L
    private const val QUIET_END_MS = 2_200L
    private const val NOTHING_MS = 6_000L
    private const val SOUND_RMS = 260f
    private const val IDLE_MS = 10 * 60_000L
    private const val CONSENT_WAIT_MS = 45_000L

    private val lock = Mutex()
    private val main = Handler(Looper.getMainLooper())
    @Volatile private var projection: MediaProjection? = null
    private var consent: CompletableDeferred<Pair<Int, Intent?>>? = null
    private val idleStop = Runnable { stop() }

    suspend fun handle(ctx: Context, args: JsonObject): JsonObject = lock.withLock {
        Core.gate.requireActive()
        if (ctx.checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            throw StepError("NEEDS_PERMISSION", "Pasiphae needs the microphone permission to listen. Ask the user to tap the mic in Pasiphae once and allow it.")
        }
        // "seconds" is the most it will listen; it stops sooner once the sound is over.
        val most = (args.int("seconds") ?: DEFAULT_MAX_S).coerceIn(2, MAX_SECONDS)
        val fixed = args.bool("fixed") == true
        val mic = args.str("source") != "playback"
        val overlay = driving()
        overlay?.show()
        overlay?.kind(PointerKind.MIC)
        overlay?.say("Listening")
        val pcm = try {
            if (mic) record(null, most, fixed, overlay) else record(projectionFor(ctx), most, fixed, overlay)
        } finally {
            overlay?.kind(PointerKind.POINTER)
            overlay?.hideSoon()
        }
        val seconds = (pcm.size + RATE / 2) / RATE
        main.removeCallbacks(idleStop)
        if (projection != null) main.postDelayed(idleStop, IDLE_MS)
        Core.audit.add(org.json.JSONObject().put("op", "listen").put("detail", "${if (mic) "mic" else "playback"} ${seconds}s").put("ok", true))
        buildJsonObject {
            put("source", if (mic) "mic" else "playback")
            put("seconds", seconds)
            // Peak level: near zero means nothing was playing, or the app blocks capture.
            put("peak", peak(pcm))
            put("mime", "audio/wav")
            put("audio_base64", Base64.encodeToString(wav(pcm), Base64.NO_WRAP))
        }
    }

    /** The held OK, or ask for one on the phone and wait for the tap. */
    private suspend fun projectionFor(ctx: Context): MediaProjection {
        projection?.let { return it }
        val waiting = CompletableDeferred<Pair<Int, Intent?>>()
        consent = waiting
        ctx.startActivity(Intent(ctx, ConsentActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        val (code, data) = withTimeoutOrNull(CONSENT_WAIT_MS) { waiting.await() }
            ?: throw StepError("NEEDS_APPROVAL", "The phone is asking the user to allow listening (\"Start recording or casting?\"). Ask them to tap Start, then try again.")
        if (code != Activity.RESULT_OK || data == null) throw StepError("DENIED", "The user said no to letting Pasiphae hear the phone's audio.")
        // ConsentActivity started the foreground service while it was still on screen
        // (Android only allows that from the foreground); wait until it's up, since
        // the projection may only be taken once it is.
        val up = try { withTimeoutOrNull(5_000) { HoldService.started.await() } } catch (e: Exception) { null }
        up ?: throw StepError("INTERNAL", "Android wouldn't start listening. Ask the user to try again with Pasiphae open.")
        val mpm = ctx.getSystemService(MediaProjectionManager::class.java)
        val p = mpm.getMediaProjection(code, data) ?: throw StepError("INTERNAL", "Android didn't hand over the audio.")
        p.registerCallback(object : MediaProjection.Callback() {
            override fun onStop() { if (projection === p) { projection = null; HoldService.stop(ctx) } }
        }, main)
        projection = p
        return p
    }

    internal fun consentResult(code: Int, data: Intent?) {
        consent?.complete(code to data)
        consent = null
    }

    /** Let go of the OK (idle, or the user stopped it from the status bar). */
    fun stop() {
        projection?.stop()
        projection = null
    }

    @SuppressLint("MissingPermission") // checked in handle()
    /** The overlay Pasiphae acts under, if the service is up. */
    private fun driving(): DrivingOverlay? = try {
        PasiphaeService.instance?.executor?.overlay
    } catch (_: UninitializedPropertyAccessException) {
        null
    }

    /**
     * Records from the moment it's asked (no warm-up), for at most [most] seconds.
     * Unless [fixed], it ends when the sound is really over: [QUIET_END_MS] of
     * quiet after there was sound, never in a pause mid-sentence, and never
     * before [MIN_MS]. The loudness feeds the pointer's sound waves.
     */
    private suspend fun record(p: MediaProjection?, most: Int, fixed: Boolean, overlay: DrivingOverlay?): ShortArray = withContext(Dispatchers.IO) {
        val format = AudioFormat.Builder().setEncoding(AudioFormat.ENCODING_PCM_16BIT).setSampleRate(RATE).setChannelMask(AudioFormat.CHANNEL_IN_MONO).build()
        val min = AudioRecord.getMinBufferSize(RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
        val builder = AudioRecord.Builder().setAudioFormat(format).setBufferSizeInBytes(maxOf(min, RATE))
        if (p != null) {
            builder.setAudioPlaybackCaptureConfig(
                AudioPlaybackCaptureConfiguration.Builder(p)
                    .addMatchingUsage(AudioAttributes.USAGE_MEDIA)
                    .addMatchingUsage(AudioAttributes.USAGE_GAME)
                    .addMatchingUsage(AudioAttributes.USAGE_UNKNOWN)
                    .build(),
            )
        } else {
            builder.setAudioSource(MediaRecorder.AudioSource.MIC)
        }
        val rec = builder.build()
        if (rec.state != AudioRecord.STATE_INITIALIZED) { rec.release(); throw StepError("INTERNAL", "The phone wouldn't start recording.") }
        val out = ShortArray(RATE * most)
        var n = 0
        try {
            rec.startRecording()
            var floor = Float.MAX_VALUE // the room's own hum, learned as it goes
            var heard = false
            var quietMs = 0L
            val block = RATE / 10 // 100 ms
            while (n < out.size) {
                Core.gate.requireActive() // Pause stops it mid-take
                val got = rec.read(out, n, minOf(block, out.size - n))
                if (got < 0) break
                var sum = 0.0
                for (i in n until n + got) sum += out[i].toDouble() * out[i]
                val rms = kotlin.math.sqrt(sum / maxOf(1, got)).toFloat()
                n += got
                overlay?.level((rms / 5000f).coerceIn(0f, 1f))
                if (fixed) continue
                floor = minOf(floor * 1.002f + 1f, maxOf(rms, 30f)) // slowly forgets, follows the quietest
                // Sound: loud in absolute terms (a speaker playing), or clearly above the room's hum.
                val loud = rms > SOUND_RMS || rms > floor * 2.2f
                if (loud) { heard = true; quietMs = 0 } else quietMs += got * 1000L / RATE
                val elapsed = n * 1000L / RATE
                if (elapsed >= MIN_MS && ((heard && quietMs >= QUIET_END_MS) || (!heard && elapsed >= NOTHING_MS))) break
            }
        } finally {
            rec.stop()
            rec.release()
        }
        out.copyOf(n)
    }

    private fun peak(pcm: ShortArray): Double = (pcm.maxOfOrNull { kotlin.math.abs(it.toInt()) } ?: 0) / 32768.0

    private fun wav(pcm: ShortArray): ByteArray {
        val data = pcm.size * 2
        val b = ByteBuffer.allocate(44 + data).order(ByteOrder.LITTLE_ENDIAN)
        b.put("RIFF".toByteArray()).putInt(36 + data).put("WAVE".toByteArray())
        b.put("fmt ".toByteArray()).putInt(16).putShort(1).putShort(1).putInt(RATE).putInt(RATE * 2).putShort(2).putShort(16)
        b.put("data".toByteArray()).putInt(data)
        for (s in pcm) b.putShort(s)
        return b.array()
    }

    /** Shows Android's own consent sheet and passes the answer back. */
    class ConsentActivity : Activity() {
        override fun onCreate(savedInstanceState: Bundle?) {
            super.onCreate(savedInstanceState)
            if (savedInstanceState == null) {
                startActivityForResult(getSystemService(MediaProjectionManager::class.java).createScreenCaptureIntent(), 1)
            }
        }

        @Deprecated("Deprecated in Java")
        override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
            if (resultCode == RESULT_OK && data != null) {
                HoldService.started = CompletableDeferred()
                try {
                    startForegroundService(Intent(this, HoldService::class.java))
                } catch (e: Exception) {
                    HoldService.started.completeExceptionally(e)
                }
            }
            consentResult(resultCode, data)
            finish()
        }
    }

    /** Android requires a visible service while the OK is held. */
    class HoldService : Service() {
        override fun onBind(intent: Intent?): IBinder? = null

        override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
            val nm = getSystemService(NotificationManager::class.java)
            nm.createNotificationChannel(NotificationChannel(CHANNEL, "Listening to the phone", NotificationManager.IMPORTANCE_LOW))
            val n = Notification.Builder(this, CHANNEL)
                .setSmallIcon(R.drawable.ic_stat_pasiphae)
                .setContentTitle("Pasiphae can hear what's playing")
                .setContentText("Only when you ask. Stops by itself after 10 minutes unused.")
                .setOngoing(true)
                .build()
            try {
                startForeground(ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION)
                started.complete(Unit)
            } catch (e: Exception) {
                started.completeExceptionally(e)
                stopSelf()
            }
            return START_NOT_STICKY
        }

        override fun onDestroy() {
            ScreenAudio.stop()
            super.onDestroy()
        }

        companion object {
            private const val CHANNEL = "listen"
            private const val ID = 4207
            @Volatile var started = CompletableDeferred<Unit>()
            fun stop(ctx: Context) = ctx.stopService(Intent(ctx, HoldService::class.java))
        }
    }
}
