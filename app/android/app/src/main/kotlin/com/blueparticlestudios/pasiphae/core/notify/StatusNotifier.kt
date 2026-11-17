package com.blueparticlestudios.pasiphae.core.notify

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import com.blueparticlestudios.pasiphae.MainActivity
import com.blueparticlestudios.pasiphae.R
import com.blueparticlestudios.pasiphae.core.Core

/**
 * The always-visible "Pasiphae is on" notification with a one-tap Pause.
 * Pausing stops every tool call immediately, including a batch in progress.
 */
class StatusNotifier(private val context: Context) {
    private val nm = context.getSystemService(NotificationManager::class.java)

    init {
        nm.createNotificationChannel(
            NotificationChannel(CHANNEL, "Pasiphae status", NotificationManager.IMPORTANCE_LOW).apply {
                description = "Shows when Claude can use your phone, with a Pause button"
                setShowBadge(false)
            },
        )
    }

    private var shown: String? = null

    fun update(detail: String) {
        val paused = Core.config.paused
        // Re-posting an unchanged notification still wakes the status bar and
        // the launcher; only post when something visible changed.
        val key = "$paused|$detail"
        if (key == shown) return
        shown = key
        val toggle = PendingIntent.getBroadcast(
            context, 1,
            Intent(context, KillReceiver::class.java).setAction(if (paused) ACTION_RESUME else ACTION_PAUSE),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val open = PendingIntent.getActivity(
            context, 2, Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            PendingIntent.FLAG_IMMUTABLE,
        )
        val n = Notification.Builder(context, CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_pasiphae)
            .setContentTitle(if (paused) "Pasiphae is paused" else "Pasiphae is on")
            .setContentText(if (paused) "Claude can't use your phone until you resume." else detail)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setContentIntent(open)
            .setStyle(Notification.BigTextStyle().bigText(if (paused) "Claude can't use your phone until you resume." else detail))
            // Some Android versions drop icon-less actions; give it one.
            .addAction(
                Notification.Action.Builder(
                    android.graphics.drawable.Icon.createWithResource(context, R.drawable.ic_stat_pasiphae),
                    if (paused) "Resume" else "Pause",
                    toggle,
                ).build(),
            )
            .build()
        try {
            nm.notify(ID, n)
        } catch (e: SecurityException) {
            // Notification permission not granted yet; try again next time.
            shown = null
        }
    }

    fun clear() { nm.cancel(ID); shown = null }

    class KillReceiver : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            Core.init(context)
            when (intent.action) {
                ACTION_PAUSE -> Core.setPaused(true)
                ACTION_RESUME -> Core.setPaused(false)
            }
        }
    }

    companion object {
        const val CHANNEL = "status"
        const val ID = 1001
        const val ACTION_PAUSE = "com.blueparticlestudios.pasiphae.PAUSE"
        const val ACTION_RESUME = "com.blueparticlestudios.pasiphae.RESUME"
    }
}
