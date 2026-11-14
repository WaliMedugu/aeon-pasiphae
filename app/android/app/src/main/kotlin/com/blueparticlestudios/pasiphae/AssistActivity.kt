package com.blueparticlestudios.pasiphae

import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Bundle
import android.view.Gravity
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivityLaunchConfigs.BackgroundMode

/**
 * Long-press the power button (with Pasiphae as the phone's digital assistant):
 * a floating glass bar over whatever you're doing, listening right away.
 *
 * The glass is real: the window is only as big as the bar, and Android's
 * compositor blurs the actual app behind it (cross-window blur, Android 12+).
 * Flutter then paints the light on top: rim, highlight, inner glow. It runs the
 * `assistMain` Dart entrypoint and shares MainActivity's bridge to the core.
 */
class AssistActivity : MainActivity() {
    override fun getDartEntrypointFunctionName() = "assistMain"

    override fun getBackgroundMode() = BackgroundMode.transparent

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val dm = resources.displayMetrics
        fun dp(v: Int) = (v * dm.density).toInt()

        window.setGravity(Gravity.BOTTOM)
        window.setLayout(dm.widthPixels - dp(20), dp(84))
        window.attributes = window.attributes.apply { y = dp(16) }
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
    }
}
