package com.blueparticlestudios.pasiphae.core.safety

import com.blueparticlestudios.pasiphae.core.StepError
import com.blueparticlestudios.pasiphae.core.norm
import com.blueparticlestudios.pasiphae.core.store.Config
import com.blueparticlestudios.pasiphae.core.store.Trust
import kotlinx.coroutines.delay
import kotlin.random.Random

/**
 * Your rules, enforced on the phone. Neither the relay nor Claude can bypass
 * them: everything Claude does passes through here first.
 *
 *  - Paused: nothing runs.
 *  - Blocked apps: invisible and untouchable (always: Pasiphae itself, Claude,
 *    password managers and authenticators; plus any app you block).
 *  - Read-only apps: look and scroll only.
 *  - Sends (send/post/reply/delete/pay…): "Ask" apps need your approval on the
 *    phone; every app gets human pacing, a rate limit and a duplicate guard.
 */
class SafetyGate(private val config: Config, private val approvals: Approvals) {

    fun level(pkg: String?): Trust = when {
        pkg == null -> config.defaultTrust
        pkg in ALWAYS_BLOCKED -> Trust.BLOCKED
        else -> config.trustOverrides()[pkg] ?: config.defaultTrust
    }

    fun isAlwaysBlocked(pkg: String) = pkg in ALWAYS_BLOCKED

    fun requireActive() {
        if (config.paused) throw StepError("PAUSED", "The user paused Pasiphae on the phone. Ask them to resume it; don't retry.")
    }

    fun requireVisible(pkg: String?) {
        if (level(pkg) == Trust.BLOCKED) throw StepError("BLOCKED", "Pasiphae is not allowed to use ${pkg ?: "this app"}. Ask the user to do this step.")
    }

    /** Taps, typing, swipes. Scrolling and reading stay allowed in read-only apps. */
    fun requireCanAct(pkg: String?) {
        when (level(pkg)) {
            Trust.BLOCKED -> requireVisible(pkg)
            Trust.READ_ONLY -> throw StepError("READ_ONLY", "${pkg ?: "This app"} is read-only for Pasiphae: it can look and scroll but not tap or type.")
            else -> Unit
        }
    }

    /** Heuristic: does tapping this look irreversible? Unsure → treat as a send. */
    fun looksLikeSend(label: String?, viewId: String?): Boolean {
        val words = listOfNotNull(label, viewId?.replace('_', ' ')).joinToString(" ")
        return SEND_WORDS.containsMatchIn(words)
    }

    private val sends = ArrayDeque<Pair<String, Long>>()
    private val sentText = HashMap<String, Pair<String, Long>>()

    /**
     * Call before an irreversible action. Suspends for pacing or for your approval.
     * @return how it was allowed ("trusted" / "approved on phone"), for the audit log.
     */
    suspend fun allowSend(pkg: String, appLabel: String, what: String, text: String?, allowDuplicate: Boolean, said: String? = null): String {
        requireActive()
        requireCanAct(pkg)
        val now = System.currentTimeMillis()

        if (!allowDuplicate && !text.isNullOrBlank()) {
            sentText[pkg]?.let { (prev, at) ->
                if (norm(prev) == norm(text) && now - at < DUPLICATE_WINDOW_MS) {
                    throw StepError(
                        "DUPLICATE",
                        "The same text was already sent in $appLabel ${(now - at) / 1000}s ago. If a repeat is really intended, add \"allow_duplicate\": true.",
                    )
                }
            }
        }

        synchronized(sends) {
            while (sends.isNotEmpty() && now - sends.first().second > 60_000) sends.removeFirst()
            if (sends.count { it.first == pkg } >= MAX_SENDS_PER_APP_MIN) {
                throw StepError("RATE_LIMITED", "Already $MAX_SENDS_PER_APP_MIN sends in $appLabel this minute. Wait, or ask the user.")
            }
            if (sends.size >= MAX_SENDS_PER_MIN) throw StepError("RATE_LIMITED", "Too many sends this minute across apps. Wait.")
        }

        val how = when (level(pkg)) {
            Trust.TRUSTED -> "trusted"
            // You dictated these exact words to your own assistant: that's your OK.
            else -> if (saidIt(said, text)) "you asked for it" else {
                val preview = text?.let { "\n\n“${it.take(400)}”" } ?: ""
                val ok = approvals.awaitAction("Let Claude $what in $appLabel?", "Claude wants to $what.$preview", APPROVAL_TIMEOUT_MS)
                if (!ok) throw StepError("NEEDS_APPROVAL", "The user didn't approve \"$what\" in $appLabel on the phone (denied or no answer). Don't retry unless they ask.")
                "approved on phone"
            }
        }

        // Human rhythm between sends in the same app (also keeps anti-spam systems calm).
        val last = synchronized(sends) { sends.lastOrNull { it.first == pkg }?.second }
        if (last != null) {
            val wait = MIN_GAP_MS + Random.nextLong(GAP_JITTER_MS) - (System.currentTimeMillis() - last)
            if (wait > 0) delay(wait)
        }
        return how
    }

    /** The text being sent appears in what you yourself asked for. */
    private fun saidIt(said: String?, text: String?): Boolean {
        fun loose(s: String?) = (s ?: "").lowercase().replace(Regex("[^\\p{L}\\p{N}\\s]"), " ").replace(Regex("\\s+"), " ").trim()
        val t = loose(text)
        return t.isNotEmpty() && " ${loose(said)} ".contains(" $t ")
    }

    fun recordSend(pkg: String, text: String?) {
        val now = System.currentTimeMillis()
        synchronized(sends) { sends.addLast(pkg to now) }
        if (!text.isNullOrBlank()) sentText[pkg] = text to now
    }

    companion object {
        val ALWAYS_BLOCKED = setOf(
            "com.blueparticlestudios.pasiphae",
            "com.anthropic.claude",
            // Authenticators and password managers
            "com.google.android.apps.authenticator2", "com.azure.authenticator", "com.authy.authy",
            "com.x8bit.bitwarden", "com.lastpass.lpandroid", "com.agilebits.onepassword", "com.onepassword.android",
            "com.dashlane", "keepass2android.keepass2android", "com.kunzisoft.keepass.free", "proton.android.pass",
            "com.samsung.android.samsungpass",
        )
        private val SEND_WORDS = Regex(
            "\\b(send|sent|post|publish|reply|comment|share|submit|delete|remove|erase|pay|buy|purchase|order|checkout|" +
                "transfer|withdraw|confirm|tweet|upload|forward|invite|accept|unsubscribe|block|report)\\b",
            RegexOption.IGNORE_CASE,
        )
        const val DUPLICATE_WINDOW_MS = 120_000L
        const val MAX_SENDS_PER_APP_MIN = 10
        const val MAX_SENDS_PER_MIN = 30
        const val MIN_GAP_MS = 1_200L
        const val GAP_JITTER_MS = 1_300L
        const val APPROVAL_TIMEOUT_MS = 90_000L
    }
}
