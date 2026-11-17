package com.blueparticlestudios.pasiphae.core.act

import android.annotation.SuppressLint
import android.graphics.PixelFormat
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager
import com.blueparticlestudios.pasiphae.core.Core
import com.blueparticlestudios.pasiphae.core.PasiphaeService

/**
 * Notices when you touch the screen while Pasiphae is acting, so it can ask
 * you to hold on, wait for your hands to leave the screen, and carry on. A 1×1 invisible overlay with
 * FLAG_WATCH_OUTSIDE_TOUCH gets told about every touch elsewhere. Pasiphae's own
 * gestures are ignored by timing, and so are approval prompts.
 */
object TouchWatcher {
    private val main = Handler(Looper.getMainLooper())
    private var view: View? = null

    @Volatile private var ignoreUntil = 0L

    /** You touched the screen since [start] (or since the last [holdOn]). */
    @Volatile var touched = false
        private set

    @Volatile private var lastTouch = 0L
    private var told = false

    /**
     * Ask you to hold on (once per task), then wait until nobody has touched the
     * screen for [quietMs] (at most [maxMs]) before Pasiphae carries on.
     */
    suspend fun holdOn(svc: PasiphaeService, quietMs: Long = 1500, maxMs: Long = 15_000) {
        if (!told) {
            told = true
            main.post { android.widget.Toast.makeText(svc, "Hold on, Pasiphae is working…", android.widget.Toast.LENGTH_SHORT).show() }
        }
        val until = SystemClock.uptimeMillis() + maxMs
        while (SystemClock.uptimeMillis() < until && SystemClock.uptimeMillis() - lastTouch < quietMs) {
            kotlinx.coroutines.delay(100)
        }
        touched = false
        // Let the screen settle from whatever your touch did.
        kotlinx.coroutines.delay(300)
    }

    /** Pasiphae is about to inject a gesture lasting [ms]: that touch isn't you. */
    fun injecting(ms: Long) {
        ignoreUntil = maxOf(ignoreUntil, SystemClock.uptimeMillis() + ms + 300)
    }

    /** A moment of grace (after an approval, after showing UI). */
    fun grace(ms: Long) = injecting(ms)

    @SuppressLint("ClickableViewAccessibility")
    fun start(svc: PasiphaeService) {
        touched = false
        told = false
        ignoreUntil = SystemClock.uptimeMillis() + 400
        main.post {
            if (view != null) return@post
            val v = View(svc)
            v.setOnTouchListener { _, e ->
                // Touches on Pasiphae's own island (same app, so Android gives us
                // where they landed) aren't you using the phone.
                if (e.actionMasked == MotionEvent.ACTION_OUTSIDE &&
                    !AssistIsland.contains(e.rawX, e.rawY) &&
                    SystemClock.uptimeMillis() > ignoreUntil &&
                    Core.approvals.list().isEmpty()
                ) {
                    touched = true
                    lastTouch = SystemClock.uptimeMillis()
                }
                false
            }
            val lp = WindowManager.LayoutParams(
                1, 1,
                WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
                WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                    WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                    WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH,
                PixelFormat.TRANSPARENT,
            ).apply { gravity = Gravity.TOP or Gravity.START }
            try {
                svc.getSystemService(WindowManager::class.java).addView(v, lp)
                view = v
            } catch (_: Exception) {
            }
        }
    }

    fun stop() = main.post {
        val v = view ?: return@post
        view = null
        try { v.context.getSystemService(WindowManager::class.java).removeView(v) } catch (_: Exception) {}
    }
}
