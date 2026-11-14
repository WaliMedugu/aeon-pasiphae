package com.blueparticlestudios.pasiphae

import io.flutter.embedding.android.FlutterActivityLaunchConfigs.BackgroundMode

/**
 * Long-press the power button (with Pasiphae as the phone's digital assistant):
 * a see-through sheet over whatever you're doing, listening right away. It runs
 * the `assistMain` Dart entrypoint and shares MainActivity's bridge to the core.
 */
class AssistActivity : MainActivity() {
    override fun getDartEntrypointFunctionName() = "assistMain"

    override fun getBackgroundMode() = BackgroundMode.transparent

    // A fresh engine each time; never reuse the main app's.
    override fun shouldAttachEngineToActivity() = true
}
