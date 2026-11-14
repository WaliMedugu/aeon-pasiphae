package com.blueparticlestudios.pasiphae.core.act

import android.view.accessibility.AccessibilityEvent
import com.blueparticlestudios.pasiphae.core.now
import kotlinx.coroutines.delay
import java.util.concurrent.atomic.AtomicLong

/**
 * "The phone waits, not Claude." Instead of fixed sleeps, every action waits
 * until the UI has gone quiet, measured from the accessibility event stream.
 *
 * Settled = no meaningful UI event for [quietMs] (and, when navigation is
 * expected, at least one window change has happened), capped at [capMs] so a
 * forever-animating screen can't stall a batch.
 */
class SettleDetector {
    private val lastEventAt = AtomicLong(0)
    private val windowChanges = AtomicLong(0)
    /** Package + event type that last reset the quiet timer, for diagnosing slow settles. */
    @Volatile private var lastCause: String? = null

    /** Last time anything visible changed. Refs from snapshots older than this may be stale. */
    val lastChangeAt: Long get() = lastEventAt.get()

    fun onEvent(e: AccessibilityEvent) {
        when (e.eventType) {
            AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED -> {
                windowChanges.incrementAndGet(); touch(e)
            }
            AccessibilityEvent.TYPE_WINDOWS_CHANGED,
            AccessibilityEvent.TYPE_VIEW_SCROLLED,
            AccessibilityEvent.TYPE_VIEW_TEXT_CHANGED,
            AccessibilityEvent.TYPE_VIEW_CLICKED,
            AccessibilityEvent.TYPE_VIEW_SELECTED,
            AccessibilityEvent.TYPE_VIEW_FOCUSED -> touch(e)
            AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED -> if (!isNoise(e)) touch(e)
            else -> Unit
        }
    }

    /** Spinners, progress bars and clocks change forever; they must not hold the batch hostage. */
    private fun isNoise(e: AccessibilityEvent): Boolean {
        val cls = e.className?.toString() ?: return false
        return cls.endsWith("ProgressBar") || cls.endsWith("Chronometer") || cls.endsWith("TextClock")
    }

    private fun touch(e: AccessibilityEvent) {
        lastEventAt.set(now())
        lastCause = "${e.packageName}/${AccessibilityEvent.eventTypeToString(e.eventType).removePrefix("TYPE_")}" +
            (e.className?.toString()?.substringAfterLast('.')?.let { ":$it" } ?: "")
    }

    class Mark(val at: Long, val windowChanges: Long)
    class Settle(val ms: Long, val timedOut: Boolean, val cause: String? = null)

    fun mark() = Mark(now(), windowChanges.get())

    suspend fun await(
        mark: Mark,
        expectWindow: Boolean,
        quietMs: Long = DEFAULT_QUIET_MS,
        capMs: Long = DEFAULT_CAP_MS,
    ): Settle {
        while (true) {
            val t = now()
            val elapsed = t - mark.at
            if (elapsed >= capMs) return Settle(elapsed, timedOut = true, cause = lastCause)
            val navigated = !expectWindow || windowChanges.get() != mark.windowChanges
            val quiet = t - maxOf(lastEventAt.get(), mark.at) >= quietMs
            if (navigated && quiet) return Settle(elapsed, timedOut = false, cause = lastCause)
            delay(POLL_MS)
        }
    }

    companion object {
        const val DEFAULT_QUIET_MS = 120L
        // Busy screens (videos, feeds) never go quiet: don't wait long for them.
        const val DEFAULT_CAP_MS = 1500L
        private const val POLL_MS = 10L
    }
}
