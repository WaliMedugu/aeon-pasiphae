package com.blueparticlestudios.pasiphae.core.wake

import android.Manifest
import android.annotation.SuppressLint
import android.app.KeyguardManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.BatteryManager
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.os.SystemClock
import android.os.VibrationEffect
import android.os.Vibrator
import android.util.Log
import com.blueparticlestudios.pasiphae.AssistActivity
import com.blueparticlestudios.pasiphae.MainActivity
import com.blueparticlestudios.pasiphae.R
import com.k2fsa.sherpa.onnx.FeatureConfig
import com.k2fsa.sherpa.onnx.KeywordSpotter
import com.k2fsa.sherpa.onnx.KeywordSpotterConfig
import com.k2fsa.sherpa.onnx.OnlineModelConfig
import com.k2fsa.sherpa.onnx.OnlineStream
import com.k2fsa.sherpa.onnx.OnlineTransducerModelConfig
import java.io.File
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.sqrt

/**
 * "Hey Pasiphae": an on-device keyword spotter (sherpa-onnx, ~5 MB model).
 * Nothing leaves the phone.
 *
 * Battery, in three layers:
 *  1. The mic is only open where it's nearly free (see micAllowed): on the
 *     charger, or while the phone is unlocked and in use. Never with the
 *     screen off on battery, in Battery Saver or under 20%, during a call, or
 *     while Pasiphae's own windows are open. Otherwise it holds nothing and
 *     the thread sleeps.
 *  2. A speech gate: each 100 ms of sound costs one loudness sum. The neural
 *     model only runs when the level rises clearly above the room's own noise,
 *     so in a quiet room it is idle almost all the time.
 *  3. A 0.8 s pre-roll ring keeps the start of "Hey…" so gating loses nothing.
 */
class WakeWordService : Service() {
    @Volatile private var stopping = false
    private var worker: Thread? = null
    private val nudge = Object()

    // Kept current by broadcasts instead of asking the system 10× a second.
    @Volatile private var screenOn = true
    @Volatile private var charging = false
    @Volatile private var unlocked = false
    @Volatile private var powerSave = false
    // Android hands us digital silence while another app has the mic (a voice
    // note, a call app) or if the listener restarted while Pasiphae was closed.
    @Volatile private var silencedUntil = 0L
    @Volatile private var silencedStreak = 0
    @Volatile private var paused = false // silenced for a long while: say so
    private var lastReason: String? = "starting"

    private val watcher = object : BroadcastReceiver() {
        override fun onReceive(c: Context, i: Intent) {
            when (i.action) {
                Intent.ACTION_SCREEN_ON -> {
                    screenOn = true
                    unlocked = !getSystemService(KeyguardManager::class.java).isKeyguardLocked
                }
                Intent.ACTION_SCREEN_OFF -> { screenOn = false; unlocked = false }
                Intent.ACTION_USER_PRESENT -> unlocked = true
                Intent.ACTION_POWER_CONNECTED -> charging = true
                Intent.ACTION_POWER_DISCONNECTED -> charging = false
                PowerManager.ACTION_POWER_SAVE_MODE_CHANGED -> powerSave = getSystemService(PowerManager::class.java).isPowerSaveMode
            }
            wakeUp()
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        // Android refuses a microphone service started while Pasiphae isn't on
        // screen (after a reboot, or when it restarts us). That isn't a fault:
        // step aside and let the next time Pasiphae is opened start the listener.
        try {
            val n = notification()
            if (Build.VERSION.SDK_INT >= 30) startForeground(ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE)
            else startForeground(ID, n)
        } catch (e: Exception) {
            Log.w(TAG, "wake word: can't start in the background (${e.message}); waiting for Pasiphae to be opened")
            stopSelf()
            return
        }
        // Crash-loop guard: three starts within a minute means something's wrong
        // on this phone; switch "Hey Pasiphae" off rather than keep failing.
        val prefs = getSharedPreferences("pasiphae_wake", MODE_PRIVATE)
        val now = System.currentTimeMillis()
        val starts = (prefs.getString("starts", "") ?: "").split(',').mapNotNull { it.toLongOrNull() }.filter { now - it < 60_000 } + now
        prefs.edit().putString("starts", starts.joinToString(",")).commit()
        running = true
        stopping = false
        if (starts.size >= 3) {
            Log.e(TAG, "wake word keeps failing; turning it off")
            getSharedPreferences("pasiphae", MODE_PRIVATE).edit().putBoolean("wake_word", false).commit()
            stopSelf()
            return
        }
        screenOn = getSystemService(PowerManager::class.java).isInteractive
        charging = getSystemService(BatteryManager::class.java).isCharging
        powerSave = getSystemService(PowerManager::class.java).isPowerSaveMode
        unlocked = screenOn && !getSystemService(KeyguardManager::class.java).isKeyguardLocked
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_ON); addAction(Intent.ACTION_SCREEN_OFF)
            addAction(Intent.ACTION_USER_PRESENT)
            addAction(Intent.ACTION_POWER_CONNECTED); addAction(Intent.ACTION_POWER_DISCONNECTED)
            addAction(PowerManager.ACTION_POWER_SAVE_MODE_CHANGED)
        }
        if (Build.VERSION.SDK_INT >= 33) registerReceiver(watcher, filter, RECEIVER_NOT_EXPORTED) else registerReceiver(watcher, filter)
        worker = Thread(::loop, "hey-pasiphae").apply { priority = Thread.NORM_PRIORITY - 1; start() }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_UI_OPEN -> uiOpen = true
            // Opening Pasiphae also gives the listener its mic back if Android
            // had silenced it (a listener restarted in the background can't hear).
            ACTION_UI_CLOSED -> { uiOpen = false; silencedUntil = 0L; silencedStreak = 0 }
            ACTION_OFF -> {
                getSharedPreferences("pasiphae", MODE_PRIVATE).edit().putBoolean("wake_word", false).apply()
                stopSelf()
            }
        }
        wakeUp()
        return START_STICKY
    }

    override fun onDestroy() {
        stopping = true
        running = false
        try { unregisterReceiver(watcher) } catch (_: Exception) {}
        worker?.interrupt()
        super.onDestroy()
    }

    private fun wakeUp() = synchronized(nudge) { nudge.notifyAll() }

    private fun spotter() = KeywordSpotter(
        assets,
        KeywordSpotterConfig(
            featConfig = FeatureConfig(sampleRate = RATE, featureDim = 80),
            modelConfig = OnlineModelConfig(
                transducer = OnlineTransducerModelConfig(
                    encoder = "kws/encoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx",
                    decoder = "kws/decoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx",
                    joiner = "kws/joiner-epoch-12-avg-2-chunk-16-left-64.int8.onnx",
                ),
                tokens = "kws/tokens.txt",
                modelType = "zipformer2",
                numThreads = 1,
            ),
            keywordsFile = "kws/keywords.txt",
            keywordsScore = 1.5f,
            keywordsThreshold = 0.25f,
            numTrailingBlanks = 1,
        ),
    )

    @SuppressLint("MissingPermission")
    private fun loop() {
        val kws = try { spotter() } catch (e: Throwable) {
            Log.e(TAG, "keyword spotter failed to load", e)
            stopSelf()
            return
        }
        var rec: AudioRecord? = null
        var stream: OnlineStream? = null
        val chunk = ShortArray(RATE / 10) // 100 ms
        val gate = SpeechGate()
        val preroll = ArrayDeque<FloatArray>()
        val stats = Stats()
        val capture = Capture()
        var hang = 0
        var burstPeak = 0f
        var loudRun = 0
        var burstChunks = 0 // how long the model has been on for this burst
        var silentChunks = 0
        var sinceCheck = 0

        fun closeMic() {
            rec?.let { try { it.stop() } catch (_: Exception) {}; it.release() }
            rec = null
            stream?.release(); stream = null
            preroll.clear()
        }

        try {
            while (!stopping) {
                // Re-check calls/our own windows once a second; screen and power
                // arrive by broadcast.
                if (rec == null || ++sinceCheck >= 10) {
                    sinceCheck = 0
                    if (!shouldListen()) {
                        closeMic()
                        synchronized(nudge) { nudge.wait(if (screenOn || charging) 1_000 else 60_000) }
                        continue
                    }
                }
                if (rec == null) {
                    if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) { Thread.sleep(2000); continue }
                    val min = AudioRecord.getMinBufferSize(RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
                    val r = AudioRecord(MediaRecorder.AudioSource.VOICE_RECOGNITION, RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT, maxOf(min, chunk.size * 4))
                    if (r.state != AudioRecord.STATE_INITIALIZED) { r.release(); Thread.sleep(2000); continue }
                    r.startRecording()
                    rec = r
                    silentChunks = 0
                }
                val n = rec!!.read(chunk, 0, chunk.size)
                if (n <= 0) { Thread.sleep(50); continue }

                // Exact digital silence for 3 s = Android is withholding the mic.
                // Back off (15 s, 30 s … 5 min) instead of "listening" to nothing,
                // and after three tries say so in the notification.
                var allZero = true
                for (i in 0 until n) if (chunk[i].toInt() != 0) { allZero = false; break }
                silentChunks = if (allZero) silentChunks + 1 else 0
                if (silentChunks >= 30) {
                    silencedStreak++
                    closeMic()
                    if (silencedStreak >= 3) {
                        // Still withheld after ~2 min: stop poking the mic (the
                        // privacy dot would keep flashing) until Pasiphae is opened.
                        Log.w(TAG, "wake: mic withheld by Android; paused until Pasiphae is opened")
                        silencedUntil = Long.MAX_VALUE
                        if (!paused) { paused = true; refreshNotification() }
                    } else {
                        val backoff = 15_000L shl (silencedStreak - 1) // 15 s, then 30 s
                        silencedUntil = SystemClock.elapsedRealtime() + backoff
                        Log.w(TAG, "wake: mic withheld by Android; retrying in ${backoff / 1000}s")
                    }
                    continue
                }
                if (!allZero) {
                    silencedStreak = 0
                    if (paused) { paused = false; refreshNotification() }
                }

                val frame = FloatArray(n) { chunk[it] / 32768f }
                val loud = gate.hear(frame)
                loudRun = if (loud) loudRun + 1 else 0
                stats.add(gate, stream != null)
                capture.refresh()

                var s = stream
                if (s == null) {
                    preroll.addLast(frame)
                    while (preroll.size > PREROLL_CHUNKS) preroll.removeFirst()
                    // A tap on the glass or a knock fits inside one 100 ms chunk;
                    // a voice lasts longer. Two loud chunks in a row = talking.
                    if (loudRun < 2) { stats.maybeLog(); continue }
                    // Someone's talking: wake the model with the last 0.8 s too.
                    s = kws.createStream()
                    burstPeak = preroll.maxOf { rms(it) }
                    val g = gain(burstPeak)
                    for (f in preroll) s.acceptWaveform(scaled(f, g), RATE)
                    capture.begin(preroll)
                    preroll.clear()
                    stream = s
                    hang = HANG_CHUNKS
                    burstChunks = 0
                    stats.segments++
                } else {
                    burstChunks++
                    preroll.addLast(frame) // kept in case this burst is restarted
                    while (preroll.size > PREROLL_CHUNKS) preroll.removeFirst()
                    if (gate.level > burstPeak) burstPeak = gate.level
                    s.acceptWaveform(scaled(frame, gain(burstPeak)), RATE)
                    capture.add(frame)
                    hang = if (loud) HANG_CHUNKS else hang - 1
                }
                while (kws.isReady(s)) kws.decode(s)
                val heard = kws.getResult(s).keyword
                if (heard.isNotBlank()) {
                    Log.i(TAG, "wake: heard \"$heard\" (level ${db(gate.level)} dB, floor ${db(gate.floor)} dB)")
                    stats.hits++
                    capture.save("hit")
                    // A fresh stream next time, never reset(): reset left the
                    // encoder misaligned and crashed the engine.
                    closeMic() // hand the mic to the glass bar
                    wake()
                    Thread.sleep(2500)
                    continue
                }
                // Long nonstop sound (a conversation, a TV): start the model afresh
                // every few seconds, replaying the last 0.8 s so nothing is lost.
                // A fresh start re-levels the volume, so one loud noise early on
                // can't leave your voice too quiet to score for the rest of it.
                val tooLong = burstChunks >= MAX_BURST_CHUNKS
                if (hang <= 0) preroll.clear()
                if (hang <= 0 || tooLong) {
                    s.release(); stream = null
                    capture.save("miss")
                }
                stats.maybeLog()
            }
        } catch (_: InterruptedException) {
        } catch (e: Throwable) {
            Log.e(TAG, "listening stopped", e)
        } finally {
            closeMic()
            kws.release()
        }
    }

    /** Screen on or charging; not in a call; Pasiphae's own windows closed; mic not withheld. */
    private fun shouldListen(): Boolean {
        val why = restReason()
        if (why != lastReason) {
            lastReason = why
            Log.i(TAG, if (why == null) "wake: listening" else "wake: resting ($why)")
        }
        return why == null
    }

    /** Why the mic is closed right now, or null if it should be open. */
    private fun restReason(): String? {
        if (uiOpen) return "Pasiphae is open"
        if (SystemClock.elapsedRealtime() < silencedUntil) return "Android is withholding the mic"
        val state = MicState(
            screenOn = screenOn,
            unlocked = unlocked,
            charging = charging,
            powerSave = powerSave,
            batteryPct = getSystemService(BatteryManager::class.java).getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY),
        )
        if (!micAllowed(state)) return "battery rule: $state"
        val am = getSystemService(AudioManager::class.java)
        val mode = am.mode
        if (mode == AudioManager.MODE_IN_CALL || mode == AudioManager.MODE_IN_COMMUNICATION || mode == AudioManager.MODE_RINGTONE) return "call (audio mode $mode)"
        // Video or music out of the phone's own speaker: the mic hears it with no
        // echo cancelling, so the model would run nonstop (~14% of a core) and
        // still struggle to pick your voice out. Rest until it stops; with
        // earbuds or headphones the mic stays clear, so keep listening.
        if (am.isMusicActive && !headphones(am)) return "media playing on the speaker"
        return null
    }

    /** Everything the mic rule may look at. Re-read once a second while listening. */
    private data class MicState(
        val screenOn: Boolean,
        val unlocked: Boolean, // screen on and past the lock screen
        val charging: Boolean,
        val powerSave: Boolean, // Android's Battery Saver is on
        val batteryPct: Int, // 0..100
    )

    /**
     * The battery rule: may the microphone be open right now? False closes the
     * mic completely (no privacy dot, no audio pipeline, thread asleep).
     */
    private fun micAllowed(s: MicState): Boolean {
        // Plugged in costs no battery: listen always, even locked with the screen
        // off (a wake then lights the screen and asks for the unlock).
        if (s.charging) return true
        // On battery, only while the phone is awake and in use anyway: there an
        // open mic adds little. With the screen off it would stop the phone
        // sleeping, so the mic is closed (the power button still opens Pasiphae).
        if (!s.unlocked) return false
        return !s.powerSave && s.batteryPct >= LOW_BATTERY_PCT
    }

    private fun headphones(am: AudioManager) = am.getDevices(AudioManager.GET_DEVICES_OUTPUTS).any {
        it.type in HEADPHONE_TYPES
    }

    private fun wake() {
        try {
            getSystemService(Vibrator::class.java)?.vibrate(VibrationEffect.createPredefined(VibrationEffect.EFFECT_TICK))
        } catch (_: Exception) {}
        // Locked (heard on the charger): light the screen and ask for the unlock
        // first; the bar opens once you're in. It never listens behind the lock.
        val locked = getSystemService(KeyguardManager::class.java).isKeyguardLocked
        val target = if (locked) WakeUnlockActivity::class.java else AssistActivity::class.java
        startActivity(Intent(this, target).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT))
    }

    /**
     * "Is someone talking?" for the price of one sum per 100 ms. The noise floor
     * follows the room: it drops quickly to quieter levels and rises slowly
     * (about 30 s) toward louder ones, so a fan or a TV becomes the new normal
     * but a voice still stands out above it.
     */
    private class SpeechGate {
        var level = 0f
        var floor = 0.002f
        fun hear(frame: FloatArray): Boolean {
            var sum = 0.0
            for (x in frame) sum += (x * x).toDouble()
            level = sqrt(sum / frame.size).toFloat()
            floor = if (level < floor) floor * 0.8f + level * 0.2f else floor * 0.997f + level * 0.003f
            floor = floor.coerceIn(0.0002f, 0.05f)
            return level > max(floor * RATIO, MIN_LEVEL)
        }
    }

    /** One log line every 30 s, so "it never triggers" can be told apart from "it can't hear". */
    private class Stats {
        var segments = 0
        var hits = 0
        private var chunks = 0
        private var open = 0
        private var peak = 0f
        private var since = SystemClock.elapsedRealtime()
        private var lastFloor = 0f
        fun add(g: SpeechGate, modelOn: Boolean) {
            chunks++
            if (modelOn) open++
            if (g.level > peak) peak = g.level
            lastFloor = g.floor
        }
        fun maybeLog() {
            val now = SystemClock.elapsedRealtime()
            if (now - since < 30_000 || chunks == 0) return
            Log.i(TAG, "wake: floor ${db(lastFloor)} dB, peak ${db(peak)} dB, model on ${open * 100 / chunks}% of the time, $segments speech bursts, $hits wakes")
            chunks = 0; open = 0; peak = 0f; segments = 0; hits = 0; since = now
        }
    }

    /**
     * For tuning only: while a file named "on" exists in
     * Android/data/<app>/files/wake_debug, each speech burst is saved there as a
     * WAV (last 20 kept). Nothing is saved otherwise; nothing is uploaded.
     */
    private inner class Capture {
        private val dir: File? by lazy { getExternalFilesDir("wake_debug") }
        private var on = false
        private var checkedAt = 0L
        private val buf = ArrayList<FloatArray>()

        fun refresh() {
            val now = SystemClock.elapsedRealtime()
            if (now - checkedAt < 5_000) return
            checkedAt = now
            on = dir?.let { File(it, "on").exists() } == true
            if (!on) buf.clear()
        }

        fun begin(pre: Collection<FloatArray>) { buf.clear(); if (on) buf.addAll(pre) }
        fun add(f: FloatArray) { if (on && buf.size < 80) buf.add(f) }

        fun save(tag: String) {
            val d = dir
            if (!on || d == null || buf.isEmpty()) { buf.clear(); return }
            try {
                val total = buf.sumOf { it.size }
                val bb = ByteBuffer.allocate(44 + total * 2).order(ByteOrder.LITTLE_ENDIAN)
                bb.put("RIFF".toByteArray()).putInt(36 + total * 2).put("WAVE".toByteArray())
                bb.put("fmt ".toByteArray()).putInt(16).putShort(1).putShort(1).putInt(RATE).putInt(RATE * 2).putShort(2).putShort(16)
                bb.put("data".toByteArray()).putInt(total * 2)
                for (f in buf) for (x in f) bb.putShort((x * 32767f).toInt().coerceIn(-32768, 32767).toShort())
                FileOutputStream(File(d, "${System.currentTimeMillis()}_$tag.wav")).use { it.write(bb.array()) }
                d.listFiles { f -> f.name.endsWith(".wav") }?.sortedBy { it.name }?.dropLast(20)?.forEach { it.delete() }
            } catch (e: Exception) {
                Log.w(TAG, "wake: capture failed: ${e.message}")
            }
            buf.clear()
        }
    }

    private fun refreshNotification() {
        try { getSystemService(NotificationManager::class.java).notify(ID, notification()) } catch (_: Exception) {}
    }

    private fun notification(): Notification {
        val nm = getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(
            NotificationChannel(CHANNEL, "“Hey Pasiphae”", NotificationManager.IMPORTANCE_MIN).apply {
                description = "Shown while Pasiphae listens for its name (on this phone only)."
            },
        )
        val open = PendingIntent.getActivity(this, 5, Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK), PendingIntent.FLAG_IMMUTABLE)
        val off = PendingIntent.getService(this, 6, Intent(this, WakeWordService::class.java).setAction(ACTION_OFF), PendingIntent.FLAG_IMMUTABLE)
        return Notification.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_pasiphae)
            .setContentTitle(if (paused) "“Hey Pasiphae” is paused" else "Listening for “Hey Pasiphae”")
            .setContentText(if (paused) "Android paused the mic. Tap to open Pasiphae and resume." else "Only on this phone. Rests with the screen off unless charging.")
            .setOngoing(true)
            .setContentIntent(open)
            .addAction(Notification.Action.Builder(android.graphics.drawable.Icon.createWithResource(this, R.drawable.ic_stat_pasiphae), "Turn off", off).build())
            .build()
    }

    companion object {
        private const val TAG = "Pasiphae"
        private const val ID = 41
        private const val CHANNEL = "wake"
        private const val RATE = 16000
        private const val LOW_BATTERY_PCT = 20
        private const val PREROLL_CHUNKS = 8 // 0.8 s kept from before the sound began
        private const val HANG_CHUNKS = 8 // keep the model on 0.8 s after the sound stops
        private const val MAX_BURST_CHUNKS = 40 // 4 s of nonstop sound: restart the model fresh
        private const val RATIO = 2.2f // ~7 dB above the room counts as "someone's talking"
        private const val MIN_LEVEL = 0.0015f // about -56 dBFS; below this it's silence
        private val HEADPHONE_TYPES = setOf(
            android.media.AudioDeviceInfo.TYPE_WIRED_HEADSET, android.media.AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
            android.media.AudioDeviceInfo.TYPE_BLUETOOTH_A2DP, android.media.AudioDeviceInfo.TYPE_BLUETOOTH_SCO,
            android.media.AudioDeviceInfo.TYPE_USB_HEADSET, android.media.AudioDeviceInfo.TYPE_HEARING_AID,
            android.media.AudioDeviceInfo.TYPE_BLE_HEADSET, android.media.AudioDeviceInfo.TYPE_BLE_SPEAKER,
        )
        private const val TARGET_LEVEL = 0.1f // -20 dBFS: where the model scores best
        private const val MAX_GAIN = 30f
        private const val ACTION_OFF = "com.blueparticlestudios.pasiphae.WAKE_OFF"
        private const val ACTION_UI_OPEN = "com.blueparticlestudios.pasiphae.UI_OPEN"
        private const val ACTION_UI_CLOSED = "com.blueparticlestudios.pasiphae.UI_CLOSED"

        private fun db(x: Float) = if (x <= 0f) -120 else (20 * log10(x)).toInt()

        private fun rms(f: FloatArray): Float {
            var sum = 0.0
            for (x in f) sum += (x * x).toDouble()
            return sqrt(sum / f.size).toFloat()
        }

        /**
         * The model was trained on podcast-loud speech; a phone across the desk
         * hears you 20–30 dB quieter, and quiet input scores below threshold.
         * Bring each burst up toward podcast level, judged by its loudest
         * 100 ms so far (so the gain only ever comes down within a burst).
         */
        private fun gain(peak: Float) = if (peak <= 0f) 1f else (TARGET_LEVEL / peak).coerceIn(1f, MAX_GAIN)

        private fun scaled(f: FloatArray, g: Float) = if (g == 1f) f else FloatArray(f.size) { f[it] * g }

        /**
         * Master switch. False shelves "Hey Pasiphae": nothing starts the listener
         * (hide the row in settings_screen.dart too).
         */
        const val ENABLED = true

        @Volatile var running = false

        /** Pasiphae's own window is in front (it listens itself). */
        @Volatile var uiOpen = false

        /** Turns the listener off for good if the feature is shelved. */
        fun shelveIfDisabled(ctx: Context) {
            if (ENABLED) return
            val prefs = ctx.getSharedPreferences("pasiphae", Context.MODE_PRIVATE)
            if (prefs.getBoolean("wake_word", false)) prefs.edit().putBoolean("wake_word", false).apply()
            stop(ctx)
        }

        fun start(ctx: Context) {
            if (!ENABLED) return
            try { ctx.startForegroundService(Intent(ctx, WakeWordService::class.java)) } catch (e: Exception) { Log.w(TAG, "wake word: ${e.message}") }
        }

        fun stop(ctx: Context) = ctx.stopService(Intent(ctx, WakeWordService::class.java))

        /**
         * The listener runs in its own process (a native crash there can't take
         * Pasiphae down), so the app tells it by intent when its windows open/close.
         */
        fun uiOpen(ctx: Context, open: Boolean) {
            try {
                ctx.startForegroundService(Intent(ctx, WakeWordService::class.java).setAction(if (open) ACTION_UI_OPEN else ACTION_UI_CLOSED))
            } catch (e: Exception) {
                Log.w(TAG, "wake word: ${e.message}")
            }
        }
    }
}
