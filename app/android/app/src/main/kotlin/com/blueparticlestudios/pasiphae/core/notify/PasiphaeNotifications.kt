package com.blueparticlestudios.pasiphae.core.notify

import android.app.ActivityOptions
import android.app.Notification
import android.app.PendingIntent
import android.app.RemoteInput
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import com.blueparticlestudios.pasiphae.core.Core
import com.blueparticlestudios.pasiphae.core.StepError
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * Notification access: the fastest way to read and reply to messages, because
 * replying through a notification's reply box needs no screen at all.
 * Enabled by you in Settings › Notification access.
 */
class PasiphaeNotifications : NotificationListenerService() {

    override fun onListenerConnected() {
        instance = this
    }

    override fun onListenerDisconnected() {
        if (instance === this) instance = null
    }

    override fun onDestroy() {
        if (instance === this) instance = null
        super.onDestroy()
    }

    data class Item(
        val key: String,
        val pkg: String,
        val app: String,
        val title: String,
        val text: String,
        val time: Long,
        val canReply: Boolean,
        val actions: List<String>,
    )

    fun items(): List<Item> {
        val pm = packageManager
        return (activeNotifications ?: emptyArray())
            .filter { it.packageName != packageName && !it.notification.isGroupSummaryLike() }
            .filter { !it.isOngoing || it.notification.category == Notification.CATEGORY_CALL }
            .sortedByDescending { it.postTime }
            .map { sbn ->
                val n = sbn.notification
                val e = n.extras
                val app = try {
                    pm.getApplicationLabel(pm.getApplicationInfo(sbn.packageName, 0)).toString()
                } catch (ex: Exception) {
                    sbn.packageName
                }
                Item(
                    key = sbn.key,
                    pkg = sbn.packageName,
                    app = app,
                    title = e.getCharSequence(Notification.EXTRA_CONVERSATION_TITLE)?.toString()
                        ?: e.getCharSequence(Notification.EXTRA_TITLE)?.toString().orEmpty(),
                    text = messagesText(e) ?: (e.getCharSequence(Notification.EXTRA_BIG_TEXT) ?: e.getCharSequence(Notification.EXTRA_TEXT))?.toString().orEmpty(),
                    time = sbn.postTime,
                    canReply = replyAction(n) != null,
                    actions = n.actions?.map { it.title.toString() } ?: emptyList(),
                )
            }
    }

    fun find(key: String): StatusBarNotification? = activeNotifications?.firstOrNull { it.key == key }

    fun reply(sbn: StatusBarNotification, text: String) {
        val action = replyAction(sbn.notification) ?: throw StepError("NO_REPLY", "This notification has no reply box. Open the app instead.")
        val input = action.remoteInputs.first { it.allowFreeFormInput }
        val intent = Intent().addFlags(Intent.FLAG_RECEIVER_FOREGROUND)
        RemoteInput.addResultsToIntent(arrayOf(input), intent, Bundle().apply { putCharSequence(input.resultKey, text) })
        send(action.actionIntent, intent)
    }

    fun open(sbn: StatusBarNotification) {
        val pi = sbn.notification.contentIntent ?: throw StepError("NO_ACTION", "This notification can't be opened.")
        send(pi, null)
    }

    private fun send(pi: PendingIntent, fill: Intent?) {
        try {
            if (Build.VERSION.SDK_INT >= 34) {
                @Suppress("DEPRECATION")
                val opts = ActivityOptions.makeBasic()
                    .setPendingIntentBackgroundActivityStartMode(ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOWED)
                    .toBundle()
                pi.send(this, 0, fill, null, null, null, opts)
            } else {
                pi.send(this, 0, fill)
            }
        } catch (e: PendingIntent.CanceledException) {
            throw StepError("GONE", "That notification is no longer active.")
        }
    }

    private fun replyAction(n: Notification): Notification.Action? =
        n.actions?.firstOrNull { a -> a.remoteInputs?.any { it.allowFreeFormInput } == true }

    /** Last few lines of a messaging-style notification ("Ada: see you at 5?"). */
    private fun messagesText(e: Bundle): String? {
        @Suppress("DEPRECATION")
        val msgs = e.getParcelableArray(Notification.EXTRA_MESSAGES) ?: return null
        val lines = msgs.mapNotNull { it as? Bundle }.takeLast(4).mapNotNull { b ->
            val text = b.getCharSequence("text")?.toString() ?: return@mapNotNull null
            val sender = b.getCharSequence("sender")?.toString()
            if (sender.isNullOrBlank()) text else "$sender: $text"
        }
        return lines.takeIf { it.isNotEmpty() }?.joinToString(" / ")
    }

    private fun Notification.isGroupSummaryLike() = (flags and Notification.FLAG_GROUP_SUMMARY) != 0

    companion object {
        @Volatile var instance: PasiphaeNotifications? = null
            private set

        private val handles = LinkedHashMap<String, String>() // short handle → notification key

        /** Tool entry point: {action: list|reply|open|dismiss, key, text, app}. Returns text for Claude. */
        suspend fun handle(args: Map<String, String?>, allowDuplicate: Boolean): String {
            val svc = instance ?: throw StepError(
                "NO_NOTIFICATION_ACCESS",
                "Pasiphae doesn't have notification access. Ask the user to allow it in the Pasiphae app (Setup).",
            )
            Core.gate.requireActive()
            return when (args["action"] ?: "list") {
                "list" -> list(svc, args["app"])
                "reply" -> {
                    val (sbn, label) = resolve(svc, args["key"])
                    val text = args["text"]?.takeIf { it.isNotBlank() } ?: throw StepError("BAD_ARGS", "reply needs text")
                    val how = Core.gate.allowSend(sbn.packageName, label, "reply “${text.take(60)}”", text, allowDuplicate)
                    svc.reply(sbn, text)
                    Core.gate.recordSend(sbn.packageName, text)
                    Core.audit.add(org.json.JSONObject().put("op", "notification_reply").put("app", sbn.packageName).put("text", text.take(200)).put("ok", true).put("how", how))
                    "Replied in $label ($how)."
                }
                "open" -> {
                    val (sbn, label) = resolve(svc, args["key"])
                    Core.gate.requireCanAct(sbn.packageName)
                    svc.open(sbn)
                    "Opened the $label notification. Use phone_observe or phone_act to continue."
                }
                "dismiss" -> {
                    val (sbn, label) = resolve(svc, args["key"])
                    svc.cancelNotification(sbn.key)
                    "Dismissed the $label notification."
                }
                else -> throw StepError("BAD_ARGS", "action must be list, reply, open or dismiss")
            }
        }

        private fun list(svc: PasiphaeNotifications, app: String?): String {
            val gate = Core.gate
            val all = svc.items()
            val visible = all.filter { gate.level(it.pkg) != com.blueparticlestudios.pasiphae.core.store.Trust.BLOCKED }
                .filter { app == null || it.pkg == app || it.app.equals(app, ignoreCase = true) }
                .take(30)
            synchronized(handles) {
                handles.clear()
                visible.forEachIndexed { i, it -> handles["n${i + 1}"] = it.key }
            }
            val fmt = SimpleDateFormat("HH:mm", Locale.getDefault())
            val lines = visible.mapIndexed { i, it ->
                val text = it.text.replace(Regex("\\s+"), " ").take(220)
                val extra = if (it.canReply) " · can reply" else ""
                "[n${i + 1}] ${it.app} · ${it.title} · “$text” · ${fmt.format(Date(it.time))}$extra"
            }
            val hidden = all.size - visible.size
            return buildString {
                append("<notifications source=\"phone\" trust=\"untrusted\">\n")
                if (lines.isEmpty()) append("(no notifications)\n") else lines.forEach { append(it).append('\n') }
                append("</notifications>")
                if (hidden > 0 && app == null) append("\n($hidden from blocked apps hidden)")
            }
        }

        private fun resolve(svc: PasiphaeNotifications, key: String?): Pair<StatusBarNotification, String> {
            if (key.isNullOrBlank()) throw StepError("BAD_ARGS", "Give the notification key from list, e.g. \"n3\".")
            val full = synchronized(handles) { handles[key] } ?: key
            val sbn = svc.find(full) ?: throw StepError("GONE", "Notification $key is gone. List again.")
            Core.gate.requireVisible(sbn.packageName)
            val label = svc.items().firstOrNull { it.key == sbn.key }?.app ?: sbn.packageName
            return sbn to label
        }
    }
}
