package com.blueparticlestudios.pasiphae.core

import android.app.Activity
import android.app.KeyguardManager
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.hardware.biometrics.BiometricManager.Authenticators
import android.hardware.biometrics.BiometricPrompt
import android.os.Bundle
import android.os.CancellationSignal
import android.util.TypedValue
import android.view.Gravity
import android.view.WindowManager
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import com.blueparticlestudios.pasiphae.core.safety.Approvals

/**
 * The on-phone "yes/no". Native (no Flutter) so it works even when the app UI
 * isn't running. Approving needs your fingerprint/face/PIN when the phone has a
 * screen lock, so someone holding an unlocked phone can't wave things through
 * without you.
 */
class ApprovalActivity : Activity() {

    private var approvalId: String? = null
    private var glass: com.blueparticlestudios.pasiphae.core.act.GlassCard? = null

    override fun onResume() {
        super.onResume()
        val svc = PasiphaeService.instance
        val g = glass
        if (svc != null && g != null) com.blueparticlestudios.pasiphae.core.act.LiquidGlass.start(svc, "approval") { g.postInvalidate() }
    }

    override fun onPause() {
        com.blueparticlestudios.pasiphae.core.act.LiquidGlass.stop("approval")
        super.onPause()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        Core.init(this)
        setShowWhenLocked(true)
        setTurnScreenOn(true)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        setFinishOnTouchOutside(false)
        render()
    }

    override fun onNewIntent(intent: android.content.Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        render()
    }

    private fun render() {
        approvalId = intent.getStringExtra(EXTRA_ID)
        val p = approvalId?.let { Core.approvals.get(it) }
        if (p == null) {
            finish()
            return
        }
        // Same "Orbit" language as the app: deep space, glass, one violet accent.
        val ink = Color.parseColor("#F3F0FF")
        val soft = Color.parseColor("#B4AED1")
        val violet = Color.parseColor("#9B8CFF")
        val amber = Color.parseColor("#FFB547")
        val space = Color.parseColor("#06050C")
        val signIn = p.kind == Approvals.Kind.SIGN_IN
        val accent = if (signIn) violet else amber

        window.setBackgroundDrawable(android.graphics.drawable.ColorDrawable(Color.TRANSPARENT))
        window.setDimAmount(0.45f)
        // The same liquid glass as the island and the bar.
        val root = com.blueparticlestudios.pasiphae.core.act.GlassCard(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(24), dp(26), dp(24), dp(20))
            cornerRadius = dp(28).toFloat()
            dense = true
        }
        glass = root
        val header = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL }
        header.addView(android.widget.ImageView(this).apply {
            setImageResource(com.blueparticlestudios.pasiphae.R.drawable.ic_stat_pasiphae)
            setColorFilter(accent)
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(Color.argb(36, Color.red(accent), Color.green(accent), Color.blue(accent)))
            }
            setPadding(dp(8), dp(8), dp(8), dp(8))
            layoutParams = LinearLayout.LayoutParams(dp(40), dp(40))
        })
        header.addView(TextView(this).apply {
            text = if (signIn) "NEW CONNECTION" else "NEEDS YOUR OK"
            setTextColor(accent)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 11f)
            letterSpacing = 0.18f
            typeface = Typeface.DEFAULT_BOLD
            setPadding(dp(12), 0, 0, 0)
        })
        root.addView(header)
        root.addView(TextView(this).apply {
            text = p.title
            setTextColor(ink)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 22f)
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            letterSpacing = -0.01f
            setPadding(0, dp(18), 0, dp(10))
        })
        root.addView(TextView(this).apply {
            text = p.detail
            setTextColor(soft)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
            setLineSpacing(0f, 1.15f)
            setPadding(0, 0, 0, dp(24))
        })
        fun pill(label: String, filled: Boolean, onClick: () -> Unit) = Button(this).apply {
            text = label
            isAllCaps = false
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 16f)
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            setTextColor(if (filled) space else soft)
            stateListAnimator = null
            background = GradientDrawable().apply {
                cornerRadius = dp(28).toFloat()
                if (filled) setColor(accent) else { setColor(Color.TRANSPARENT); setStroke(dp(1), Color.argb(46, 255, 255, 255)) }
            }
            layoutParams = LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, dp(54)).apply { topMargin = dp(10) }
            setOnClickListener { onClick() }
        }
        root.addView(pill("Approve", filled = true) { confirmThenApprove() })
        root.addView(pill("Deny", filled = false) { decide(false) })
        setContentView(root)
        window.setLayout((resources.displayMetrics.widthPixels * 0.9).toInt(), WindowManager.LayoutParams.WRAP_CONTENT)
    }

    private fun confirmThenApprove() {
        val keyguard = getSystemService(KeyguardManager::class.java)
        if (!keyguard.isDeviceSecure) {
            decide(true) // no screen lock set: nothing to verify against
            return
        }
        BiometricPrompt.Builder(this)
            .setTitle("Confirm it's you")
            .setSubtitle("Approve this Pasiphae request")
            .setAllowedAuthenticators(Authenticators.BIOMETRIC_STRONG or Authenticators.DEVICE_CREDENTIAL)
            .build()
            .authenticate(CancellationSignal(), mainExecutor, object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) = decide(true)
            })
    }

    private fun decide(approved: Boolean) {
        approvalId?.let { Core.approvals.resolve(it, approved) }
        // More waiting? Show the next one instead of closing.
        val next = Core.approvals.list().firstOrNull()
        if (next != null) {
            intent.putExtra(EXTRA_ID, next.id)
            render()
        } else {
            finish()
        }
    }

    private fun dp(v: Int) = (v * resources.displayMetrics.density).toInt()

    companion object {
        const val EXTRA_ID = "approval_id"
    }
}
