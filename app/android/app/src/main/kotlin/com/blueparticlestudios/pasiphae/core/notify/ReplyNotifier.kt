package com.blueparticlestudios.pasiphae.core.notify

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import com.blueparticlestudios.pasiphae.MainActivity
import com.blueparticlestudios.pasiphae.R

/**
 * The assistant's answer as a notification: when you'd left the app, or when
 * the app was closed and the server finished the run without it.
 */
object ReplyNotifier {
    private const val CHANNEL = "assistant"
    private const val ID = 31

    fun show(ctx: Context, text: String) {
        val nm = ctx.getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(
            NotificationChannel(CHANNEL, "Assistant replies", NotificationManager.IMPORTANCE_HIGH).apply {
                description = "When the Pasiphae Assistant finishes something you asked."
            },
        )
        val open = PendingIntent.getActivity(
            ctx, 3, Intent(ctx, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE,
        )
        val n = Notification.Builder(ctx, CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_pasiphae)
            .setContentTitle("Pasiphae")
            .setContentText(text)
            .setStyle(Notification.BigTextStyle().bigText(text))
            .setContentIntent(open)
            .setAutoCancel(true)
            .build()
        try {
            nm.notify(ID, n)
        } catch (e: SecurityException) {
            // No notification permission: the reply is still in the app's chat.
        }
    }
}
