package com.blueparticlestudios.pasiphae.core.act

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.graphics.Path
import com.blueparticlestudios.pasiphae.core.PasiphaeService
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.delay
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlin.coroutines.resume

/**
 * Pasiphae's own touchable windows (the island, the pointer's handle). They sit
 * above every app, so Pasiphae's touches must pass through them, and your
 * touches on them aren't "you using the phone".
 */
object TouchShields {
    interface Shield {
        fun passThrough(points: List<Pair<Float, Float>>): Boolean
        fun touchable()
        fun contains(x: Float, y: Float): Boolean
    }

    val all = java.util.concurrent.CopyOnWriteArrayList<Shield>()

    /** True if any shield had to open. Every shield is asked. */
    fun passThrough(points: List<Pair<Float, Float>>): Boolean = all.map { it.passThrough(points) }.fold(false) { a, b -> a || b }
    fun touchable() = all.forEach { it.touchable() }
    fun contains(x: Float, y: Float) = all.any { it.contains(x, y) }
}

/** Raw touch input, used only when acting on the node directly isn't possible. */
class Gestures(private val svc: PasiphaeService) {

    /**
     * Told about every touch as it starts (its path and length), so Pasiphae's
     * pointer can be the finger: it glides to where the touch begins and traces
     * the path in step with it. Nothing touches the screen without the pointer.
     */
    var onStroke: (suspend (path: Path, ms: Long) -> Unit)? = null

    /** One finger in a multi-touch gesture: its path, when it touches down, how long it moves. */
    class Finger(val path: Path, val startMs: Long, val ms: Long)

    /** Told about every multi-finger gesture, so the pointer (and a ghost per extra finger) can follow. */
    var onFingers: (suspend (fingers: List<Finger>) -> Unit)? = null

    /**
     * Several fingers at once: pinch, spread, rotate, two-finger swipes, double
     * taps (two touches at different times), anything Android can be touched with.
     */
    suspend fun fingers(list: List<Finger>): Boolean {
        require(list.isNotEmpty() && list.size <= GestureDescription.getMaxStrokeCount()) { "1 to ${GestureDescription.getMaxStrokeCount()} fingers" }
        val points = list.flatMap { f ->
            val m = android.graphics.PathMeasure(f.path, false)
            val a = FloatArray(2).also { m.getPosTan(0f, it, null) }
            val b = FloatArray(2).also { m.getPosTan(m.length, it, null) }
            listOf(a[0] to a[1], b[0] to b[1])
        }
        return throughIsland(points) {
            onFingers?.invoke(list)
            val total = list.maxOf { it.startMs + it.ms }
            val b = GestureDescription.Builder()
            list.forEach { b.addStroke(GestureDescription.StrokeDescription(it.path, it.startMs, it.ms.coerceIn(1, MAX_STROKE_MS))) }
            inject(b.build(), total)
        }
    }

    /**
     * Press and hold, then move without lifting (drag and drop, moving an icon,
     * reordering a list): the finger stays down from start to finish.
     */
    suspend fun drag(x1: Float, y1: Float, x2: Float, y2: Float, holdMs: Long, moveMs: Long): Boolean =
        throughIsland(listOf(x1 to y1, x2 to y2)) {
            onStroke?.invoke(Path().apply { moveTo(x1, y1) }, holdMs)
            val hold = GestureDescription.StrokeDescription(Path().apply { moveTo(x1, y1) }, 0, holdMs.coerceAtLeast(1), true)
            if (!dispatchStroke(hold, holdMs)) return@throughIsland false
            val path = Path().apply { moveTo(x1, y1); lineTo(x2, y2) }
            onStroke?.invoke(path, moveMs)
            dispatchStroke(hold.continueStroke(path, 0, moveMs.coerceAtLeast(1), false), moveMs)
        }

    private suspend fun dispatchStroke(s: GestureDescription.StrokeDescription, ms: Long): Boolean =
        inject(GestureDescription.Builder().addStroke(s).build(), ms)

    /**
     * Every touch Pasiphae makes goes through here. The touch watcher is told
     * from before it's sent until a moment after Android says it's finished
     * (not a guess at how long it takes): a busy phone can deliver it late, and
     * a late delivery must never look like you grabbing the phone.
     */
    private suspend fun inject(g: GestureDescription, ms: Long): Boolean = suspendCancellableCoroutine { cont ->
        TouchWatcher.begin()
        TouchWatcher.injecting(ms)
        val started = android.os.SystemClock.uptimeMillis()
        val done = java.util.concurrent.atomic.AtomicBoolean(false)
        val ok = svc.dispatchGesture(g, object : AccessibilityService.GestureResultCallback() {
            override fun onCompleted(d: GestureDescription) { done.set(true); TouchWatcher.end(); if (cont.isActive) cont.resume(true) }
            override fun onCancelled(d: GestureDescription) { done.set(true); TouchWatcher.end(); if (cont.isActive) cont.resume(false) }
        }, null)
        if (!ok) { done.set(true); TouchWatcher.end(); if (cont.isActive) cont.resume(false) }
        // Stop mid-touch: Android would finish the gesture on its own (a pen stroke
        // can run for seconds). Lift the finger now instead.
        cont.invokeOnCancellation {
            if (!done.get() && android.os.SystemClock.uptimeMillis() - started < ms) liftFinger()
        }
    }

    /**
     * Cuts off the touch Android is injecting right now. A new gesture replaces
     * the one in progress (the app gets CANCEL, not a release, so a half-done
     * drag or stroke isn't committed), and this one lands past the screen's edge,
     * on no window at all.
     */
    private fun liftFinger() {
        main.post {
            try {
                val b = svc.getSystemService(android.view.WindowManager::class.java).maximumWindowMetrics.bounds
                val off = Path().apply { moveTo(b.width() + 400f, b.height() + 400f) }
                TouchWatcher.injecting(50)
                svc.dispatchGesture(
                    GestureDescription.Builder().addStroke(GestureDescription.StrokeDescription(off, 0, 1)).build(),
                    null, null,
                )
            } catch (_: Exception) {
            }
        }
    }

    private val main = android.os.Handler(android.os.Looper.getMainLooper())

    /** A pen stroke along any path (drawing, handwriting), at a steady speed. */
    suspend fun draw(path: Path, ms: Long): Boolean {
        val b = android.graphics.RectF().also { path.computeBounds(it, true) }
        val m = android.graphics.PathMeasure(path, false)
        val start = FloatArray(2).also { m.getPosTan(0f, it, null) }
        return throughIsland(listOf(start[0] to start[1], b.left to b.top, b.right to b.bottom)) { stroke(path, ms) }
    }

    suspend fun tap(x: Float, y: Float, holdMs: Long = 40): Boolean =
        throughIsland(listOf(x to y)) { stroke(Path().apply { moveTo(x, y) }, holdMs) }

    suspend fun swipe(x1: Float, y1: Float, x2: Float, y2: Float, ms: Long = 250): Boolean =
        throughIsland(listOf(x1 to y1, x2 to y2)) { stroke(Path().apply { moveTo(x1, y1); lineTo(x2, y2) }, ms) }

    /**
     * Pasiphae's island sits above every app, so a touch aimed at whatever is
     * under it would land on the island instead. Let the touch through for the
     * moment it takes, then make the island tappable again.
     */
    private suspend fun throughIsland(points: List<Pair<Float, Float>>, touch: suspend () -> Boolean): Boolean {
        AssistIsland.ensureShield()
        val opened = withContext(Dispatchers.Main) { TouchShields.passThrough(points) }
        if (!opened) return touch()
        delay(WINDOW_SETTLE_MS) // the window manager applies the change on its next frame
        return try {
            touch()
        } finally {
            withContext(NonCancellable + Dispatchers.Main) { TouchShields.touchable() }
        }
    }

    private suspend fun stroke(path: Path, ms: Long): Boolean {
        onStroke?.invoke(path, ms.coerceIn(1, MAX_STROKE_MS))
        return dispatch(path, ms)
    }

    private suspend fun dispatch(path: Path, ms: Long): Boolean =
        inject(GestureDescription.Builder().addStroke(GestureDescription.StrokeDescription(path, 0, ms.coerceIn(1, MAX_STROKE_MS))).build(), ms)

    private companion object {
        const val WINDOW_SETTLE_MS = 50L
        /** Android allows up to 60 s per gesture; a long joined word fits easily. */
        const val MAX_STROKE_MS = 30_000L
    }
}
