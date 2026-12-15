package com.blueparticlestudios.pasiphae.core.safety

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.app.Notification
import com.blueparticlestudios.pasiphae.R
import com.blueparticlestudios.pasiphae.core.ApprovalActivity
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withTimeoutOrNull
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import kotlin.coroutines.resume

/**
 * Things only you can decide, asked on the phone:
 *  - SIGN_IN: a Claude client wants access (OAuth consent, from the relay).
 *  - ACTION: Claude wants to send/post/delete in an app set to "Ask".
 * Shown as a full-screen prompt (Pasiphae may start activities because its
 * Accessibility service is bound) plus a heads-up notification as backup.
 */
class Approvals(private val context: Context) {

    enum class Kind { SIGN_IN, ACTION }

    class Pending(
        val id: String,
        val kind: Kind,
        val title: String,
        val detail: String,
        val createdAt: Long,
        internal val onResult: (Boolean) -> Unit,
        /** Needs fingerprint/PIN to approve: sign-ins, money, bank apps. Everything else is one tap. */
        val serious: Boolean = kind == Kind.SIGN_IN,
    )

    private val pending = ConcurrentHashMap<String, Pending>()
    private val nm = context.getSystemService(NotificationManager::class.java)

    init {
        nm.createNotificationChannel(
            NotificationChannel(CHANNEL, "Approvals", NotificationManager.IMPORTANCE_HIGH).apply {
                description = "Claude asking for your OK on the phone"
            },
        )
    }

    fun get(id: String): Pending? {
        pruneExpired()
        return pending[id]
    }

    /** Newest first: the request you just started is the one you're expecting to see. */
    fun list(): List<Pending> {
        pruneExpired()
        return pending.values.sortedByDescending { it.createdAt }
    }

    /** Sign-in requests expire on the relay after 5 minutes; drop them here too. */
    private fun pruneExpired() {
        val cutoff = System.currentTimeMillis() - SIGN_IN_TTL_MS
        pending.values.filter { it.kind == Kind.SIGN_IN && it.createdAt < cutoff }.forEach { resolve(it.id, false) }
    }

    fun request(
        kind: Kind,
        title: String,
        detail: String,
        id: String = UUID.randomUUID().toString(),
        createdAt: Long = System.currentTimeMillis(),
        serious: Boolean = kind == Kind.SIGN_IN,
        onResult: (Boolean) -> Unit,
    ): String {
        pending[id] = Pending(id, kind, title, detail, createdAt, onResult, serious)
        // Show the newest request: an older one re-sent after a reconnect must not
        // take the screen from the one the user just started.
        if (list().firstOrNull()?.id == id) show(pending.getValue(id))
        return id
    }

    /** Suspends until you decide on the phone; a timeout counts as "no". */
    suspend fun awaitAction(title: String, detail: String, timeoutMs: Long, serious: Boolean = false): Boolean =
        withTimeoutOrNull(timeoutMs) {
            suspendCancellableCoroutine { cont ->
                val id = request(Kind.ACTION, title, detail, serious = serious) { ok -> if (cont.isActive) cont.resume(ok) }
                cont.invokeOnCancellation { cancel(id) }
            }
        } ?: false

    fun resolve(id: String, approved: Boolean) {
        // Tapping Approve/Deny isn't you taking the phone back from Pasiphae.
        com.blueparticlestudios.pasiphae.core.act.TouchWatcher.grace(1500)
        val p = pending.remove(id) ?: return
        nm.cancel(id.hashCode())
        p.onResult(approved)
    }

    fun cancel(id: String) {
        pending.remove(id)
        nm.cancel(id.hashCode())
    }

    private fun show(p: Pending) {
        // One prompt window: a new request replaces what's on screen (onNewIntent),
        // so "Approve" always applies to the request you're looking at.
        val open = Intent(context, ApprovalActivity::class.java)
            .putExtra(ApprovalActivity.EXTRA_ID, p.id)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        val pi = PendingIntent.getActivity(
            context, p.id.hashCode(), open, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val n = Notification.Builder(context, CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_pasiphae)
            .setContentTitle(p.title)
            .setContentText(p.detail)
            .setStyle(Notification.BigTextStyle().bigText(p.detail))
            .setCategory(Notification.CATEGORY_CALL)
            .setContentIntent(pi)
            .setFullScreenIntent(pi, true)
            .setAutoCancel(true)
            .build()
        try {
            nm.notify(p.id.hashCode(), n)
        } catch (e: SecurityException) {
            // Notifications not allowed: the full-screen prompt below still appears.
        }
        try {
            context.startActivity(open)
        } catch (e: Exception) {
            // Background start refused (service not bound): the notification remains.
        }
    }

    companion object {
        const val CHANNEL = "approvals"
        const val SIGN_IN_TTL_MS = 5 * 60_000L
    }
}
