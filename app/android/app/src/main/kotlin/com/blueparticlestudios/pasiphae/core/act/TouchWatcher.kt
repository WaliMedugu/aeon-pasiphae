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
 * Notices when you touch the screen while Pasiphae is acting, so it stops
 * instead of fighting you for the phone. A 1×1 invisible overlay with
 * FLAG_WATCH_OUTSIDE_TOUCH gets told about every touch elsewhere. Pasiphae's own
 * gestures are ignored by timing, and so are approval prompts.
 */
object TouchWatcher {
    private val main = Handler(Looper.getMainLooper())
    private var view: View? = null

    @Volatile private var ignoreUntil = 0L

    /** You touched the screen since [start]. */
    @Volatile var touched = false
        private set

    /** Pasiphae is about to inject a gesture lasting [ms]: that touch isn't you. */
    fun injecting(ms: Long) {
        ignoreUntil = maxOf(ignoreUntil, SystemClock.uptimeMillis() + ms + 300)
    }

    /** A moment of grace (after an approval, after showing UI). */
    fun grace(ms: Long) = injecting(ms)

    @SuppressLint("ClickableViewAccessibility")
    fun start(svc: PasiphaeService) {
        touched = false
        ignoreUntil = SystemClock.uptimeMillis() + 400
        main.post {
            if (view != null) return@post
            val v = View(svc)
            v.setOnTouchListener { _, e ->
                if (e.actionMasked == MotionEvent.ACTION_OUTSIDE &&
                    SystemClock.uptimeMillis() > ignoreUntil &&
                    Core.approvals.list().isEmpty()
                ) {
                    touched = true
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
