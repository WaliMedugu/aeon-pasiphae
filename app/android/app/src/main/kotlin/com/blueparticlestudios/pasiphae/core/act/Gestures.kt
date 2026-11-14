package com.blueparticlestudios.pasiphae.core.act

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.graphics.Path
import com.blueparticlestudios.pasiphae.core.PasiphaeService
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlin.coroutines.resume

/** Raw touch input, used only when acting on the node directly isn't possible. */
class Gestures(private val svc: PasiphaeService) {

    suspend fun tap(x: Float, y: Float, holdMs: Long = 40): Boolean =
        stroke(Path().apply { moveTo(x, y) }, holdMs)

    suspend fun swipe(x1: Float, y1: Float, x2: Float, y2: Float, ms: Long = 250): Boolean =
        stroke(Path().apply { moveTo(x1, y1); lineTo(x2, y2) }, ms)

    private suspend fun stroke(path: Path, ms: Long): Boolean = suspendCancellableCoroutine { cont ->
        val gesture = GestureDescription.Builder()
            .addStroke(GestureDescription.StrokeDescription(path, 0, ms.coerceIn(1, 10_000)))
            .build()
        TouchWatcher.injecting(ms)
        val accepted = svc.dispatchGesture(gesture, object : AccessibilityService.GestureResultCallback() {
            override fun onCompleted(d: GestureDescription) { if (cont.isActive) cont.resume(true) }
            override fun onCancelled(d: GestureDescription) { if (cont.isActive) cont.resume(false) }
        }, null)
        if (!accepted && cont.isActive) cont.resume(false)
    }
}
