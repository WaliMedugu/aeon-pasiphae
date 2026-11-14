package com.blueparticlestudios.pasiphae

import android.animation.ValueAnimator
import android.content.Intent
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Bundle
import android.view.Gravity
import android.view.WindowInsets
import android.view.WindowManager
import android.view.animation.PathInterpolator
import com.blueparticlestudios.pasiphae.core.act.AssistIsland
import io.flutter.embedding.android.FlutterActivityLaunchConfigs.BackgroundMode
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Long-press the power button (with Pasiphae as the phone's digital assistant):
 * a floating glass bar over whatever you're doing, listening right away.
 *
 * The glass is real: the window is only as big as the bar, and Android's
 * compositor blurs the actual app behind it (cross-window blur, Android 12+).
 * After you send, the bar hands over to [AssistIsland] (a pill at the top that
 * stays above any app) and steps behind; tapping the pill brings the bar back
 * with the reply. Runs the `assistMain` Dart entrypoint.
 */
class AssistActivity : MainActivity() {
    private var sheet: MethodChannel? = null
    private var heightAnim: ValueAnimator? = null
    private var lift = 0

    override fun getDartEntrypointFunctionName() = "assistMain"

    override fun getBackgroundMode() = BackgroundMode.transparent

    private fun dp(v: Int) = (v * resources.displayMetrics.density).toInt()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val dm = resources.displayMetrics
        window.setGravity(Gravity.BOTTOM)
        window.setLayout(dm.widthPixels - dp(20), dp(BAR_DP))
        window.attributes = window.attributes.apply { y = dp(BOTTOM_DP) }
        window.clearFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND)

        // The glass body. Its outline is also where the blur is clipped.
        val blurs = Build.VERSION.SDK_INT >= 31 && windowManager.isCrossWindowBlurEnabled
        window.setBackgroundDrawable(
            GradientDrawable().apply {
                cornerRadius = dp(32).toFloat()
                // Clear where the system blurs; smoky where it can't (battery saver, older phones).
                setColor(if (blurs) 0x2E15151B else 0xE6121216.toInt())
            },
        )
        if (Build.VERSION.SDK_INT >= 31) window.setBackgroundBlurRadius(dp(26))
        setFinishOnTouchOutside(true)

        // Typing: lift the bar above the keyboard by exactly the overlap, and
        // settle back when the keyboard goes away.
        if (Build.VERSION.SDK_INT >= 30) {
            window.decorView.setOnApplyWindowInsetsListener { v, insets ->
                val visible = insets.isVisible(WindowInsets.Type.ime())
                val overlap = insets.getInsets(WindowInsets.Type.ime()).bottom
                val next = if (!visible) 0 else lift + overlap
                if (next != lift) {
                    lift = next
                    window.attributes = window.attributes.apply { y = dp(BOTTOM_DP) + lift }
                }
                v.onApplyWindowInsets(insets)
            }
        }

        AssistIsland.listener = object : AssistIsland.Listener {
            override fun onStop() { sheet?.invokeMethod("stop", null) }
            override fun onOpen() {
                AssistIsland.hide()
                startActivity(Intent(this@AssistActivity, AssistActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT))
                sheet?.invokeMethod("open", null)
            }
            override fun onClose() {
                AssistIsland.hide()
                finishAndRemoveTask()
            }
        }
    }

    /** Turned the phone: the bar re-fits the new width. */
    override fun onConfigurationChanged(newConfig: android.content.res.Configuration) {
        super.onConfigurationChanged(newConfig)
        window.setLayout(resources.displayMetrics.widthPixels - dp(20), window.attributes.height)
    }

    override fun onDestroy() {
        AssistIsland.hide()
        AssistIsland.listener = null
        super.onDestroy()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        sheet = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "pasiphae/sheet").also {
            it.setMethodCallHandler { call, result ->
                when (call.method) {
                    // Hand over to the island and step behind your app so Pasiphae can work there.
                    "island" -> {
                        val text = call.argument<String>("text").orEmpty()
                        val state = when (call.argument<String>("state")) {
                            "done" -> AssistIsland.State.DONE
                            "error" -> AssistIsland.State.ERROR
                            else -> AssistIsland.State.WORKING
                        }
                        result.success(AssistIsland.show(text, state, window.attributes.y + window.attributes.height))
                    }
                    "toBack" -> { moveTaskToBack(true); result.success(null) }
                    // Back over your app (after a spoken answer, to hear your reply).
                    "front" -> {
                        AssistIsland.hide()
                        startActivity(Intent(this, AssistActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT))
                        result.success(null)
                    }
                    "openApp" -> {
                        startActivity(Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT))
                        if (!AssistIsland.showing) finishAndRemoveTask() else moveTaskToBack(true)
                        result.success(null)
                    }
                    // Grow or shrink the bar (a reply needs room).
                    "size" -> { setHeight(dp(call.argument<Int>("h") ?: BAR_DP)); result.success(null) }
                    "close" -> {
                        AssistIsland.hide()
                        finishAndRemoveTask()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    private fun setHeight(target: Int) {
        heightAnim?.cancel()
        val from = window.attributes.height
        if (from == target) return
        heightAnim = ValueAnimator.ofInt(from, target).apply {
            duration = 320
            interpolator = PathInterpolator(0.2f, 0f, 0f, 1f)
            addUpdateListener { window.setLayout(window.attributes.width, it.animatedValue as Int) }
            start()
        }
    }

    private companion object {
        const val BAR_DP = 84
        const val BOTTOM_DP = 16
    }
}
