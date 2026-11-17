package com.blueparticlestudios.pasiphae.core.act

import android.accessibilityservice.AccessibilityService
import android.graphics.Bitmap
import android.view.Display
import com.blueparticlestudios.pasiphae.core.PasiphaeService
import com.blueparticlestudios.pasiphae.core.StepError
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import java.io.ByteArrayOutputStream
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/**
 * The slow path. Only for screens the tree can't describe (games, canvas,
 * image-only UIs). Downscaled JPEG to keep Claude's token cost low.
 * Android rate-limits accessibility screenshots (roughly 3 per second).
 */
object Screenshots {
    /** When the service last asked for one (Android allows ~3 a second, shared with the island's glass). */
    @Volatile var lastAt = 0L

    suspend fun capture(svc: PasiphaeService, maxSide: Int, quality: Int): ByteArray {
        val bitmap = grab(svc)
        return withContext(Dispatchers.Default) {
            val scale = maxSide.toFloat() / maxOf(bitmap.width, bitmap.height)
            val scaled = if (scale < 1f) {
                Bitmap.createScaledBitmap(bitmap, (bitmap.width * scale).toInt(), (bitmap.height * scale).toInt(), true)
            } else bitmap
            ByteArrayOutputStream().use { out ->
                scaled.compress(Bitmap.CompressFormat.JPEG, quality.coerceIn(20, 95), out)
                if (scaled !== bitmap) scaled.recycle()
                bitmap.recycle()
                out.toByteArray()
            }
        }
    }

    private suspend fun grab(svc: PasiphaeService): Bitmap {
        // Leave room after the island's last glass capture so this one isn't refused.
        val wait = 360 - (android.os.SystemClock.uptimeMillis() - lastAt)
        if (wait > 0) kotlinx.coroutines.delay(wait)
        lastAt = android.os.SystemClock.uptimeMillis()
        return grabNow(svc)
    }

    private suspend fun grabNow(svc: PasiphaeService): Bitmap = suspendCancellableCoroutine { cont ->
        svc.takeScreenshot(Display.DEFAULT_DISPLAY, svc.mainExecutor, object : AccessibilityService.TakeScreenshotCallback {
            override fun onSuccess(result: AccessibilityService.ScreenshotResult) {
                val hw = result.hardwareBuffer
                val software = Bitmap.wrapHardwareBuffer(hw, result.colorSpace)?.copy(Bitmap.Config.ARGB_8888, false)
                hw.close()
                if (!cont.isActive) return
                if (software == null) cont.resumeWithException(StepError("SCREENSHOT_FAILED", "Could not read the screenshot buffer"))
                else cont.resume(software)
            }

            override fun onFailure(errorCode: Int) {
                if (!cont.isActive) return
                val why = when (errorCode) {
                    AccessibilityService.ERROR_TAKE_SCREENSHOT_INTERVAL_TIME_SHORT -> "too soon after the last one; wait ~350 ms"
                    AccessibilityService.ERROR_TAKE_SCREENSHOT_SECURE_WINDOW -> "this app blocks screenshots (secure window); the tree still works"
                    else -> "error $errorCode"
                }
                cont.resumeWithException(StepError("SCREENSHOT_FAILED", "Screenshot failed: $why"))
            }
        })
    }
}
