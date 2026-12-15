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
import com.blueparticlestudios.pasiphae.core.act.AssistIsland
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

    companion object {
        /** The Pasiphae app's channel while it's alive (for the island's buttons). */
        @Volatile var appChannel: java.lang.ref.WeakReference<MethodChannel?>? = null
    }

    /** The island's buttons, for a task the app started: they answer to the app. */
    private val appIsland: AssistIsland.Listener by lazy {
        val app = applicationContext
        fun toApp(method: String, arg: Any? = null) = appChannel?.get()?.invokeMethod(method, arg)
        fun openApp() = app.startActivity(
            android.content.Intent(app, MainActivity::class.java)
                .addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK or android.content.Intent.FLAG_ACTIVITY_REORDER_TO_FRONT),
        )
        object : AssistIsland.Listener {
            override fun onStop() { toApp("islandStop") }
            override fun onOpen() { AssistIsland.hide(); openApp() }
            override fun onClose() { toApp("islandClose"); AssistIsland.hide() }
            override fun onContinue() { toApp("islandContinue") }
            override fun onChoice(text: String) { toApp("islandChoice", text) }
            override fun onOther() { AssistIsland.hide(); openApp() }
        }
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private var core: MethodChannel? = null
    private var focus: android.media.AudioFocusRequest? = null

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

    // Pasiphae's own windows listen for themselves; the wake word steps aside.
    override fun onResume() {
        super.onResume()
        // Keep "Hey Pasiphae" running if it's on (Android needs the app visible to
        // start it), and paused while this window is open.
        if (getSharedPreferences("pasiphae", MODE_PRIVATE).getBoolean("wake_word", false)) {
            com.blueparticlestudios.pasiphae.core.wake.WakeWordService.uiOpen(this, true)
        }
    }

    override fun onPause() {
        if (getSharedPreferences("pasiphae", MODE_PRIVATE).getBoolean("wake_word", false)) {
            com.blueparticlestudios.pasiphae.core.wake.WakeWordService.uiOpen(this, false)
        }
        super.onPause()
    }

    /** The bar's engine outlives its window (a task keeps running): don't cut its calls off. */
    protected open val engineOutlivesActivity = false

    override fun onDestroy() {
        if (!engineOutlivesActivity) scope.cancel()
        super.onDestroy()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        core = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "pasiphae/core")
        // The app's own channel (not the power-button bar's): the island reports here
        // for tasks started inside the app.
        if (this::class == MainActivity::class) appChannel = java.lang.ref.WeakReference(core)
        core!!.setMethodCallHandler { call, result ->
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
            // A task started inside the app shows on the island too, above whatever app it's using.
            "island" -> {
                AssistIsland.raisedBy = "app"
                AssistIsland.appListener = appIsland
                val state = when (call.argument<String>("state")) {
                    "done" -> AssistIsland.State.DONE
                    "error" -> AssistIsland.State.ERROR
                    else -> AssistIsland.State.WORKING
                }
                result.success(
                    AssistIsland.show(
                        call.argument<String>("text").orEmpty(), state, 0,
                        log = call.argument<List<String>>("log") ?: emptyList(),
                        plan = call.argument<List<String>>("plan") ?: emptyList(),
                        canContinue = call.argument<Boolean>("canContinue") ?: false,
                        choices = call.argument<List<String>>("choices") ?: emptyList(),
                    ),
                )
            }
            "islandHide" -> {
                if (AssistIsland.raisedBy == "app") { AssistIsland.hide(); AssistIsland.releaseDriving() }
                result.success(null)
            }
            "openFilesAccessSettings" -> {
                val i = Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION, Uri.parse("package:$packageName"))
                try { startActivity(i) } catch (e: Exception) { startActivity(Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION)) }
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
            // Calls, music and silent mode: so the mic and the voice behave.
            "audioState" -> result.success(audioState())
            "audioFocus" -> result.success(requestFocus(call.argument<String>("kind") ?: "listen"))
            "audioRelease" -> { releaseFocus(); result.success(null) }
            "setWakeWord" -> {
                val on = call.argument<Boolean>("enabled") == true
                getSharedPreferences("pasiphae", MODE_PRIVATE).edit().putBoolean("wake_word", on).apply()
                if (on) com.blueparticlestudios.pasiphae.core.wake.WakeWordService.start(this) else com.blueparticlestudios.pasiphae.core.wake.WakeWordService.stop(this)
                result.success(null)
            }
            "notifyReply" -> { notifyReply(call.argument<String>("text").orEmpty()); result.success(null) }
            "setPaused" -> { Core.setPaused(call.argument<Boolean>("paused") == true); result.success(null) }
            "halt" -> { Core.halt(); result.success(null) }
            "clearHalt" -> { Core.clearHalt(); result.success(null) }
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
            "filesAccess" to android.os.Environment.isExternalStorageManager(),
            "notificationsAllowed" to nm.areNotificationsEnabled(),
            "notificationPermission" to (Build.VERSION.SDK_INT < 33 || checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED),
            "defaultTrust" to Core.config.defaultTrust.id,
            "pendingApprovals" to Core.approvals.list().size,
            "wakeWord" to getSharedPreferences("pasiphae", MODE_PRIVATE).getBoolean("wake_word", false),
            "assistantRole" to (Build.VERSION.SDK_INT >= 29 && getSystemService(android.app.role.RoleManager::class.java).isRoleHeld(android.app.role.RoleManager.ROLE_ASSISTANT)),
            "device" to "${Build.MANUFACTURER} ${Build.MODEL}",
            "android" to Build.VERSION.RELEASE,
            "sdk" to Build.VERSION.SDK_INT,
        )
    }

    /** The assistant finished while you were in another app: tell you, tap to read it. */
    private fun notifyReply(text: String) = com.blueparticlestudios.pasiphae.core.notify.ReplyNotifier.show(this, text)

    private fun audioState(): Map<String, Any> {
        val am = getSystemService(android.media.AudioManager::class.java)
        val outputs = am.getDevices(android.media.AudioManager.GET_DEVICES_OUTPUTS)
        val headphones = outputs.any {
            it.type in setOf(
                android.media.AudioDeviceInfo.TYPE_WIRED_HEADPHONES, android.media.AudioDeviceInfo.TYPE_WIRED_HEADSET,
                android.media.AudioDeviceInfo.TYPE_BLUETOOTH_A2DP, android.media.AudioDeviceInfo.TYPE_BLE_HEADSET,
                android.media.AudioDeviceInfo.TYPE_USB_HEADSET,
            )
        }
        return mapOf(
            // A phone call or a WhatsApp/Meet call: don't open the mic or talk over it.
            "inCall" to (am.mode == android.media.AudioManager.MODE_IN_CALL || am.mode == android.media.AudioManager.MODE_IN_COMMUNICATION || am.mode == android.media.AudioManager.MODE_RINGTONE),
            "silent" to (am.ringerMode != android.media.AudioManager.RINGER_MODE_NORMAL),
            "headphones" to headphones,
            "musicActive" to am.isMusicActive,
        )
    }

    /**
     * listen: music/video pause while you talk (resume after). speak: they dip
     * under Pasiphae's voice. Losing focus (a call coming in) tells Flutter.
     */
    private fun requestFocus(kind: String): Boolean {
        val am = getSystemService(android.media.AudioManager::class.java)
        releaseFocus()
        val req = android.media.AudioFocusRequest.Builder(
            if (kind == "speak") android.media.AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK else android.media.AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE,
        )
            .setAudioAttributes(
                android.media.AudioAttributes.Builder()
                    .setUsage(android.media.AudioAttributes.USAGE_ASSISTANT)
                    .setContentType(android.media.AudioAttributes.CONTENT_TYPE_SPEECH)
                    .build(),
            )
            .setOnAudioFocusChangeListener { change ->
                if (change == android.media.AudioManager.AUDIOFOCUS_LOSS || change == android.media.AudioManager.AUDIOFOCUS_LOSS_TRANSIENT) {
                    runOnUiThread { core?.invokeMethod("audioFocusLost", null) }
                }
            }
            .build()
        focus = req
        return am.requestAudioFocus(req) == android.media.AudioManager.AUDIOFOCUS_REQUEST_GRANTED
    }

    private fun releaseFocus() {
        val req = focus ?: return
        focus = null
        getSystemService(android.media.AudioManager::class.java).abandonAudioFocusRequest(req)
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
