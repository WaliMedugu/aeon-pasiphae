package com.blueparticlestudios.pasiphae.core

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.AccessibilityServiceInfo
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.KeyEvent
import android.view.accessibility.AccessibilityEvent
import com.blueparticlestudios.pasiphae.core.act.Executor
import com.blueparticlestudios.pasiphae.core.act.SettleDetector
import com.blueparticlestudios.pasiphae.core.link.DevLink
import com.blueparticlestudios.pasiphae.core.link.Dispatcher
import com.blueparticlestudios.pasiphae.core.link.RelayLink
import com.blueparticlestudios.pasiphae.core.notify.StatusNotifier
import com.blueparticlestudios.pasiphae.core.screen.ScreenReader

/**
 * Pasiphae's eyes and hands. Android binds and keeps this alive on its own,
 * independent of the Flutter UI. Nothing in `core` may depend on Flutter.
 */
class PasiphaeService : AccessibilityService() {

    val settle = SettleDetector()
    lateinit var reader: ScreenReader
        private set
    lateinit var executor: Executor
        private set
    private lateinit var dispatcher: Dispatcher
    private var devLink: DevLink? = null
    private var status: StatusNotifier? = null
    private val main = Handler(Looper.getMainLooper())

    /** Class name of the last activity-like window, used as a screen hint ("HomeActivity"). */
    @Volatile var foregroundClass: String? = null
        private set
    @Volatile var foregroundClassPkg: String? = null
        private set

    val devLinkRunning: Boolean get() = devLink?.running == true

    override fun onServiceConnected() {
        super.onServiceConnected()
        Core.init(this)
        // After an update or a reboot, bring "Hey Pasiphae" back without waiting
        // for the app to be opened. If Android withholds the mic from a listener
        // started this way, it notices the silence and asks for one tap.
        com.blueparticlestudios.pasiphae.core.wake.WakeWordService.shelveIfDisabled(this)
        if (getSharedPreferences("pasiphae", MODE_PRIVATE).getBoolean("wake_word", false) &&
            !com.blueparticlestudios.pasiphae.core.wake.WakeWordService.running
        ) {
            com.blueparticlestudios.pasiphae.core.wake.WakeWordService.start(this)
        }
        serviceInfo = serviceInfo.apply {
            flags = flags or AccessibilityServiceInfo.FLAG_REQUEST_FILTER_KEY_EVENTS
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                // Lets TextInput type through the real input-method path when set-text is ignored.
                flags = flags or AccessibilityServiceInfo.FLAG_INPUT_METHOD_EDITOR
            }
        }
        reader = ScreenReader(this)
        executor = Executor(this)
        dispatcher = Dispatcher(this)
        if (Core.config.devLinkEnabled) devLink = DevLink(dispatcher).also { it.start() }
        Core.link = RelayLink(this, dispatcher).also { it.start() }
        // Warm the power-button bar a moment after start-up (not during it).
        android.os.Handler(mainLooper).postDelayed({ com.blueparticlestudios.pasiphae.SheetEngine.warm(this) }, 4_000)
        status = StatusNotifier(this)
        Core.onPausedChanged = { refreshStatus() }
        instance = this
        refreshStatus()
        Log.i(TAG, "connected · sdk ${Build.VERSION.SDK_INT}")
    }

    /** Keeps the status notification in step with the relay connection. */
    private val statusTick = object : Runnable {
        override fun run() {
            refreshStatus()
            main.postDelayed(this, 15_000)
        }
    }

    fun refreshStatus() {
        val link = Core.link
        val detail = when (link?.state) {
            RelayLink.State.ONLINE -> "Connected · Claude can use your phone"
            RelayLink.State.CONNECTING -> "Connecting to your relay…"
            RelayLink.State.UNPAIRED, null -> "Not paired with a relay yet" + if (devLinkRunning) " · USB control on" else ""
            RelayLink.State.OFFLINE -> "Reconnecting… ${link.lastError ?: ""}".trim()
        }
        status?.update(detail)
        main.removeCallbacks(statusTick)
        main.postDelayed(statusTick, 15_000)
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent) {
        val pkg = event.packageName?.toString() ?: return
        if (pkg == packageName) return
        // The app under Pasiphae's glass moved or changed: refresh what the glass shows.
        when (event.eventType) {
            AccessibilityEvent.TYPE_VIEW_SCROLLED,
            AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED,
            AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED -> com.blueparticlestudios.pasiphae.core.act.LiquidGlass.poke()
        }
        if (event.eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) {
            val cls = event.className?.toString()
            // Widgets and dialogs also fire this; only app-owned classes look like screens.
            if (cls != null && !cls.startsWith("android.") && !cls.startsWith("androidx.")) {
                foregroundClass = cls
                foregroundClassPkg = pkg
            }
        }
        settle.onEvent(event)
    }

    // ── physical kill switch: volume-down three times quickly pauses Pasiphae ──
    private val volumeDowns = ArrayDeque<Long>()

    override fun onKeyEvent(event: KeyEvent): Boolean {
        if (event.keyCode == KeyEvent.KEYCODE_VOLUME_DOWN) Log.d(TAG, "volume-down ${event.action} rep=${event.repeatCount}")
        if (event.keyCode == KeyEvent.KEYCODE_VOLUME_DOWN && event.action == KeyEvent.ACTION_DOWN && event.repeatCount == 0) {
            val t = event.eventTime
            volumeDowns.addLast(t)
            while (volumeDowns.isNotEmpty() && t - volumeDowns.first() > KILL_WINDOW_MS) volumeDowns.removeFirst()
            if (volumeDowns.size >= 3 && !Core.config.paused) {
                volumeDowns.clear()
                Core.setPaused(true)
                // And stop what's running right now (a touch mid-way, a wait), not just the next step.
                Core.halt()
                Log.i(TAG, "paused by volume-down ×3")
            }
        }
        return false // never swallow keys: volume still works normally
    }

    override fun onInterrupt() = Unit

    override fun onDestroy() {
        instance = null
        main.removeCallbacksAndMessages(null)
        Core.onPausedChanged = null
        Core.link?.shutdown()
        Core.link = null
        devLink?.stop()
        devLink = null
        if (::executor.isInitialized) executor.overlay.destroy()
        status?.clear()
        super.onDestroy()
    }

    companion object {
        const val TAG = "Pasiphae"
        const val KILL_WINDOW_MS = 1500L

        /** Set while Android has the service bound (Accessibility switched on). */
        @Volatile var instance: PasiphaeService? = null
            private set
    }
}
