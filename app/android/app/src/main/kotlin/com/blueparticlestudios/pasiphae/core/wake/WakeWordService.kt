package com.blueparticlestudios.pasiphae.core.wake

import android.Manifest
import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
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
import com.k2fsa.sherpa.onnx.OnlineTransducerModelConfig

/**
 * "Hey Pasiphae": an on-device keyword spotter (sherpa-onnx, ~5 MB model) that
 * listens in 100 ms chunks and opens the glass bar when it hears the phrase.
 * Nothing leaves the phone. To save battery it only listens while the screen is
 * on or the phone is charging, never during a call, and not while Pasiphae's own
 * windows are open (they use the mic themselves).
 */
class WakeWordService : Service() {
    @Volatile private var stopping = false
    private var worker: Thread? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        // Crash-loop guard: three starts within a minute means something's wrong
        // on this phone; switch "Hey Pasiphae" off rather than keep failing.
        val prefs = getSharedPreferences("pasiphae_wake", MODE_PRIVATE)
        val now = System.currentTimeMillis()
        val starts = (prefs.getString("starts", "") ?: "").split(',').mapNotNull { it.toLongOrNull() }.filter { now - it < 60_000 } + now
        prefs.edit().putString("starts", starts.joinToString(",")).commit()
        val n = notification()
        if (Build.VERSION.SDK_INT >= 30) startForeground(ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE)
        else startForeground(ID, n)
        running = true
        stopping = false
        if (starts.size >= 3) {
            Log.e(TAG, "wake word keeps failing; turning it off")
            getSharedPreferences("pasiphae", MODE_PRIVATE).edit().putBoolean("wake_word", false).commit()
            stopSelf()
            return
        }
        worker = Thread(::loop, "hey-pasiphae").apply { priority = Thread.NORM_PRIORITY - 1; start() }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_UI_OPEN -> uiOpen = true
            ACTION_UI_CLOSED -> uiOpen = false
        }
        if (intent?.action == ACTION_OFF) {
            getSharedPreferences("pasiphae", MODE_PRIVATE).edit().putBoolean("wake_word", false).apply()
            stopSelf()
        }
        return START_STICKY
    }

    override fun onDestroy() {
        stopping = true
        running = false
        worker?.interrupt()
        super.onDestroy()
    }

    @SuppressLint("MissingPermission")
    private fun loop() {
        val kws = try {
            KeywordSpotter(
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
                ),
            )
        } catch (e: Throwable) {
            Log.e(TAG, "keyword spotter failed to load", e)
            stopSelf()
            return
        }
        var stream = kws.createStream()
        var rec: AudioRecord? = null
        val chunk = ShortArray(RATE / 10) // 100 ms
        val samples = FloatArray(chunk.size)
        try {
            while (!stopping) {
                if (!shouldListen()) {
                    rec?.let { try { it.stop() } catch (_: Exception) {}; it.release() }
                    rec = null
                    Thread.sleep(800)
                    continue
                }
                if (rec == null) {
                    if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) { Thread.sleep(2000); continue }
                    val min = AudioRecord.getMinBufferSize(RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
                    rec = AudioRecord(MediaRecorder.AudioSource.VOICE_RECOGNITION, RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT, maxOf(min, chunk.size * 4))
                    if (rec.state != AudioRecord.STATE_INITIALIZED) { rec.release(); rec = null; Thread.sleep(2000); continue }
                    rec.startRecording()
                    stream.release()
                    stream = kws.createStream()
                }
                val n = rec.read(chunk, 0, chunk.size)
                if (n <= 0) { Thread.sleep(50); continue }
                for (i in 0 until n) samples[i] = chunk[i] / 32768f
                stream.acceptWaveform(if (n == samples.size) samples else samples.copyOf(n), RATE)
                while (kws.isReady(stream)) kws.decode(stream)
                if (kws.getResult(stream).keyword.isNotBlank()) {
                    // A fresh stream, not reset(): reset left the encoder misaligned
                    // (17 frames for a 16-frame chunk) and crashed the engine.
                    stream.release()
                    stream = kws.createStream()
                    rec.stop(); rec.release(); rec = null // hand the mic to the glass bar
                    wake()
                    Thread.sleep(2500)
                }
            }
        } catch (_: InterruptedException) {
        } catch (e: Throwable) {
            Log.e(TAG, "listening stopped", e)
        } finally {
            rec?.let { try { it.stop() } catch (_: Exception) {}; it.release() }
            stream.release()
            kws.release()
        }
    }

    /** Screen on or charging; not in a call; Pasiphae's own windows closed. */
    private fun shouldListen(): Boolean {
        if (uiOpen) return false
        val am = getSystemService(AudioManager::class.java)
        if (am.mode == AudioManager.MODE_IN_CALL || am.mode == AudioManager.MODE_IN_COMMUNICATION || am.mode == AudioManager.MODE_RINGTONE) return false
        val interactive = getSystemService(PowerManager::class.java).isInteractive
        val charging = getSystemService(BatteryManager::class.java).isCharging
        return interactive || charging
    }

    private fun wake() {
        try {
            getSystemService(Vibrator::class.java)?.vibrate(VibrationEffect.createPredefined(VibrationEffect.EFFECT_TICK))
        } catch (_: Exception) {}
        startActivity(Intent(this, AssistActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT))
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
            .setContentTitle("Listening for “Hey Pasiphae”")
            .setContentText("Only on this phone. Pauses with the screen off unless charging.")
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
        private const val ACTION_OFF = "com.blueparticlestudios.pasiphae.WAKE_OFF"
        private const val ACTION_UI_OPEN = "com.blueparticlestudios.pasiphae.UI_OPEN"
        private const val ACTION_UI_CLOSED = "com.blueparticlestudios.pasiphae.UI_CLOSED"

        @Volatile var running = false

        /** Pasiphae's own window is in front (it listens itself). */
        @Volatile var uiOpen = false

        fun start(ctx: Context) {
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
