package com.blueparticlestudios.pasiphae.core.act

import android.os.Handler
import android.os.Looper

/**
 * The island, guaranteed: whenever Pasiphae is touching the phone, whoever asked
 * for it (Claude on the PC, Metis, the USB link, the bar, the app), the island is
 * up and Stop is one tap away.
 *
 * A run from the bar or the app raises its own island (with its story and
 * Chat); this only steps in when nobody else has one up and working. Then the
 * island is ours ([OWNER]): it shows what Pasiphae is doing, Stop halts the phone
 * there and then (see AssistIsland.stopNow), and it fades a moment after the
 * last batch, so a run's quick batches don't make it blink.
 */
object ControlIsland {
    const val OWNER = "control"

    private val main = Handler(Looper.getMainLooper())

    /** Batches running plus a pen still writing in the background. */
    private val active = java.util.concurrent.atomic.AtomicInteger(0)

    // What it's done lately: the open island's story.
    private val story = ArrayDeque<String>()
    private var now: String? = null

    private val hideLater = object : Runnable {
        override fun run() {
            if (active.get() > 0 || AssistIsland.raisedBy != OWNER) return
            // You're reading it: leave it be a while longer.
            if (AssistIsland.open) { main.postDelayed(this, LINGER_MS); return }
            AssistIsland.hide()
            story.clear()
            now = null
        }
    }

    /** Pasiphae starts touching the phone (a batch, or the pen). */
    fun begin() {
        active.incrementAndGet()
        ensure()
    }

    /** That batch (or the pen) is done: the island lingers, then goes. */
    fun end() {
        if (active.decrementAndGet() < 0) active.set(0)
        main.post {
            if (active.get() > 0) return@post
            main.removeCallbacks(hideLater)
            main.postDelayed(hideLater, LINGER_MS)
        }
    }

    /**
     * Make sure an island with Stop is up. Cheap, so each step calls it: if the
     * bar or the app hid their island mid-batch, ours comes straight back.
     */
    fun ensure() = main.post {
        main.removeCallbacks(hideLater)
        when {
            // A run from the bar or the app has its own island up, working: it has Stop.
            AssistIsland.working && AssistIsland.raisedBy != OWNER -> Unit
            else -> raise()
        }
    }

    /** What Pasiphae says it's doing (the pointer's words), mirrored on our island. */
    fun narrate(text: String?) {
        val t = text?.trim()?.takeIf { it.isNotEmpty() } ?: return
        main.post {
            if (t == now) return@post
            now = t
            story.addLast(t)
            while (story.size > STORY_MAX) story.removeFirst()
            if (AssistIsland.raisedBy == OWNER && AssistIsland.working) raise()
        }
    }

    /** Stopped some other way (volume-down ×3, Stop on the PC): our island says so, then goes. */
    fun halted() = main.post {
        if (AssistIsland.raisedBy != OWNER || !AssistIsland.working) return@post
        AssistIsland.show("Stopped", AssistIsland.State.ERROR, 0, log = story.toList())
        listener.onStop()
    }

    private fun raise() {
        AssistIsland.raisedBy = OWNER
        AssistIsland.show(now ?: "Using your phone", AssistIsland.State.WORKING, 0, log = story.toList())
    }

    /** The island's buttons, while it's ours. */
    val listener = object : AssistIsland.Listener {
        // The phone has already halted (AssistIsland.stopNow); show "Stopped", then go.
        override fun onStop() {
            main.removeCallbacks(hideLater)
            main.postDelayed({
                if (AssistIsland.raisedBy == OWNER && !AssistIsland.working) {
                    AssistIsland.hide()
                    story.clear()
                    now = null
                }
            }, STOPPED_MS)
        }

        override fun onClose() {
            AssistIsland.hide()
            story.clear()
            now = null
        }

        // Chat: the bar if it's set up, else the app.
        override fun onOpen() {
            AssistIsland.listener?.onOpen() ?: AssistIsland.appListener?.onOpen()
        }

        override fun onOther() = onOpen()
        override fun onContinue() = Unit
        override fun onChoice(text: String) = Unit
    }

    /** After the last batch: long enough to bridge the gap while Claude thinks. */
    private const val LINGER_MS = 6_000L

    /** "Stopped" stays this long before the island goes. */
    private const val STOPPED_MS = 1_500L

    private const val STORY_MAX = 8
}
