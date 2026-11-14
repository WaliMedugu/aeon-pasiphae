package com.blueparticlestudios.pasiphae.core.act

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PathMeasure
import android.graphics.PixelFormat
import android.graphics.RectF
import android.graphics.Shader
import android.graphics.SweepGradient
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.RoundedCorner
import android.view.View
import android.view.WindowManager
import android.view.animation.LinearInterpolator
import com.blueparticlestudios.pasiphae.core.PasiphaeService

/**
 * "Aura": a living light around the whole screen while Claude is acting, plus a
 * ripple wherever it taps. Edge to edge (over status bar, cutout and nav bar),
 * following the phone's real screen corners. Touches pass straight through.
 * Accessibility overlays need no extra permission.
 */
class DrivingOverlay(private val svc: PasiphaeService) {
    private val main = Handler(Looper.getMainLooper())
    private var view: AuraView? = null
    private val hide = Runnable { fadeOutAndRemove() }

    fun show() = main.post {
        main.removeCallbacks(hide)
        view?.let { it.fadeIn(); return@post }
        val wm = svc.getSystemService(WindowManager::class.java)
        val bounds = wm.maximumWindowMetrics.bounds
        val v = AuraView(svc, screenCornerRadius())
        val lp = WindowManager.LayoutParams(
            bounds.width(),
            bounds.height(),
            WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
                WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
                WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS or
                WindowManager.LayoutParams.FLAG_HARDWARE_ACCELERATED,
            PixelFormat.TRANSLUCENT,
        ).apply {
            // The reason the old border stopped short: by default Android keeps
            // overlays out of the status bar, nav bar and camera cutout.
            fitInsetsTypes = 0
            fitInsetsSides = 0
            layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
            x = 0
            y = 0
        }
        try {
            wm.addView(v, lp)
            view = v
            v.fadeIn()
        } catch (e: Exception) {
            // Overlay refused (rare): acting still works, just without the aura.
        }
    }

    /** A ring blooming where Claude touched, in screen pixels. */
    fun ripple(x: Float, y: Float) = main.post { view?.ripple(x, y) }

    /** Linger briefly after the last step so even a fast batch is noticeable. */
    fun hideSoon() = main.postDelayed(hide, LINGER_MS)

    private fun fadeOutAndRemove() {
        val v = view ?: return
        v.fadeOut {
            try { svc.getSystemService(WindowManager::class.java).removeView(v) } catch (_: Exception) {}
            if (view === v) view = null
        }
    }

    fun destroy() = main.post {
        main.removeCallbacks(hide)
        view?.let { v ->
            v.stop()
            try { svc.getSystemService(WindowManager::class.java).removeView(v) } catch (_: Exception) {}
        }
        view = null
    }

    /** The display's physical corner radius (Android 12+), else a typical modern value. */
    private fun screenCornerRadius(): Float {
        val fallback = 44f * svc.resources.displayMetrics.density
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return fallback
        return try {
            @Suppress("DEPRECATION")
            val display = svc.getSystemService(WindowManager::class.java).defaultDisplay
            display.getRoundedCorner(RoundedCorner.POSITION_TOP_LEFT)?.radius?.toFloat()?.takeIf { it > 0 } ?: fallback
        } catch (e: Exception) {
            fallback
        }
    }

    companion object {
        const val LINGER_MS = 1400L
    }
}

/**
 * Drawn entirely with the GPU: a slowly rotating violet→mint→gold sweep, a soft
 * glow built from stacked translucent strokes (no software blur), and a bright
 * comet of light travelling around the edge.
 */
private class AuraView(context: Context, private val corner: Float) : View(context) {
    private val d = context.resources.displayMetrics.density
    private val colors = intArrayOf(
        Color.parseColor("#9B8CFF"), // violet
        Color.parseColor("#5EF2C0"), // mint
        Color.parseColor("#FFD58A"), // gold
        Color.parseColor("#FF9BD5"), // rose
        Color.parseColor("#9B8CFF"),
    )
    private val edge = Path()
    private val measure = PathMeasure()
    private val comet = Path()
    private val sweepMatrix = Matrix()
    private var sweep: SweepGradient? = null

    private val glowWidths = floatArrayOf(22f, 14f, 8f).map { it * d }
    private val glowAlphas = intArrayOf(28, 46, 80)
    private val stroke = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE; strokeCap = Paint.Cap.ROUND }
    private val cometPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
        strokeWidth = 3.5f * d
    }
    private val ripplePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE }

    private var rotation = 0f
    private var cometPos = 0f
    private var master = 0f // 0..1 fade
    private class Ripple(val x: Float, val y: Float, val born: Long)
    private val ripples = ArrayList<Ripple>()

    private val ticker = ValueAnimator.ofFloat(0f, 1f).apply {
        duration = 1000
        repeatCount = ValueAnimator.INFINITE
        interpolator = LinearInterpolator()
        var last = 0L
        addUpdateListener {
            val now = System.nanoTime()
            val dt = if (last == 0L) 0f else ((now - last) / 1e9f).coerceAtMost(0.05f)
            last = now
            rotation = (rotation + dt * 70f) % 360f // degrees per second
            cometPos = (cometPos + dt / 2.4f) % 1f // one lap every 2.4 s
            invalidate()
        }
    }
    private var fade: ValueAnimator? = null

    init {
        setLayerType(LAYER_TYPE_HARDWARE, null)
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        val inset = 1.5f * d
        edge.reset()
        edge.addRoundRect(RectF(inset, inset, w - inset, h - inset), corner, corner, Path.Direction.CW)
        measure.setPath(edge, true)
        sweep = SweepGradient(w / 2f, h / 2f, colors, null)
    }

    fun fadeIn() {
        if (!ticker.isStarted) ticker.start()
        animateMaster(1f, 260)
    }

    fun fadeOut(done: () -> Unit) = animateMaster(0f, 420, done)

    fun stop() {
        ticker.cancel()
        fade?.cancel()
    }

    private fun animateMaster(to: Float, ms: Long, done: (() -> Unit)? = null) {
        fade?.cancel()
        fade = ValueAnimator.ofFloat(master, to).apply {
            duration = ms
            addUpdateListener { master = it.animatedValue as Float; invalidate() }
            if (done != null) {
                addListener(object : android.animation.AnimatorListenerAdapter() {
                    override fun onAnimationEnd(animation: android.animation.Animator) {
                        stop()
                        done()
                    }
                })
            }
            start()
        }
    }

    fun ripple(x: Float, y: Float) {
        ripples += Ripple(x, y, System.currentTimeMillis())
        invalidate()
    }

    override fun onDraw(canvas: Canvas) {
        if (master <= 0.001f) return
        val sh = sweep ?: return
        sweepMatrix.setRotate(rotation, width / 2f, height / 2f)
        sh.setLocalMatrix(sweepMatrix)
        stroke.shader = sh

        // Soft outer glow: wide, faint strokes stacked toward the edge.
        for (i in glowWidths.indices) {
            stroke.strokeWidth = glowWidths[i]
            stroke.alpha = (glowAlphas[i] * master).toInt()
            canvas.drawPath(edge, stroke)
        }
        // Crisp luminous line.
        stroke.strokeWidth = 2.6f * d
        stroke.alpha = (235 * master).toInt()
        canvas.drawPath(edge, stroke)

        // The comet: a bright segment with a fading tail, travelling the perimeter.
        val len = measure.length
        if (len > 0) {
            val head = cometPos * len
            val tail = len * 0.16f
            for (k in 0 until 6) {
                val start = head - tail * (1f - k / 6f)
                comet.reset()
                segment(start, head, len)
                cometPaint.color = Color.WHITE
                cometPaint.alpha = ((40 + k * 36) * master).toInt().coerceAtMost(255)
                cometPaint.strokeWidth = (2f + k * 0.5f) * d
                canvas.drawPath(comet, cometPaint)
            }
        }

        // Tap ripples: an expanding ring that fades over 650 ms.
        val now = System.currentTimeMillis()
        val it = ripples.iterator()
        while (it.hasNext()) {
            val r = it.next()
            val t = (now - r.born) / 650f
            if (t >= 1f) { it.remove(); continue }
            val ease = 1f - (1f - t) * (1f - t)
            ripplePaint.shader = LinearGradient(r.x - 60 * d, r.y, r.x + 60 * d, r.y, colors[0], colors[1], Shader.TileMode.CLAMP)
            ripplePaint.strokeWidth = (5f - 3f * t) * d
            ripplePaint.alpha = ((1f - t) * 255 * master).toInt()
            canvas.drawCircle(r.x, r.y, (10f + 46f * ease) * d, ripplePaint)
            ripplePaint.shader = null
            ripplePaint.color = Color.WHITE
            ripplePaint.alpha = ((1f - t) * 140 * master).toInt()
            ripplePaint.strokeWidth = 1.2f * d
            canvas.drawCircle(r.x, r.y, (6f + 28f * ease) * d, ripplePaint)
        }
    }

    /** Path segment that may wrap past the start of the perimeter. */
    private fun segment(from: Float, to: Float, len: Float) {
        if (from >= 0) {
            measure.getSegment(from, to, comet, true)
        } else {
            measure.getSegment(len + from, len, comet, true)
            measure.getSegment(0f, to, comet, true)
        }
    }
}
