package com.blueparticlestudios.pasiphae

import android.animation.ValueAnimator
import android.content.Context
import android.content.Intent
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Bundle
import android.view.Gravity
import android.view.MotionEvent
import android.view.WindowInsets
import android.view.WindowManager
import android.view.animation.PathInterpolator
import com.blueparticlestudios.pasiphae.core.act.AssistIsland
import com.blueparticlestudios.pasiphae.core.act.GlassCard
import com.blueparticlestudios.pasiphae.core.act.LiquidGlass
import io.flutter.FlutterInjector
import io.flutter.embedding.android.FlutterActivityLaunchConfigs.BackgroundMode
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference

/**
 * Long-press the power button (with Pasiphae as the phone's digital assistant):
 * a floating glass bar over whatever you're doing, listening right away.
 *
 * The glass is real: the window is only as big as the bar, and Android's
 * compositor blurs the actual app behind it (cross-window blur, Android 12+).
 * After you send, the bar hands over to [AssistIsland] (a pill at the top that
 * stays above any app) and steps behind.
 *
 * The bar's Dart side runs in [SheetEngine], which outlives this window: Android
 * may close the window in the background (low memory), but the task, its
 * progress and the island carry on, and the bar reattaches when it comes back.
 */
class AssistActivity : MainActivity() {
    private var heightAnim: ValueAnimator? = null

    override val engineOutlivesActivity = true

    override fun getDartEntrypointFunctionName() = "assistMain"

    override fun getBackgroundMode() = BackgroundMode.transparent

    override fun provideFlutterEngine(context: Context): FlutterEngine = SheetEngine.get(context)

    override fun shouldDestroyEngineWithHost() = false

    private fun dp(v: Int) = (v * resources.displayMetrics.density).toInt()

    private var glass: GlassCard? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        SheetEngine.activity = WeakReference(this)
        val dm = resources.displayMetrics
        // The bar IS the island: it opens where the island lives (top centre),
        // and grows down for a reply; the keyboard stays clear below it.
        window.setGravity(Gravity.TOP or Gravity.CENTER_HORIZONTAL)
        window.setLayout(dm.widthPixels - dp(24), dp(BAR_DP))
        window.attributes = window.attributes.apply { y = AssistIsland.topY(this@AssistActivity) }
        window.clearFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND)
        window.setBackgroundDrawable(android.graphics.drawable.ColorDrawable(0))
        // A tap outside never ends a run: the bar asks Dart, which folds back into
        // the island while it's working and only closes when nothing is running.
        setFinishOnTouchOutside(false)

        // The same liquid glass as the island, drawn natively behind the Flutter UI.
        val content = findViewById<android.widget.FrameLayout>(android.R.id.content)
        com.blueparticlestudios.pasiphae.core.act.Vellum.sync(this)
        glass = GlassCard(this).apply { cornerRadius = dp(BAR_DP).toFloat() / 2f }
        content.addView(glass, 0, android.widget.FrameLayout.LayoutParams(-1, -1))
    }

    override fun onResume() {
        super.onResume()
        // Locked phone: the bar can't show over the lock screen, and it must never
        // sit unseen behind it with the microphone on. Close instead.
        if (getSystemService(android.app.KeyguardManager::class.java).isKeyguardLocked) {
            SheetEngine.toDart("locked")
            finishAndRemoveTask()
            return
        }
        val svc = com.blueparticlestudios.pasiphae.core.PasiphaeService.instance
        val g = glass
        if (svc != null && g != null) LiquidGlass.start(svc, "bar") { g.postInvalidate() }
        wakeWordUi(true)
    }

    /** The bar listens itself: "Hey Pasiphae" lets go of the mic while it's up. */
    private fun wakeWordUi(open: Boolean) {
        if (getSharedPreferences("pasiphae", MODE_PRIVATE).getBoolean("wake_word", false)) {
            com.blueparticlestudios.pasiphae.core.wake.WakeWordService.uiOpen(this, open)
        }
    }

    override fun onPause() {
        wakeWordUi(false)
        LiquidGlass.stop("bar")
        super.onPause()
    }

    /** Where the island rises from (it now opens in place, where the bar was). */
    fun barTopFromBottom() = 0

    /** Touched outside the bar: let Dart decide (fold to the island, or close). */
    override fun onTouchEvent(event: MotionEvent): Boolean {
        if (event.action == MotionEvent.ACTION_UP) {
            val v = window.decorView
            val outside = event.x < 0 || event.y < 0 || event.x > v.width || event.y > v.height
            if (outside) {
                SheetEngine.toDart("outside")
                return true
            }
        }
        return super.onTouchEvent(event)
    }

    @Deprecated("Back gesture: same as touching outside")
    override fun onBackPressed() = SheetEngine.toDart("outside")

    /** Turned the phone: the bar re-fits the new width. */
    override fun onConfigurationChanged(newConfig: android.content.res.Configuration) {
        super.onConfigurationChanged(newConfig)
        window.setLayout(resources.displayMetrics.widthPixels - dp(20), window.attributes.height)
    }

    override fun onDestroy() {
        // The island stays: the task goes on without this window.
        if (SheetEngine.activity?.get() === this) SheetEngine.activity = null
        super.onDestroy()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        SheetEngine.activity = WeakReference(this)
    }

    fun setHeight(target: Int) {
        heightAnim?.cancel()
        val from = window.attributes.height
        if (from == target) return
        // A single line keeps the pill shape; taller (a reply) eases into a card.
        glass?.cornerRadius = if (target <= dp(BAR_DP)) dp(BAR_DP) / 2f else dp(30).toFloat()
        glass?.dense = target > dp(BAR_DP)
        heightAnim = ValueAnimator.ofInt(from, target).apply {
            duration = 320
            interpolator = PathInterpolator(0.2f, 0f, 0f, 1f)
            addUpdateListener { window.setLayout(window.attributes.width, it.animatedValue as Int) }
            start()
        }
    }

    /** Opened again while alive: take the new intent (it may ask for typing mode). */
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
    }

    companion object {
        /** Intent extra: "type" opens the bar with the keyboard and no microphone. */
        const val EXTRA_MODE = "mode"
        const val BAR_DP = 64
        const val BOTTOM_DP = 16
    }
}

/**
 * The bar's Flutter engine, kept for the life of the app process (which
 * Pasiphae's accessibility service keeps alive). Owns the "pasiphae/sheet"
 * channel and the island, so both work with or without the bar's window.
 */
object SheetEngine {
    private var engine: FlutterEngine? = null
    private var channel: MethodChannel? = null
    private lateinit var app: Context
    var activity: WeakReference<AssistActivity>? = null

    private val bar get() = activity?.get()?.takeIf { !it.isFinishing && !it.isDestroyed }

    fun get(context: Context): FlutterEngine {
        engine?.let { return it }
        app = context.applicationContext
        val loader = FlutterInjector.instance().flutterLoader()
        loader.startInitialization(app)
        loader.ensureInitializationComplete(app, null)
        val e = FlutterEngine(app)
        channel = MethodChannel(e.dartExecutor.binaryMessenger, "pasiphae/sheet").also { it.setMethodCallHandler(::handle) }
        e.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint(loader.findAppBundlePath(), "assistMain"))
        engine = e
        AssistIsland.listener = object : AssistIsland.Listener {
            override fun onStop() = toDart("stop")
            override fun onOpen() {
                AssistIsland.hide()
                showBar()
                toDart("open")
            }
            override fun onClose() {
                toDart("hush")
                AssistIsland.hide()
                bar?.finishAndRemoveTask()
            }
            override fun onContinue() = toDart("continue")
            override fun onChoice(text: String) {
                channel?.invokeMethod("choice", text)
            }
            override fun onOther() {
                AssistIsland.hide()
                showBar()
                toDart("other")
            }
        }
        return e
    }

    /**
     * Start the bar's engine ahead of time, so the first long-press after a
     * restart opens and listens at once instead of waiting for Flutter to boot.
     * Only when Pasiphae is the phone's assistant (otherwise the bar never opens).
     */
    fun warm(context: Context) {
        if (engine != null) return
        val roles = context.getSystemService(android.app.role.RoleManager::class.java)
        if (!roles.isRoleHeld(android.app.role.RoleManager.ROLE_ASSISTANT)) return
        try { get(context) } catch (_: Exception) {}
    }

    fun toDart(method: String) {
        channel?.invokeMethod(method, null)
    }

    private fun showBar() {
        app.startActivity(Intent(app, AssistActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT))
    }

    private fun handle(call: io.flutter.plugin.common.MethodCall, result: MethodChannel.Result) {
        val dm = app.resources.displayMetrics
        when (call.method) {
            // Hand over to the island and step behind your app so Pasiphae can work there.
            "island" -> {
                AssistIsland.raisedBy = "sheet"
                val text = call.argument<String>("text").orEmpty()
                val state = when (call.argument<String>("state")) {
                    "done" -> AssistIsland.State.DONE
                    "error" -> AssistIsland.State.ERROR
                    else -> AssistIsland.State.WORKING
                }
                val from = 0 // the island opens in place, where the bar sits
                result.success(
                    AssistIsland.show(
                        text,
                        state,
                        from,
                        log = call.argument<List<String>>("log") ?: emptyList(),
                        plan = call.argument<List<String>>("plan") ?: emptyList(),
                        canContinue = call.argument<Boolean>("canContinue") ?: false,
                        choices = call.argument<List<String>>("choices") ?: emptyList(),
                    ),
                )
            }
            "toBack" -> { bar?.moveTaskToBack(true); result.success(null) }
            // Is the bar's window on screen? (The engine also runs, warm, without one.)
            "hasBar" -> result.success(bar != null)
            // How the bar was opened: "type" (keyboard, no microphone) or "voice". Read once.
            "openMode" -> {
                val i = bar?.intent
                val mode = i?.getStringExtra(AssistActivity.EXTRA_MODE) ?: "voice"
                i?.removeExtra(AssistActivity.EXTRA_MODE)
                result.success(mode)
            }
            // Back over your app (after a spoken answer, to hear your reply).
            "front" -> {
                AssistIsland.hide()
                AssistIsland.releaseDriving()
                showBar()
                result.success(null)
            }
            "openApp" -> {
                app.startActivity(Intent(app, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT))
                bar?.let { if (!AssistIsland.showing) it.finishAndRemoveTask() else it.moveTaskToBack(true) }
                result.success(null)
            }
            // Grow or shrink the bar (a reply needs room).
            "size" -> {
                bar?.setHeight(((call.argument<Int>("h") ?: AssistActivity.BAR_DP) * dm.density).toInt())
                result.success(null)
            }
            "close" -> {
                AssistIsland.hide()
                AssistIsland.releaseDriving()
                bar?.finishAndRemoveTask()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }
}
