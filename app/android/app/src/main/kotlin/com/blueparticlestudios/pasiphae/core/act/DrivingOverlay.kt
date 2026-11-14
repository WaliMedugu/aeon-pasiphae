package com.blueparticlestudios.pasiphae.core.act

import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.drawable.GradientDrawable
import android.os.Handler
import android.os.Looper
import android.view.View
import android.view.WindowManager
import com.blueparticlestudios.pasiphae.core.PasiphaeService

/**
 * A glowing border around the screen while Claude is acting, so you always
 * know when your phone is being driven. It ignores touches (they pass through
 * to the app), and it's an accessibility overlay, so it needs no extra permission.
 */
class DrivingOverlay(private val svc: PasiphaeService) {
    private val main = Handler(Looper.getMainLooper())
    private var view: View? = null
    private val hide = Runnable { remove() }

    fun show() = main.post {
        main.removeCallbacks(hide)
        if (view != null) return@post
        val stroke = (4 * svc.resources.displayMetrics.density).toInt()
        val v = View(svc).apply {
            background = GradientDrawable().apply {
                setColor(Color.TRANSPARENT)
                setStroke(stroke, Color.parseColor("#B37C5CFF"))
                cornerRadius = 36 * svc.resources.displayMetrics.density
            }
        }
        val lp = WindowManager.LayoutParams(
            WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
                WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
                WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
            PixelFormat.TRANSLUCENT,
        )
        try {
            svc.getSystemService(WindowManager::class.java).addView(v, lp)
            view = v
        } catch (e: Exception) {
            // Overlay refused (rare): acting still works, just without the border.
        }
    }

    /** Keep the border briefly after the last step so a fast batch is still noticeable. */
    fun hideSoon() = main.postDelayed(hide, LINGER_MS)

    private fun remove() {
        view?.let { v -> try { svc.getSystemService(WindowManager::class.java).removeView(v) } catch (_: Exception) {} }
        view = null
    }

    fun destroy() = main.post { main.removeCallbacks(hide); remove() }

    companion object {
        const val LINGER_MS = 1500L
    }
}
