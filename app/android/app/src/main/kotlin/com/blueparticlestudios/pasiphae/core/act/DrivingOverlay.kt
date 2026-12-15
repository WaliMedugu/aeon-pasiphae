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
import android.text.TextPaint
import android.text.TextUtils
import android.view.animation.PathInterpolator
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
        v.startAt(lastPointer)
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
            addHandle(wm, v)
        } catch (e: Exception) {
            // Overlay refused (rare): acting still works, just without the aura.
        }
    }

    // ── the pointer's handle ──
    // The outline layer never takes a touch, so a small touchable window rides
    // along over the pointer's body (never its tip, where Pasiphae touches).
    // Tapping it opens the island for a few seconds: stop, or say something.
    private var handle: View? = null
    private var handleLp: WindowManager.LayoutParams? = null
    @Volatile private var handleSuppressed = false
    private var handleTouchable = false
    private val handleRect = android.graphics.Rect()

    private val shield = object : TouchShields.Shield {
        override fun passThrough(points: List<Pair<Float, Float>>): Boolean {
            val h = handle ?: return false
            if (!handleTouchable) return false
            val m = 10 * svc.resources.displayMetrics.density
            if (points.none { (x, y) -> x >= handleRect.left - m && x <= handleRect.right + m && y >= handleRect.top - m && y <= handleRect.bottom + m }) return false
            handleSuppressed = true
            setHandleTouchable(h, false)
            return true
        }
        override fun touchable() { handleSuppressed = false }
        override fun contains(x: Float, y: Float) = handle != null && handleRect.contains(x.toInt(), y.toInt())
    }

    init {
        TouchShields.all += shield
    }

    @android.annotation.SuppressLint("ClickableViewAccessibility")
    private fun addHandle(wm: WindowManager, aura: AuraView) {
        if (handle != null) return
        val size = (HANDLE_DP * svc.resources.displayMetrics.density).toInt()
        val hv = View(svc).apply {
            contentDescription = "Pasiphae. Tap to see what it's doing, stop it, or say something."
            setOnClickListener { AssistIsland.peek() }
        }
        val hlp = WindowManager.LayoutParams(
            size, size,
            WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
                WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
            PixelFormat.TRANSPARENT,
        ).apply {
            gravity = android.view.Gravity.TOP or android.view.Gravity.START
            fitInsetsTypes = 0
            fitInsetsSides = 0
            layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
            x = -size * 2
            y = -size * 2
        }
        try { wm.addView(hv, hlp) } catch (_: Exception) { return }
        handle = hv
        handleLp = hlp
        handleTouchable = false
        aura.onMoved = { x, y, alpha, moving -> moveHandle(x, y, alpha, moving) }
    }

    private fun moveHandle(x: Float, y: Float, alpha: Float, moving: Boolean) {
        val h = handle ?: return
        val lp = handleLp ?: return
        val d = svc.resources.displayMetrics.density
        val nx = (x + 1 * d).toInt()
        val ny = (y + 3 * d).toInt()
        // Tappable only while the pointer is visible and resting (never mid-touch).
        val want = alpha > 0.6f && !moving && !handleSuppressed
        val moved = kotlin.math.abs(nx - lp.x) >= 2 || kotlin.math.abs(ny - lp.y) >= 2
        if (moved) {
            lp.x = nx; lp.y = ny
            handleRect.set(nx, ny, nx + lp.width, ny + lp.height)
        }
        if (want != handleTouchable) setHandleTouchable(h, want)
        else if (moved) try { svc.getSystemService(WindowManager::class.java).updateViewLayout(h, lp) } catch (_: Exception) {}
    }

    private fun setHandleTouchable(h: View, on: Boolean) {
        val lp = handleLp ?: return
        handleTouchable = on
        lp.flags = if (on) lp.flags and WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE.inv() else lp.flags or WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE
        try { svc.getSystemService(WindowManager::class.java).updateViewLayout(h, lp) } catch (_: Exception) {}
    }

    private fun removeHandle() {
        val h = handle ?: return
        handle = null
        handleLp = null
        handleTouchable = false
        try { svc.getSystemService(WindowManager::class.java).removeView(h) } catch (_: Exception) {}
    }

    /** A ring blooming where Claude touched, in screen pixels. */
    fun ripple(x: Float, y: Float) = main.post { view?.ripple(x, y) }

    /**
     * Pasiphae's pointer glides to (x, y), saying what it's about to do. Like a
     * collaborator's cursor in a shared doc: you see where it's going and why,
     * and it never takes a touch (the whole layer lets touches through).
     */
    fun point(x: Float, y: Float, say: String?) {
        aim = x to y
        ControlIsland.narrate(say)
        main.post { view?.pointTo(x, y, say) }
    }

    /** Where the pointer is heading (or resting): so the next touch knows whether to travel. */
    @Volatile var aim: Pair<Float, Float>? = null

    /** The pointer follows [path] exactly, start to end, over [ms]: it is the finger. */
    fun trace(path: Path, ms: Long) {
        val m = PathMeasure(path, false)
        val end = FloatArray(2).also { m.getPosTan(m.length, it, null) }
        aim = end[0] to end[1]
        main.post { view?.trace(Path(path), ms) }
    }

    /** A multi-finger touch: the pointer rides the first finger, a ghost dot each other one. */
    fun fingers(list: List<Gestures.Finger>) {
        val first = list.first()
        val m = PathMeasure(first.path, false)
        val end = FloatArray(2).also { m.getPosTan(m.length, it, null) }
        aim = end[0] to end[1]
        val copies = list.map { Gestures.Finger(Path(it.path), it.startMs, it.ms) }
        main.post { view?.fingers(copies) }
    }

    /** Pointer, pen or microphone: it morphs into the new shape. */
    fun kind(k: PointerKind) = main.post { view?.setKind(k) }

    /** How loud what it's listening to is (0..1): the sound waves follow it. */
    fun level(l: Float) = main.post { view?.setLevel(l) }

    /** Change what the pointer says without moving it ("Typing…", "Scrolling"). */
    fun say(text: String?) {
        ControlIsland.narrate(text)
        main.post { view?.say(text) }
    }

    /**
     * The whole task is under way (not just one batch): the pointer and outline
     * stay up throughout, saying what it's doing, until [release]. This is what
     * shows while Pasiphae works; the island waits for the answer or a question.
     */
    fun hold(text: String?) = main.post {
        if (!held) TouchWatcher.start(svc, "hold") // a touch while it thinks pauses it too
        held = true
        show()
        main.post { view?.say(text) }
    }

    fun release() = main.post {
        if (!held) return@post
        held = false
        TouchWatcher.stop("hold")
        main.removeCallbacks(hide)
        main.postDelayed(hide, RELEASE_MS)
    }

    /** Stop: no linger, no last beat. The outline and pointer go now. */
    fun letGo() = main.post {
        if (held) TouchWatcher.stop("hold")
        held = false
        main.removeCallbacks(hide)
        fadeOutAndRemove()
    }

    @Volatile private var held = false

    /** The whole task is under way (between batches too). */
    val holding get() = held

    /** Linger briefly after the last step so even a fast batch is noticeable. */
    fun hideSoon() = main.post {
        if (held) return@post
        main.removeCallbacks(hide)
        main.postDelayed(hide, LINGER_MS)
    }

    private fun fadeOutAndRemove() {
        val v = view ?: return
        removeHandle()
        v.fadeOut {
            v.pointer()?.let { lastPointer = it }
            try { svc.getSystemService(WindowManager::class.java).removeView(v) } catch (_: Exception) {}
            if (view === v) view = null
        }
    }

    fun destroy() = main.post {
        main.removeCallbacks(hide)
        removeHandle()
        TouchShields.all -= shield
        view?.let { v ->
            v.pointer()?.let { lastPointer = it }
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
        /**
         * Where the pointer was when the overlay last went: the next one starts
         * there. Kept for the whole process, so it survives the service (and this
         * overlay) being recreated.
         */
        @Volatile private var lastPointer: Pair<Float, Float>? = null

        /** Stays up between the batches of one task, so it doesn't blink off and on. */
        const val LINGER_MS = 4000L

        /** How long the pointer takes to reach a target; the tap waits for it. */
        const val GLIDE_MS = 300L

        /** After the task ends: a beat for the last tap, then the outline goes. */
        const val RELEASE_MS = 600L

        /** The pointer's tappable handle (over its body and the start of its tag). */
        const val HANDLE_DP = 52
    }
}

/**
 * Vellum: one woad line around the screen's edge while Pasiphae drives, a
 * darker woad mark travelling it, and a woad ring where it taps. One pigment,
 * no rainbow and no glow: the line says "Pasiphae is in control" and nothing else.
 */
private class AuraView(context: Context, private val corner: Float) : View(context) {
    private val d = context.resources.displayMetrics.density
    private val colors = intArrayOf(
        Vellum.WOAD,
        0xFF6E7BC0.toInt(), // woad, washed
        Vellum.WOAD,
    )
    private val edge = Path()
    private val measure = PathMeasure()
    private val comet = Path()
    private val sweepMatrix = Matrix()
    private var sweep: SweepGradient? = null

    private val glowWidths = floatArrayOf(9f).map { it * d }
    private val glowAlphas = intArrayOf(40)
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
            stepPointer(dt)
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
        // The line draws itself out from the top centre, easing to a stop.
        animateMaster(1f, 650, PathInterpolator(0.16f, 1f, 0.3f, 1f))
    }

    // Gathers back into the top centre, gently, then the window goes.
    fun fadeOut(done: () -> Unit) = animateMaster(0f, 720, PathInterpolator(0.4f, 0f, 0.2f, 1f), done)

    fun stop() {
        ticker.cancel()
        fade?.cancel()
    }

    private fun animateMaster(to: Float, ms: Long, curve: android.animation.TimeInterpolator, done: (() -> Unit)? = null) {
        fade?.cancel()
        fade = ValueAnimator.ofFloat(master, to).apply {
            duration = (ms * kotlin.math.abs(to - master)).toLong().coerceAtLeast(120)
            interpolator = curve
            addUpdateListener { master = it.animatedValue as Float; invalidate() }
            if (done != null) {
                addListener(object : android.animation.AnimatorListenerAdapter() {
                    private var cancelled = false
                    override fun onAnimationCancel(animation: android.animation.Animator) { cancelled = true }
                    override fun onAnimationEnd(animation: android.animation.Animator) {
                        if (cancelled) return // shown again mid-fade: stay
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

    private companion object {
        const val MORPH_S = 0.46f // seconds for one shape to become another
        const val MAX_WORDS = 3
        val SMALL_WORDS = setOf("a", "an", "the", "to", "of", "in", "on", "at", "for", "and", "or", "with", "from", "into", "your", "my", "is", "it")
    }

    // ── the pointer ──
    // Moved by a spring each frame (slightly under-damped): it accelerates off,
    // glides, and eases into place with the faintest settle, like a hand would.
    private var px = Float.NaN
    private var py = Float.NaN
    private var vx = 0f
    private var vy = 0f
    private var tx = Float.NaN
    private var ty = Float.NaN
    private var alphaNow = 0f // pointer opacity, eased toward alphaWant
    private var alphaWant = 0f
    private var words: String? = null // shown in the tag
    private var nextWords: String? = null // waiting for the tag to fade out
    private var tagAlpha = 0f
    private var tagOx = 0f // the tag's offset from the tip, eased (it flips sides near edges)
    private var tagOy = 0f
    private val shape = Path()
    private val pointerFill = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.FILL
        pathEffect = android.graphics.CornerPathEffect(3.2f * d)
    }
    private val pointerEdge = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeJoin = Paint.Join.ROUND
        pathEffect = android.graphics.CornerPathEffect(3.2f * d)
    }
    private val bubble = Paint(Paint.ANTI_ALIAS_FLAG)
    private val bubbleText = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
        textSize = 13.5f * resources.displayMetrics.scaledDensity
        typeface = Vellum.sans(context)
    }
    private val box = RectF()

    /** Each frame: where the pointer is, how visible, and whether it's moving. */
    var onMoved: ((x: Float, y: Float, alpha: Float, moving: Boolean) -> Unit)? = null

    /** Where the pointer is now (kept by the overlay, so the next batch starts here). */
    fun pointer(): Pair<Float, Float>? = if (px.isNaN()) null else px to py

    fun startAt(at: Pair<Float, Float>?) {
        if (at == null || !onScreen(at.first, at.second)) return
        px = at.first; py = at.second; tx = px; ty = py
    }

    /** A real place to be: not the corner a missing position reads as (0, 0, or off screen). */
    private fun onScreen(x: Float, y: Float): Boolean {
        val dm = resources.displayMetrics
        return !x.isNaN() && !y.isNaN() && (x > 1f || y > 1f) && x <= dm.widthPixels && y <= dm.heightPixels + 200 * d
    }

    fun pointTo(x: Float, y: Float, say: String?) {
        // Nowhere real to go (a target without bounds): stay where it is, just talk.
        if (!onScreen(x, y)) { say(say); return }
        tracePath = null
        if (say != null) setWords(say)
        if (px.isNaN()) {
            // First appearance: rise in from a little below the target.
            px = x; py = y + 70 * d
        }
        tx = x; ty = y
        alphaWant = 1f
        invalidate()
    }

    // Tracing a touch: the pointer rides the path itself (no spring), in step with the finger.
    private var tracePath: PathMeasure? = null
    private var traceStart = 0L
    private var traceMs = 1L
    private val tracePos = FloatArray(2)

    fun trace(path: Path, ms: Long) {
        val m = PathMeasure(path, false)
        if (m.length <= 0.5f) {
            m.getPosTan(0f, tracePos, null)
            if (!onScreen(tracePos[0], tracePos[1])) return
            if (px.isNaN()) { px = tracePos[0]; py = tracePos[1] + 70 * d }
            tx = tracePos[0]; ty = tracePos[1]
        } else {
            tracePath = m
            traceStart = android.os.SystemClock.uptimeMillis()
            traceMs = ms.coerceAtLeast(1)
        }
        alphaWant = 1f
        invalidate()
    }

    // Extra fingers of a multi-touch gesture, drawn as soft dots along their paths.
    private class Ghost(val m: PathMeasure, val startAt: Long, val ms: Long)
    private val ghosts = ArrayList<Ghost>()
    private val ghostPaint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val ghostPos = FloatArray(2)

    fun fingers(list: List<Gestures.Finger>) {
        val now = android.os.SystemClock.uptimeMillis()
        val first = list.first()
        val fm = PathMeasure(first.path, false)
        if (fm.length > 0.5f) {
            tracePath = fm
            traceStart = now + first.startMs
            traceMs = first.ms.coerceAtLeast(1)
        }
        ghosts.clear()
        list.drop(1).forEach { ghosts += Ghost(PathMeasure(it.path, false), now + it.startMs, it.ms.coerceAtLeast(1)) }
        // A second touch of the first finger at a later time (a double tap): ghost it too.
        alphaWant = 1f
        invalidate()
    }

    private fun drawGhosts(canvas: Canvas) {
        if (ghosts.isEmpty()) return
        val now = android.os.SystemClock.uptimeMillis()
        val it = ghosts.iterator()
        while (it.hasNext()) {
            val g = it.next()
            val t = (now - g.startAt).toFloat() / g.ms
            if (t > 1.4f) { it.remove(); continue }
            if (t < 0f) continue
            g.m.getPosTan(g.m.length * t.coerceAtMost(1f), ghostPos, null)
            val fade = if (t <= 1f) 1f else (1.4f - t) / 0.4f
            val a = (fade * master).coerceIn(0f, 1f)
            ghostPaint.style = Paint.Style.FILL
            ghostPaint.color = Vellum.WOAD
            ghostPaint.alpha = (200 * a).toInt()
            canvas.drawCircle(ghostPos[0], ghostPos[1], 9f * d, ghostPaint)
            ghostPaint.style = Paint.Style.STROKE
            ghostPaint.strokeWidth = 1.7f * d
            ghostPaint.color = Vellum.SHEET
            ghostPaint.alpha = (230 * a).toInt()
            canvas.drawCircle(ghostPos[0], ghostPos[1], 9f * d, ghostPaint)
        }
    }

    fun say(text: String?) {
        setWords(text)
        if (px.isNaN()) {
            // Nothing pointed at yet, ever: drift up into the lower middle, where a
            // thumb would be. Sized from the screen, not the view: right after the
            // overlay is added it hasn't been laid out (0×0), which used to park
            // the pointer in the top-left corner.
            val dm = resources.displayMetrics
            val w = if (width > 0) width else dm.widthPixels
            val h = if (height > 0) height else dm.heightPixels
            px = w * 0.5f; py = h * 0.7f
            tx = px; ty = h * 0.64f
        }
        alphaWant = 1f
        invalidate()
    }

    private fun setWords(raw: String?) {
        val text = threeWords(raw)
        if (text == words) return
        if (words == null || tagAlpha < 0.05f) { words = text; nextWords = null } else nextWords = text ?: ""
    }

    /**
     * The rule for the tag: never more than three words. Longer text is cut at
     * three, without leaving a dangling "to"/"the", and marked with "…".
     */
    private fun threeWords(s: String?): String? {
        val all = s?.trim()?.split(Regex("\\s+"))?.filter { it.isNotEmpty() } ?: return null
        if (all.isEmpty()) return null
        if (all.size <= MAX_WORDS) return all.joinToString(" ")
        val cut = all.take(MAX_WORDS).toMutableList()
        while (cut.size > 1 && cut.last().lowercase().trim('“', '"', '‘', '\'') in SMALL_WORDS) cut.removeAt(cut.size - 1)
        var out = cut.joinToString(" ").trimEnd(',', '.', ':', ';', '!', '?')
        out += if (out.count { it == '“' } > out.count { it == '”' }) "…”" else "…"
        return out
    }

    /** One frame of motion (dt in seconds). */
    private fun stepPointer(dt: Float) {
        stepShape(dt)
        tracePath?.let { m ->
            if (android.os.SystemClock.uptimeMillis() < traceStart) return@let
            val t = ((android.os.SystemClock.uptimeMillis() - traceStart).toFloat() / traceMs).coerceIn(0f, 1f)
            m.getPosTan(m.length * t, tracePos, null)
            px = tracePos[0]; py = tracePos[1]; tx = px; ty = py; vx = 0f; vy = 0f
            if (t >= 1f) tracePath = null
            alphaNow += (alphaWant - alphaNow) * (1f - kotlin.math.exp(-dt * 9f))
            onMoved?.invoke(px, py, alphaNow * master, true)
            return
        }
        if (px.isNaN() || tx.isNaN()) return
        val k = 230f // stiffness
        val c = 2f * kotlin.math.sqrt(k) * 0.82f // damping: a touch under critical
        var left = dt
        while (left > 0f) {
            val h = minOf(left, 1f / 240f)
            vx += (k * (tx - px) - c * vx) * h
            vy += (k * (ty - py) - c * vy) * h
            px += vx * h
            py += vy * h
            left -= h
        }
        val ease = 1f - kotlin.math.exp(-dt * 9f)
        alphaNow += (alphaWant - alphaNow) * ease
        // The tag fades out before its words change, then back in.
        if (nextWords != null) {
            tagAlpha -= dt / 0.12f
            if (tagAlpha <= 0f) { tagAlpha = 0f; words = nextWords?.ifEmpty { null }; nextWords = null }
        } else {
            tagAlpha += ((if (words.isNullOrBlank()) 0f else 1f) - tagAlpha) * (1f - kotlin.math.exp(-dt * 12f))
        }
        onMoved?.invoke(px, py, alphaNow * master, kotlin.math.hypot(vx, vy) > 40f * d)
    }

    // ── what the pointer is: arrow, pen or microphone ──
    private val shapes = PointerKind.values().associateWith { PointerShapes.outline(it, d) }
    private var kind = PointerKind.POINTER
    private var morphFrom = shapes.getValue(PointerKind.POINTER).copyOf()
    private var morphTo = morphFrom
    private var morphT = 1f
    private var micAmt = 0f // the stand and sound waves, eased in and out
    private var level = 0f // how loud what it hears is (0..1), for the waves
    private var wavePhase = 0f
    private val wavePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE; strokeCap = Paint.Cap.ROUND }
    private val arcBox = RectF()

    fun setKind(k: PointerKind) {
        if (k == kind) return
        // Start from exactly what's on screen now (even mid-morph), so it never jumps.
        val e = easeOutBack(morphT)
        morphFrom = FloatArray(morphFrom.size) { i -> morphFrom[i] + (morphTo[i] - morphFrom[i]) * e }
        morphTo = shapes.getValue(k)
        morphT = 0f
        kind = k
        invalidate()
    }

    fun setLevel(l: Float) { level = maxOf(level, l.coerceIn(0f, 1f)) }

    private fun stepShape(dt: Float) {
        if (morphT < 1f) morphT = minOf(1f, morphT + dt / MORPH_S)
        micAmt += ((if (kind == PointerKind.MIC) 1f else 0f) - micAmt) * (1f - kotlin.math.exp(-dt * 8f))
        level *= kotlin.math.exp(-dt * 3f)
        wavePhase = (wavePhase + dt * 1.6f) % 1f
    }

    private fun easeOutBack(t: Float): Float {
        val c1 = 1.25f
        val c3 = c1 + 1f
        val u = t - 1f
        return 1f + c3 * u * u * u + c1 * u * u
    }

    /** The microphone's stand, and sound waves that swell with what it hears. */
    private fun drawMicExtras(canvas: Canvas, a: Float) {
        val s = d * 1.1f
        val cx = px + 9f * s
        val top = py + 1f * s
        val w = 9.5f * s
        val h = 16f * s
        wavePaint.color = Vellum.WOAD
        wavePaint.strokeWidth = 2.1f * d
        wavePaint.alpha = (255 * a).toInt()
        // The cradle under the capsule, the stem and the foot.
        arcBox.set(cx - w * 0.95f, top + h * 0.2f, cx + w * 0.95f, top + h * 1.18f)
        canvas.drawArc(arcBox, 20f, 140f, false, wavePaint)
        canvas.drawLine(cx, top + h * 1.18f, cx, top + h * 1.45f, wavePaint)
        canvas.drawLine(cx - w * 0.45f, top + h * 1.45f, cx + w * 0.45f, top + h * 1.45f, wavePaint)
        // Sound arriving: arcs on the right that ripple outward, bigger when it's loud.
        val cy = top + h * 0.45f
        for (k in 0 until 3) {
            val t = (wavePhase + k / 3f) % 1f
            val r = w * 0.9f + t * (7f + 9f * level) * s
            wavePaint.alpha = (255 * a * (1f - t) * (0.35f + 0.65f * level.coerceAtLeast(0.25f))).toInt()
            arcBox.set(cx - r, cy - r, cx + r, cy + r)
            canvas.drawArc(arcBox, -38f, 76f, false, wavePaint)
        }
    }

    private fun drawPointer(canvas: Canvas) {
        if (px.isNaN()) return
        val a = (alphaNow * master).coerceIn(0f, 1f)
        if (a <= 0.01f) return
        // The outline, mid-morph if it's changing: every point slides from the old
        // shape to the new one, with a little swell in the middle of the change.
        val e = easeOutBack(morphT)
        val pop = 1f + 0.14f * kotlin.math.sin(Math.PI * morphT).toFloat()
        shape.reset()
        for (i in 0 until PointerShapes.POINTS) {
            val x = px + (morphFrom[i * 2] + (morphTo[i * 2] - morphFrom[i * 2]) * e) * pop
            val y = py + (morphFrom[i * 2 + 1] + (morphTo[i * 2 + 1] - morphFrom[i * 2 + 1]) * e) * pop
            if (i == 0) shape.moveTo(x, y) else shape.lineTo(x, y)
        }
        shape.close()
        pointerFill.color = Vellum.WOAD
        pointerFill.alpha = (255 * a).toInt()
        pointerFill.setShadowLayer(5f * d, 0f, 1.5f * d, android.graphics.Color.argb((70 * a).toInt(), 0, 0, 0))
        canvas.drawPath(shape, pointerFill)
        pointerEdge.color = Vellum.SHEET
        pointerEdge.alpha = (255 * a).toInt()
        pointerEdge.strokeWidth = 1.7f * d
        canvas.drawPath(shape, pointerEdge)
        if (micAmt > 0.02f) drawMicExtras(canvas, a * micAmt)

        // What Pasiphae is saying, in a tag beside the pointer (it slides to the
        // other side near an edge instead of jumping).
        val text = words?.takeIf { it.isNotBlank() } ?: return
        val ta = a * tagAlpha
        if (ta <= 0.01f) return
        val padX = 10 * d
        val padY = 6.5f * d
        val maxW = width * 0.62f
        val shown = TextUtils.ellipsize(text, bubbleText, maxW - padX * 2, TextUtils.TruncateAt.END).toString()
        val tw = bubbleText.measureText(shown)
        val fm = bubbleText.fontMetrics
        val th = fm.descent - fm.ascent
        val w = tw + padX * 2
        val h = th + padY * 2
        val wantOx = if (px + 18 * d + w > width - 8 * d) -w - 4 * d else 18 * d
        val wantOy = if (py + 22 * d + h > height - 8 * d) -h - 6 * d else 22 * d
        tagOx += (wantOx - tagOx) * 0.25f
        tagOy += (wantOy - tagOy) * 0.25f
        val left = (px + tagOx).coerceIn(8 * d, width - w - 8 * d)
        val top = py + tagOy
        box.set(left, top, left + w, top + h)
        bubble.color = Vellum.WOAD
        bubble.alpha = (245 * ta).toInt()
        canvas.drawRoundRect(box, h / 2, h / 2, bubble)
        bubbleText.color = Vellum.SHEET
        bubbleText.alpha = (255 * ta).toInt()
        canvas.drawText(shown, left + padX, top + padY - fm.ascent, bubbleText)
    }

    override fun onDraw(canvas: Canvas) {
        if (master <= 0.001f) return
        val sh = sweep ?: return
        sweepMatrix.setRotate(rotation, width / 2f, height / 2f)
        sh.setLocalMatrix(sweepMatrix)
        stroke.shader = sh

        // The edge line, drawn out from the top centre in both directions as it
        // appears (and gathered back as it goes): it grows, never pops.
        val len = measure.length
        if (len <= 0) return
        val topCentre = (width / 2f - 1.5f * d - corner).coerceAtLeast(0f)
        val half = len / 2f * master
        comet.reset()
        if (master >= 0.999f) comet.addPath(edge) else segment(topCentre - half, topCentre + half, len)
        val line = Path(comet)
        for (i in glowWidths.indices) {
            stroke.strokeWidth = glowWidths[i]
            stroke.alpha = (glowAlphas[i] * master).toInt()
            canvas.drawPath(line, stroke)
        }
        stroke.strokeWidth = 2.6f * d
        stroke.alpha = (235 * minOf(1f, master * 1.6f)).toInt()
        canvas.drawPath(line, stroke)

        // The travelling mark, once the line is mostly out.
        if (master > 0.6f) {
            val head = cometPos * len
            val tail = len * 0.16f
            for (k in 0 until 6) {
                val start = head - tail * (1f - k / 6f)
                comet.reset()
                segment(start, head, len)
                cometPaint.color = 0xFF2E3A7E.toInt() // deep woad
                cometPaint.alpha = ((40 + k * 36) * (master - 0.6f) / 0.4f).toInt().coerceIn(0, 255)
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
            ripplePaint.color = Vellum.SHEET
            ripplePaint.alpha = ((1f - t) * 200 * master).toInt()
            ripplePaint.strokeWidth = 1.2f * d
            canvas.drawCircle(r.x, r.y, (6f + 28f * ease) * d, ripplePaint)
        }

        drawGhosts(canvas)
        drawPointer(canvas)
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
