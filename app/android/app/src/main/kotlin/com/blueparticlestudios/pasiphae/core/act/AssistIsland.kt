package com.blueparticlestudios.pasiphae.core.act

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.PixelFormat
import android.graphics.RadialGradient
import android.graphics.RectF
import android.graphics.Shader
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Handler
import android.os.Looper
import android.text.TextUtils
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.view.animation.OvershootInterpolator
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import com.blueparticlestudios.pasiphae.core.PasiphaeService
import kotlin.math.cos
import kotlin.math.sin

/**
 * The power-button bar, once you've sent something, becomes this: a small pill
 * at the top of the screen with a tiny Pasiphae orbiting inside it and the step
 * it's on. It's an accessibility overlay, so it stays above any app Pasiphae
 * opens, never takes focus, and lets every other touch through to your app.
 * Tap it to open the reply; ✕ stops a run, or closes once it's done.
 */
object AssistIsland {
    enum class State { WORKING, DONE, ERROR }

    interface Listener {
        fun onStop()
        fun onOpen()
        fun onClose()
    }

    var listener: Listener? = null

    private val main = Handler(Looper.getMainLooper())
    private var root: LinearLayout? = null
    private var label: TextView? = null
    private var orb: OrbView? = null
    private var lp: WindowManager.LayoutParams? = null
    private var state = State.WORKING

    val showing get() = root != null

    /**
     * Shows the island, rising from where the bar was ([fromBottomPx] above the
     * bottom edge), or updates it if it's already up. False if Pasiphae's
     * accessibility service isn't running (no overlay possible).
     */
    fun show(text: String, newState: State, fromBottomPx: Int): Boolean {
        val svc = PasiphaeService.instance ?: return false
        main.post {
            if (root == null) create(svc, fromBottomPx)
            state = newState
            label?.text = text
            orb?.state = newState
        }
        return true
    }

    fun hide() = main.post {
        val v = root ?: return@post
        root = null
        label = null
        orb?.stop()
        orb = null
        v.animate().alpha(0f).scaleX(0.85f).scaleY(0.85f).setDuration(180).withEndAction {
            try { v.context.getSystemService(WindowManager::class.java).removeView(v) } catch (_: Exception) {}
        }.start()
    }

    private fun create(svc: PasiphaeService, fromBottomPx: Int) {
        val dm = svc.resources.displayMetrics
        fun dp(v: Float) = (v * dm.density)
        val wm = svc.getSystemService(WindowManager::class.java)
        val geist = try { Typeface.createFromAsset(svc.assets, "flutter_assets/assets/fonts/Geist-500.ttf") } catch (_: Exception) { Typeface.DEFAULT_BOLD }

        val h = dp(50f).toInt()
        val bar = LinearLayout(svc).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(8f).toInt(), 0, dp(7f).toInt(), 0)
            background = GradientDrawable().apply {
                cornerRadius = h / 2f
                setColor(0xF2121217.toInt())
                setStroke(dp(1f).toInt().coerceAtLeast(1), 0x33FFFFFF)
            }
            elevation = dp(10f)
        }
        val o = OrbView(svc)
        bar.addView(o, LinearLayout.LayoutParams(dp(34f).toInt(), dp(34f).toInt()))
        val t = TextView(svc).apply {
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            typeface = geist
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            maxWidth = (dm.widthPixels * 0.55f).toInt()
            setPadding(dp(10f).toInt(), 0, dp(10f).toInt(), 0)
        }
        bar.addView(t, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT))
        val x = TextView(svc).apply {
            text = "✕"
            setTextColor(0xCCFFFFFF.toInt())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            gravity = Gravity.CENTER
            background = GradientDrawable().apply { shape = GradientDrawable.OVAL; setColor(0x1FFFFFFF) }
            contentDescription = "Stop or close"
            setOnClickListener { if (state == State.WORKING) listener?.onStop() else listener?.onClose() }
        }
        bar.addView(x, LinearLayout.LayoutParams(dp(32f).toInt(), dp(32f).toInt()))
        bar.setOnClickListener { listener?.onOpen() }

        // Wrap so the pill keeps its own size inside the window.
        val holder = LinearLayout(svc).apply { addView(bar, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, h)) }

        val top = statusBarHeight(svc) + dp(8f).toInt()
        val start = dm.heightPixels - fromBottomPx - h
        val params = WindowManager.LayoutParams(
            WindowManager.LayoutParams.WRAP_CONTENT,
            h,
            WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
                WindowManager.LayoutParams.FLAG_HARDWARE_ACCELERATED,
            PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL
            y = start
        }
        wm.addView(holder, params)
        root = holder
        label = t
        orb = o
        lp = params

        // The bar's light lifts off and floats up into its place.
        holder.alpha = 0f
        holder.scaleX = 0.92f
        holder.scaleY = 0.92f
        holder.animate().alpha(1f).scaleX(1f).scaleY(1f).setDuration(220).start()
        ValueAnimator.ofInt(start, top).apply {
            duration = 520
            interpolator = OvershootInterpolator(0.9f)
            addUpdateListener {
                val p = lp ?: return@addUpdateListener
                if (root !== holder) return@addUpdateListener
                p.y = it.animatedValue as Int
                try { wm.updateViewLayout(holder, p) } catch (_: Exception) {}
            }
            start()
        }
    }

    private fun statusBarHeight(ctx: Context): Int {
        val id = ctx.resources.getIdentifier("status_bar_height", "dimen", "android")
        return if (id > 0) ctx.resources.getDimensionPixelSize(id) else (24 * ctx.resources.displayMetrics.density).toInt()
    }

    /** A tiny Pasiphae: a lit moon with a dot running along a tilted orbit. */
    private class OrbView(ctx: Context) : View(ctx) {
        var state = State.WORKING
            set(v) {
                field = v
                invalidate()
            }
        private var angle = 0f
        private val spin = ValueAnimator.ofFloat(0f, (Math.PI * 2).toFloat()).apply {
            duration = 1600
            repeatCount = ValueAnimator.INFINITE
            interpolator = null
            addUpdateListener {
                if (state == State.WORKING) {
                    angle = it.animatedValue as Float
                    invalidate()
                }
            }
            start()
        }
        private val p = Paint(Paint.ANTI_ALIAS_FLAG)

        fun stop() = spin.cancel()

        override fun onDetachedFromWindow() {
            super.onDetachedFromWindow()
            spin.cancel()
        }

        override fun onDraw(c: Canvas) {
            val w = width.toFloat()
            val cx = w / 2
            val cy = height / 2f
            val r = w * 0.22f
            val accent = when (state) {
                State.WORKING -> 0xFFAE9FFF.toInt()
                State.DONE -> 0xFF7CF2C0.toInt()
                State.ERROR -> 0xFFFF6A88.toInt()
            }
            // Glow
            p.style = Paint.Style.FILL
            p.shader = RadialGradient(cx, cy, w * 0.5f, intArrayOf(accent and 0x66FFFFFF, 0x00000000), null, Shader.TileMode.CLAMP)
            c.drawCircle(cx, cy, w * 0.5f, p)
            // Moon: lit from the top-left
            p.shader = RadialGradient(cx - r * 0.4f, cy - r * 0.4f, r * 1.6f, intArrayOf(0xFFFFFFFF.toInt(), accent), null, Shader.TileMode.CLAMP)
            c.drawCircle(cx, cy, r, p)
            p.shader = null
            // Orbit, tilted
            c.save()
            c.rotate(-22f, cx, cy)
            p.style = Paint.Style.STROKE
            p.strokeWidth = w * 0.035f
            p.color = (accent and 0x00FFFFFF) or 0x99000000.toInt()
            val oval = RectF(cx - w * 0.44f, cy - w * 0.15f, cx + w * 0.44f, cy + w * 0.15f)
            c.drawOval(oval, p)
            // The dot travelling the orbit (in front of the moon on the near half)
            p.style = Paint.Style.FILL
            p.color = Color.WHITE
            val dx = cos(angle.toDouble()).toFloat() * w * 0.44f
            val dy = sin(angle.toDouble()).toFloat() * w * 0.15f
            c.drawCircle(cx + dx, cy + dy, w * 0.06f, p)
            c.restore()
        }
    }
}
