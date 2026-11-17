package com.blueparticlestudios.pasiphae.core.act

import android.accessibilityservice.AccessibilityService
import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapShader
import android.graphics.Canvas
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.RuntimeShader
import android.graphics.Shader
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.accessibility.AccessibilityWindowInfo
import android.widget.LinearLayout
import androidx.annotation.RequiresApi
import com.blueparticlestudios.pasiphae.core.PasiphaeService

/**
 * Real liquid glass for the island: the app underneath, seen through a slab of
 * glass. Not a gloss painted on top: the actual pixels behind the island are
 * bent by a lens.
 *
 * Physics, simplified to what the eye reads:
 *  - The slab is flat in the middle and rounds off at its rim (a quarter-circle
 *    profile [BEVEL] wide). Light through the flat middle passes straight; at the
 *    curved rim it refracts, so what's behind is pulled toward the edge and
 *    magnified there (Snell's law: the bend grows with the surface slope).
 *  - Different wavelengths bend by different amounts (dispersion): a faint
 *    colour fringe at the rim.
 *  - A light from the top-left catches the rim (specular), and the very edge
 *    glows a little (Fresnel: glass reflects more at grazing angles).
 *  - A light frost and tint keep the white text readable over any app.
 *
 * What's behind comes from the accessibility service's window screenshot of the
 * app under the island (never the island itself), a few times a second while
 * it's up. It stays in memory, is never saved or sent, and Pasiphae's own
 * screen reads always go first. Needs Android 14 (window screenshots) and 13
 * (GPU shaders); otherwise the island keeps its plain dark glass.
 */
object LiquidGlass {
    val supported = Build.VERSION.SDK_INT >= 34

    private val main = Handler(Looper.getMainLooper())
    private var running = false
    private var backdrop: Bitmap? = null
    /** A small, softly blurred copy (1/[BLUR] size), made off the main thread: the frost. */
    private var blurred: Bitmap? = null
    private val worker = java.util.concurrent.Executors.newSingleThreadExecutor()
    const val BLUR = 4f
    private val backdropBounds = Rect()
    /** Every glass surface showing right now (the island, the bar), by name. */
    private val users = LinkedHashMap<String, () -> Unit>()

    /** Latest picture of what's behind (and where that window sits on screen). */
    fun frame(): Pair<Bitmap, Rect>? = backdrop?.let { it to backdropBounds }

    /** The frost for the current frame, if ready. */
    fun frost(): Bitmap? = blurred

    /** A glass surface appeared: keep the picture behind it fresh while any is up. */
    fun start(svc: PasiphaeService, who: String, invalidate: () -> Unit) {
        if (!supported) return
        users[who] = invalidate
        if (running) {
            // Joining late: draw with what we have, and refresh soon.
            invalidate()
            poke()
            return
        }
        running = true
        tick(svc)
    }

    fun stop(who: String) {
        users.remove(who)
        if (users.isNotEmpty()) return
        running = false
        main.removeCallbacksAndMessages(null)
        pokePending = false
        val old = backdrop
        backdrop = null
        val oldFrost = blurred
        blurred = null
        main.postDelayed({ old?.recycle(); oldFrost?.recycle() }, 600)
    }

    private fun notifyFrame() = users.values.toList().forEach { it() }

    private var svcRef: PasiphaeService? = null
    private var pokePending = false

    private fun tick(svc: PasiphaeService) {
        if (!running) return
        svcRef = svc
        tryCapture(svc)
        main.postDelayed({ tick(svc) }, INTERVAL_MS)
    }

    /** Pasiphae's own screen reads come first; Android allows ~3 screenshots a second in all. */
    private fun tryCapture(svc: PasiphaeService): Boolean {
        val busy = try { svc.executor.busy } catch (_: Exception) { false }
        val since = SystemClock.uptimeMillis() - Screenshots.lastAt
        if (busy || since <= 345 || Build.VERSION.SDK_INT < 34) return false
        capture(svc)
        return true
    }

    /** The app underneath changed (scrolled, new screen): refresh as soon as allowed. */
    fun poke() {
        if (!running || pokePending) return
        val svc = svcRef ?: return
        pokePending = true
        val wait = (350 - (SystemClock.uptimeMillis() - Screenshots.lastAt)).coerceAtLeast(0)
        main.postDelayed({
            pokePending = false
            if (running) tryCapture(svc)
        }, wait)
    }

    @RequiresApi(34)
    private fun capture(svc: PasiphaeService) {
        val win = appWindow(svc) ?: return
        val bounds = Rect().also { win.getBoundsInScreen(it) }
        Screenshots.lastAt = SystemClock.uptimeMillis()
        try {
            svc.takeScreenshotOfWindow(win.id, svc.mainExecutor, object : AccessibilityService.TakeScreenshotCallback {
                override fun onSuccess(result: AccessibilityService.ScreenshotResult) {
                    val hw = result.hardwareBuffer
                    val bmp = Bitmap.wrapHardwareBuffer(hw, result.colorSpace)
                    hw.close()
                    if (bmp == null || !running) { bmp?.recycle(); return }
                    val old = backdrop
                    backdrop = bmp
                    backdropBounds.set(bounds)
                    notifyFrame()
                    // Let the frame that used it finish before freeing it.
                    if (old != null) main.postDelayed({ old.recycle() }, 600)
                    // The frost: shrink it a lot; drawn back up with smooth filtering
                    // it's a soft blur, one read per pixel (no ghosted copies).
                    worker.execute {
                        val small = try {
                            val soft = bmp.copy(Bitmap.Config.ARGB_8888, false) ?: return@execute
                            // Two steps: way down (averages the detail away), then back up
                            // a little with smoothing, so the frost is soft, not blocky.
                            val tw = (soft.width / (BLUR * 4)).toInt().coerceAtLeast(1)
                            val th = (soft.height / (BLUR * 4)).toInt().coerceAtLeast(1)
                            val tiny = Bitmap.createScaledBitmap(soft, tw, th, true)
                            soft.recycle()
                            val w = (bmp.width / BLUR).toInt().coerceAtLeast(1)
                            val h = (bmp.height / BLUR).toInt().coerceAtLeast(1)
                            Bitmap.createScaledBitmap(tiny, w, h, true).also { if (it !== tiny) tiny.recycle() }
                        } catch (_: Exception) { null } ?: return@execute
                        main.post {
                            if (!running) { small.recycle(); return@post }
                            val prev = blurred
                            blurred = small
                            notifyFrame()
                            if (prev != null) main.postDelayed({ prev.recycle() }, 600)
                        }
                    }
                }

                override fun onFailure(errorCode: Int) {
                    // Too soon, or a secure app (banking, passwords): keep the last
                    // picture (or the plain glass). Nothing to do.
                }
            })
        } catch (_: Exception) {}
    }

    /** The app the glass floats over: the top application window that isn't Pasiphae's own bar. */
    private fun appWindow(svc: PasiphaeService): AccessibilityWindowInfo? = try {
        // The app behind fills the screen; the bar is a small window. So: the
        // biggest app window that isn't ours (some launchers don't say whose
        // window they are, so size decides, not name).
        val r = Rect()
        svc.windows.filter { it.type == AccessibilityWindowInfo.TYPE_APPLICATION && it.root?.packageName != svc.packageName }
            .maxWithOrNull(compareBy<AccessibilityWindowInfo>({ w -> w.getBoundsInScreen(r); r.width().toLong() * r.height() }, { it.layer }))
    } catch (_: Exception) { null }

    private const val INTERVAL_MS = 350L

    /** The lens, in AGSL (runs per pixel on the GPU). */
    const val SHADER = """
uniform shader backdrop;
uniform shader blurred;
uniform float hasFrost;
uniform float texelPx;
uniform float2 size;
uniform float radius;
uniform float bevel;
uniform float refraction;
uniform float hasBackdrop;

float sdRound(float2 p) {
    float2 h = size * 0.5;
    float2 q = abs(p - h) - (h - radius);
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius;
}

uniform float tint;

half3 frost(float2 p) {
    // Frosted glass: a soft 3x3 tent over the small blurred copy (texel = texelPx
    // on screen), so it's smooth even where the GPU won't filter the copy.
    if (hasFrost > 0.5) {
        float t = texelPx;
        half3 c = blurred.eval(p).rgb * 0.25;
        c += (blurred.eval(p + float2(t, 0)).rgb + blurred.eval(p - float2(t, 0)).rgb
            + blurred.eval(p + float2(0, t)).rgb + blurred.eval(p - float2(0, t)).rgb) * 0.125;
        c += (blurred.eval(p + float2(t, t)).rgb + blurred.eval(p - float2(t, t)).rgb
            + blurred.eval(p + float2(t, -t)).rgb + blurred.eval(p + float2(-t, t)).rgb) * 0.0625;
        return c;
    }
    return backdrop.eval(p).rgb;
}

half4 main(float2 p) {
    float d = sdRound(p);
    float alpha = clamp(0.5 - d, 0.0, 1.0);
    if (alpha <= 0.0) return half4(0);

    // Surface normal (pointing out) from the shape's gradient.
    float2 e = float2(1.0, 0.0);
    float2 n = normalize(float2(sdRound(p + e.xy) - sdRound(p - e.xy), sdRound(p + e.yx) - sdRound(p - e.yx)) + 1e-5);

    // Height of the slab: flat inside, a quarter circle across the rim.
    float t = clamp(-d / bevel, 0.0, 1.0);
    float h = sqrt(max(1.0 - (1.0 - t) * (1.0 - t), 0.0));
    // Refraction grows with the slope of the surface.
    float bend = (1.0 - h) * refraction;

    half3 col;
    if (hasBackdrop > 0.5) {
        float2 o = -n * bend;
        if (t < 0.999) {
            // On the rim, dispersion: red bends a little less than blue.
            half r = frost(p + o * 0.92).r;
            half g = frost(p + o).g;
            half b = frost(p + o * 1.10).b;
            col = half3(r, g, b);
        } else {
            // The flat middle: light goes straight through (one frost, no fringe).
            col = frost(p);
        }
        // Tint toward night so white text always reads.
        // The rim stays clear (that's where the bending shows); the middle is
        // darker so white text always reads.
        col = mix(col, half3(0.05, 0.05, 0.07), mix(tint * 0.55, tint, t));
    } else {
        col = half3(0.07, 0.07, 0.09);
    }

    // Specular: light from the top-left catching the rim.
    float2 light = normalize(float2(-0.6, -0.8));
    float spec = pow(max(dot(n, light), 0.0), 2.0) * pow(1.0 - t, 2.5) * 0.55;
    // The far rim catches a softer bounce.
    float bounce = pow(max(dot(n, -light), 0.0), 2.0) * pow(1.0 - t, 3.0) * 0.18;
    // Fresnel: the very edge glows.
    float edge = smoothstep(1.6, 0.0, -d) * 0.28;
    col += half3(spec + bounce + edge);

    return half4(col * alpha, alpha);
}
"""
}

/**
 * The island's card, drawn as liquid glass. Children (the orb, text, buttons)
 * draw on top as usual.
 */
@SuppressLint("ViewConstructor")
class GlassCard(context: Context) : LinearLayout(context) {
    private val d = context.resources.displayMetrics.density
    var cornerRadius = 25f * d
        set(v) {
            field = v
            invalidate()
        }
    /** Lots of text on it (the open island): frostier and darker for reading. */
    var dense = false
        set(v) {
            field = v
            invalidate()
        }
    // FILTER: the frost is drawn up from a small copy; without smoothing it looks blocky.
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
    private val shader: RuntimeShader? = if (Build.VERSION.SDK_INT >= 33) RuntimeShader(LiquidGlass.SHADER) else null
    private val at = IntArray(2)
    private val m = Matrix()
    private var lastBitmap: Bitmap? = null
    private var bitmapShader: BitmapShader? = null
    private var lastFrost: Bitmap? = null
    private var frostShader: BitmapShader? = null
    private val fm = Matrix()

    init {
        setWillNotDraw(false)
    }

    override fun onDraw(canvas: Canvas) {
        val w = width.toFloat()
        val h = height.toFloat()
        val s = shader
        if (s == null || Build.VERSION.SDK_INT < 33) {
            paint.color = 0xF2121217.toInt()
            canvas.drawRoundRect(0f, 0f, w, h, cornerRadius, cornerRadius, paint)
            return
        }
        val frame = LiquidGlass.frame()
        if (frame != null) {
            val (bmp, bounds) = frame
            if (bmp !== lastBitmap || bitmapShader == null) {
                bitmapShader = BitmapShader(bmp, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP)
                lastBitmap = bmp
            }
            // Put the app's pixels exactly where they are on screen, under the card.
            getLocationOnScreen(at)
            m.setTranslate((bounds.left - at[0]).toFloat(), (bounds.top - at[1]).toFloat())
            bitmapShader!!.setLocalMatrix(m)
            s.setInputShader("backdrop", bitmapShader!!)
            s.setFloatUniform("hasBackdrop", 1f)
            val fb = LiquidGlass.frost()
            if (fb != null) {
                if (fb !== lastFrost || frostShader == null) {
                    frostShader = BitmapShader(fb, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP).apply {
                        if (Build.VERSION.SDK_INT >= 33) filterMode = BitmapShader.FILTER_MODE_LINEAR
                    }
                    lastFrost = fb
                }
                fm.setScale(LiquidGlass.BLUR, LiquidGlass.BLUR)
                fm.postTranslate((bounds.left - at[0]).toFloat(), (bounds.top - at[1]).toFloat())
                frostShader!!.setLocalMatrix(fm)
                s.setInputShader("blurred", frostShader!!)
                s.setFloatUniform("hasFrost", 1f)
            } else {
                s.setInputShader("blurred", bitmapShader!!)
                s.setFloatUniform("hasFrost", 0f)
            }
        } else {
            // Nothing captured (yet, or a secure app): plain dark glass with the rim light.
            val blank = BitmapShader(BLANK, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP)
            s.setInputShader("backdrop", blank)
            s.setInputShader("blurred", blank)
            s.setFloatUniform("hasBackdrop", 0f)
            s.setFloatUniform("hasFrost", 0f)
        }
        s.setFloatUniform("texelPx", LiquidGlass.BLUR * 1.5f)
        s.setFloatUniform("size", w, h)
        s.setFloatUniform("radius", cornerRadius.coerceAtMost(minOf(w, h) / 2f))
        s.setFloatUniform("bevel", 16f * d)
        s.setFloatUniform("refraction", 22f * d)
        // Open (text over a big area): darker middle.
        s.setFloatUniform("tint", if (dense) 0.72f else 0.5f)
        paint.shader = s
        canvas.drawRect(0f, 0f, w, h, paint)
        paint.shader = null
    }

    private companion object {
        val BLANK: Bitmap = Bitmap.createBitmap(1, 1, Bitmap.Config.ARGB_8888)
    }
}
