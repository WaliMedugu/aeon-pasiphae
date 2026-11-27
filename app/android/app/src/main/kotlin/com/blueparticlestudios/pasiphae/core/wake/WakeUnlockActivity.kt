package com.blueparticlestudios.pasiphae.core.wake

import android.app.Activity
import android.app.KeyguardManager
import android.content.Intent
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import com.blueparticlestudios.pasiphae.AssistActivity

/**
 * "Hey Pasiphae" heard while the phone is locked: an empty, see-through window
 * that lights the screen and asks for the unlock. Once you're in, it opens the
 * glass bar and goes away. No microphone here; give up after half a minute.
 */
class WakeUnlockActivity : Activity() {
    private val giveUp = Handler(Looper.getMainLooper())

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setShowWhenLocked(true)
        setTurnScreenOn(true)
        val km = getSystemService(KeyguardManager::class.java)
        if (!km.isKeyguardLocked) { openBar(); return }
        km.requestDismissKeyguard(this, object : KeyguardManager.KeyguardDismissCallback() {
            override fun onDismissSucceeded() = openBar()
            override fun onDismissCancelled() = finish()
            override fun onDismissError() = finish()
        })
        giveUp.postDelayed({ if (!isFinishing) finish() }, 30_000)
    }

    private fun openBar() {
        startActivity(Intent(this, AssistActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT))
        finish()
    }

    override fun onDestroy() {
        giveUp.removeCallbacksAndMessages(null)
        super.onDestroy()
    }
}
