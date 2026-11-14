package com.blueparticlestudios.pasiphae

import android.Manifest
import android.app.NotificationManager
import android.content.ComponentName
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import com.blueparticlestudios.pasiphae.core.Core
import com.blueparticlestudios.pasiphae.core.PasiphaeService
import com.blueparticlestudios.pasiphae.core.act.Apps
import com.blueparticlestudios.pasiphae.core.link.Pairing
import com.blueparticlestudios.pasiphae.core.notify.PasiphaeNotifications
import com.blueparticlestudios.pasiphae.core.safety.SafetyGate
import com.blueparticlestudios.pasiphae.core.store.Trust
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.longOrNull

/**
 * The only bridge between Flutter (the control panel) and the Kotlin core.
 * Everything safety-critical (approvals, pause, the gate) lives in the core and
 * works without this screen; Flutter only shows and changes settings.
 */
open class MainActivity : FlutterActivity() {
    private companion object {
        const val REPLY_ID = 31
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)

    /** From a pasiphae://pair link. Never auto-applied: the user confirms it in the app. */
    private var pendingPair: Pairing.Link? = null

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        Core.init(this)
        super.onCreate(savedInstanceState)
        pendingPair = Pairing.parseLink(intent?.data) ?: pendingPair
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        Pairing.parseLink(intent.data)?.let { pendingPair = it }
    }

    override fun onDestroy() {
        scope.cancel()
        super.onDestroy()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "pasiphae/core").setMethodCallHandler { call, result ->
            try {
                handle(call, result)
            } catch (e: Exception) {
                result.error("ERROR", e.message, null)
            }
        }
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "status" -> result.success(status())
            "openAccessibilitySettings" -> { startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)); result.success(null) }
            "openNotificationAccessSettings" -> {
                val component = ComponentName(this, PasiphaeNotifications::class.java)
                val i = Intent(Settings.ACTION_NOTIFICATION_LISTENER_DETAIL_SETTINGS)
                    .putExtra(Settings.EXTRA_NOTIFICATION_LISTENER_COMPONENT_NAME, component.flattenToString())
                try { startActivity(i) } catch (e: Exception) { startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)) }
                result.success(null)
            }
            "requestBatteryExemption" -> {
                @Suppress("BatteryLife")
                val i = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:$packageName"))
                try { startActivity(i) } catch (e: Exception) { startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)) }
                result.success(null)
            }
            "requestNotificationPermission" -> {
                if (Build.VERSION.SDK_INT >= 33) requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 7)
                result.success(null)
            }
            "openAppSettings" -> {
                startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName")))
                result.success(null)
            }
            "pendingPairLink" -> {
                val p = pendingPair
                pendingPair = null
                result.success(p?.let { mapOf("url" to it.relayUrl, "token" to it.token) })
            }
            "pair" -> {
                val url = call.argument<String>("url").orEmpty()
                val token = call.argument<String>("token").orEmpty()
                scope.launch { result.success(Pairing.pair(url, token)) }
            }
            "unpair" -> { Pairing.unpair(); result.success(null) }
            "pairAccount" -> {
                val url = call.argument<String>("url").orEmpty()
                val token = call.argument<String>("token").orEmpty()
                scope.launch { result.success(Pairing.pairWithAccount(url, token)) }
            }
            // The power-button sheet steps behind your app so Pasiphae can work on it.
            "moveToBack" -> { moveTaskToBack(true); result.success(null) }
            "close" -> { finish(); result.success(null) }
            "openAssistantSettings" -> {
                val i = Intent(Settings.ACTION_MANAGE_DEFAULT_APPS_SETTINGS)
                try { startActivity(i) } catch (e: Exception) { startActivity(Intent(Settings.ACTION_SETTINGS)) }
                result.success(null)
            }
            "notifyReply" -> { notifyReply(call.argument<String>("text").orEmpty()); result.success(null) }
            "setPaused" -> { Core.setPaused(call.argument<Boolean>("paused") == true); result.success(null) }
            "setDevLink" -> {
                Core.config.devLinkEnabled = call.argument<Boolean>("enabled") == true
                result.success(null)
            }
            "apps" -> result.success(apps())
            "setTrust" -> {
                val pkg = call.argument<String>("pkg") ?: return result.error("ARGS", "pkg", null)
                Core.config.setTrust(pkg, Trust.of(call.argument<String>("level")))
                result.success(null)
            }
            "setDefaultTrust" -> {
                Trust.of(call.argument<String>("level"))?.let { Core.config.defaultTrust = it }
                result.success(null)
            }
            "audit" -> result.success(Core.audit.recent(call.argument<Int>("limit") ?: 200))
            "clearAudit" -> { Core.audit.clear(); result.success(null) }
            "memory" -> result.success(Core.memory.all())
            "memoryAdd" -> {
                Core.memory.add(call.argument<String>("scope") ?: "me", call.argument<String>("note").orEmpty())
                result.success(null)
            }
            "memoryRemove" -> {
                Core.memory.remove(call.argument<String>("scope") ?: "me", call.argument<Int>("index") ?: -1)
                result.success(null)
            }
            "grants" -> scope.launch {
                val link = Core.link
                if (link == null) {
                    result.error("OFFLINE", "Pasiphae isn't connected to the relay.", null)
                    return@launch
                }
                try {
                    val list = link.grants().map { g ->
                        val o = g as JsonObject
                        mapOf(
                            "id" to (o["id"] as? JsonPrimitive)?.content,
                            "client" to (o["client"] as? JsonPrimitive)?.content,
                            "createdAt" to (o["created_at"] as? JsonPrimitive)?.longOrNull,
                        )
                    }
                    result.success(list)
                } catch (e: Exception) {
                    result.error("OFFLINE", e.message ?: "Relay not reachable", null)
                }
            }
            "revokeGrant" -> scope.launch {
                try {
                    Core.link?.revoke(call.argument<String>("id").orEmpty())
                    result.success(null)
                } catch (e: Exception) {
                    result.error("OFFLINE", e.message, null)
                }
            }
            "approvals" -> result.success(Core.approvals.list().map { mapOf("id" to it.id, "title" to it.title, "detail" to it.detail) })
            "openApproval" -> {
                startActivity(
                    Intent(this, com.blueparticlestudios.pasiphae.core.ApprovalActivity::class.java)
                        .putExtra(com.blueparticlestudios.pasiphae.core.ApprovalActivity.EXTRA_ID, call.argument<String>("id")),
                )
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun status(): Map<String, Any?> {
        val svc = PasiphaeService.instance
        val link = Core.link
        val power = getSystemService(PowerManager::class.java)
        val nm = getSystemService(NotificationManager::class.java)
        return mapOf(
            "serviceOn" to (svc != null),
            "acting" to (svc?.let { try { it.executor.busy } catch (e: UninitializedPropertyAccessException) { false } } == true),
            "paused" to Core.config.paused,
            "relayUrl" to Core.config.relayUrl,
            "userId" to Core.config.userId,
            "relayState" to (link?.state?.name ?: if (Core.config.relayUrl == null) "UNPAIRED" else "OFFLINE"),
            "relayError" to link?.lastError,
            "onlineSince" to link?.onlineSince,
            "devLink" to (svc?.devLinkRunning == true),
            "devLinkEnabled" to Core.config.devLinkEnabled,
            "notificationAccess" to (PasiphaeNotifications.instance != null || notificationAccessGranted()),
            "batteryExempt" to power.isIgnoringBatteryOptimizations(packageName),
            "notificationsAllowed" to nm.areNotificationsEnabled(),
            "notificationPermission" to (Build.VERSION.SDK_INT < 33 || checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED),
            "defaultTrust" to Core.config.defaultTrust.id,
            "pendingApprovals" to Core.approvals.list().size,
            "assistantRole" to (Build.VERSION.SDK_INT >= 29 && getSystemService(android.app.role.RoleManager::class.java).isRoleHeld(android.app.role.RoleManager.ROLE_ASSISTANT)),
            "device" to "${Build.MANUFACTURER} ${Build.MODEL}",
            "android" to Build.VERSION.RELEASE,
            "sdk" to Build.VERSION.SDK_INT,
        )
    }

    /** The assistant finished while you were in another app: tell you, tap to read it. */
    private fun notifyReply(text: String) {
        val nm = getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(
            android.app.NotificationChannel("assistant", "Assistant replies", NotificationManager.IMPORTANCE_HIGH).apply {
                description = "When the Pasiphae Assistant finishes something you asked."
            },
        )
        val open = android.app.PendingIntent.getActivity(
            this, 3, Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
            android.app.PendingIntent.FLAG_IMMUTABLE,
        )
        val n = android.app.Notification.Builder(this, "assistant")
            .setSmallIcon(R.drawable.ic_stat_pasiphae)
            .setContentTitle("Pasiphae")
            .setContentText(text)
            .setStyle(android.app.Notification.BigTextStyle().bigText(text))
            .setContentIntent(open)
            .setAutoCancel(true)
            .build()
        try {
            nm.notify(REPLY_ID, n)
        } catch (e: SecurityException) {
            // No notification permission: the reply is still in the app.
        }
    }

    private fun notificationAccessGranted(): Boolean {
        val flat = Settings.Secure.getString(contentResolver, "enabled_notification_listeners") ?: return false
        return flat.contains(ComponentName(this, PasiphaeNotifications::class.java).flattenToString())
    }

    private fun apps(): List<Map<String, Any?>> {
        val overrides = Core.config.trustOverrides()
        val launchable = Apps.launchableFrom(packageManager)
        return launchable
            .filter { it.pkg != packageName }
            .sortedBy { it.label.lowercase() }
            .map {
                val locked = it.pkg in SafetyGate.ALWAYS_BLOCKED
                mapOf(
                    "label" to it.label,
                    "pkg" to it.pkg,
                    "level" to if (locked) Trust.BLOCKED.id else (overrides[it.pkg]?.id),
                    "locked" to locked,
                )
            }
    }
}
