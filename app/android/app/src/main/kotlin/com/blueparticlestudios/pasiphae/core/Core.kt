package com.blueparticlestudios.pasiphae.core

import android.content.Context
import com.blueparticlestudios.pasiphae.core.link.RelayLink
import com.blueparticlestudios.pasiphae.core.safety.Approvals
import com.blueparticlestudios.pasiphae.core.safety.AuditLog
import com.blueparticlestudios.pasiphae.core.safety.SafetyGate
import com.blueparticlestudios.pasiphae.core.store.Config
import com.blueparticlestudios.pasiphae.core.store.MemoryStore

/**
 * App-wide singletons. Initialized from whichever starts first: the
 * Accessibility service (often with no UI at all) or the Flutter activity.
 */
object Core {
    @Volatile private var app: Context? = null

    fun init(context: Context) {
        if (app == null) app = context.applicationContext
    }

    val context: Context get() = app ?: error("Core.init() was not called")

    val config by lazy { Config(context) }
    val audit by lazy { AuditLog(context) }
    val memory by lazy { MemoryStore(context) }
    val approvals by lazy { Approvals(context) }
    val gate by lazy { SafetyGate(config, approvals) }

    /** Live connection to the relay; exists while the Accessibility service runs. */
    @Volatile var link: RelayLink? = null

    /**
     * Messages for the relay that must not be lost (your approval answers). Lives
     * here, not in RelayLink, because Android may restart the service, and with
     * it the link, between the moment a prompt appears and the moment you answer.
     */
    val outbox = java.util.concurrent.ConcurrentLinkedQueue<String>()

    fun sendToRelay(message: String) {
        if (link?.trySend(message) != true) outbox.add(message)
    }

    /** Called when the paused state changes so the status notification can follow. */
    @Volatile var onPausedChanged: ((Boolean) -> Unit)? = null

    fun setPaused(paused: Boolean) {
        config.paused = paused
        onPausedChanged?.invoke(paused)
    }
}
