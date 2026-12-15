package com.blueparticlestudios.pasiphae.core.safety

import com.blueparticlestudios.pasiphae.core.Core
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
        // After Stop, a run can still send a call or two before the server notices.
        // Core.haltedAt is when Stop was pressed (0 once a new request clears it).
        // Refused until the next request clears it, but never longer than
        // HALT_MAX_MS: Claude Desktop uses this gate too and can't clear it.
        val at = Core.haltedAt
        if (at != 0L && System.currentTimeMillis() - at < HALT_MAX_MS) {
            throw StepError("STOPPED", "The user pressed Stop. End the task now; don't retry.")
        }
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
    suspend fun allowSend(
        pkg: String,
        appLabel: String,
        what: String,
        text: String?,
        allowDuplicate: Boolean,
        said: String? = null,
        onScreen: List<String> = emptyList(),
    ): String {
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

        // Money and bank apps: always your explicit OK, with fingerprint, whatever was said.
        val serious = isSerious(pkg, appLabel, what)
        val how = when {
            serious -> null
            level(pkg) == Trust.TRUSTED -> "trusted"
            // Your own request already said to do this: that's your OK.
            saidIt(said, text) -> "you asked for it"
            asked(said, pkg, appLabel, what, text, onScreen) -> "your request covers it"
            else -> null
        } ?: run {
            val preview = text?.let { "\n\n“${it.take(400)}”" } ?: ""
            val ok = approvals.awaitAction("Let Pasiphae $what in $appLabel?", "Pasiphae wants to $what.$preview", APPROVAL_TIMEOUT_MS, serious)
            if (!ok) throw StepError("NEEDS_APPROVAL", "The user didn't approve \"$what\" in $appLabel on the phone (denied or no answer). Don't retry unless they ask.")
            "approved on phone"
        }

        // Human rhythm between sends in the same app (also keeps anti-spam systems calm).
        val last = synchronized(sends) { sends.lastOrNull { it.first == pkg }?.second }
        if (last != null) {
            val wait = MIN_GAP_MS + Random.nextLong(GAP_JITTER_MS) - (System.currentTimeMillis() - last)
            if (wait > 0) delay(wait)
        }
        return how
    }

    /** Money moving, or anything in a bank/payments app. */
    private fun isSerious(pkg: String, appLabel: String, what: String): Boolean =
        MONEY_WORDS.containsMatchIn(what) || FINANCE_APP.containsMatchIn(pkg) || FINANCE_APP.containsMatchIn(appLabel)

    /**
     * Does your own request (never screen text) already cover this action?
     * Yes when you asked for this kind of action (send/reply/tell… or delete/remove…)
     * AND named where: the app, or the person/chat now on screen, or the words
     * being sent are mostly yours. "Text Sam I'm late" covers sending in Sam's chat;
     * "reply to my WhatsApp messages" covers replies in WhatsApp.
     */
    private fun asked(said: String?, pkg: String, appLabel: String, what: String, text: String?, onScreen: List<String>): Boolean {
        val s = loose(said)
        if (s.isEmpty()) return false
        val words = s.split(' ').toSet()
        val kind = if (DELETE_WORDS.containsMatchIn(what)) DELETE_INTENT else SEND_INTENT
        if (!kind.containsMatchIn(s)) return false
        // Named the app ("on WhatsApp", "in Instagram").
        val app = loose(appLabel).split(' ').filter { it.length >= 3 }
        if (app.isNotEmpty() && app.all { it in words }) return true
        if (loose(pkg.substringAfterLast('.')).let { it.length >= 4 && it in words }) return true
        // Named who it's for, and that's whose chat is open (the screen's header).
        val names = words.filter { it.length >= 3 && it !in COMMON }
        if (names.isNotEmpty() && onScreen.any { line -> loose(line).split(' ').any { it in names } }) return true
        // Most of the words being sent are your own.
        val sent = loose(text).split(' ').filter { it.length >= 3 }
        if (sent.size >= 2 && sent.count { it in words } * 2 >= sent.size) return true
        return false
    }

    private fun loose(s: String?) = (s ?: "").lowercase().replace(Regex("[^\\p{L}\\p{N}\\s]"), " ").replace(Regex("\\s+"), " ").trim()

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
        /** The longest a Stop keeps turning calls away without a new request. */
        const val HALT_MAX_MS = 10_000L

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
        private val MONEY_WORDS = Regex("\\b(pay|payment|buy|purchase|order|checkout|transfer|withdraw|deposit|send money|tip|donate|subscribe)\\b", RegexOption.IGNORE_CASE)
        private val FINANCE_APP = Regex(
            "bank|banking|wallet|pay\\b|payments?|paypal|venmo|cashapp|cash app|zelle|revolut|wise|monzo|chime|klarna|" +
                "crypto|coinbase|binance|kraken|trading|broker|robinhood|invest|finance|opay|palmpay|kuda|moniepoint|jazzcash|easypaisa",
            RegexOption.IGNORE_CASE,
        )
        private val DELETE_WORDS = Regex("\\b(delete|remove|erase|clear|unsubscribe|block|report)\\b", RegexOption.IGNORE_CASE)
        private val SEND_INTENT = Regex(
            "\\b(send|text|message|msg|dm|reply|respond|answer|tell|ask|say|let \\w+ know|post|share|forward|comment|write|wish|invite|accept|submit|upload|tweet|congratulate|thank|remind)\\b",
        )
        private val DELETE_INTENT = Regex("\\b(delete|remove|erase|clear|unsubscribe|block|report|get rid of)\\b")
        /** Words that aren't names (so "tell him I'm late" doesn't match any chat). */
        private val COMMON = setOf(
            "send", "text", "message", "reply", "tell", "that", "this", "the", "and", "for", "with", "saying", "say", "him", "her",
            "them", "they", "his", "hers", "their", "you", "your", "my", "mine", "our", "about", "please", "can", "could", "would",
            "will", "just", "also", "then", "now", "today", "tomorrow", "late", "running", "back", "what", "when", "where", "how",
            "all", "any", "new", "unread", "messages", "chat", "chats", "group", "app", "phone", "pasiphae", "hey", "okay", "yes",
            "not", "don", "dont", "it's", "its", "i'm", "im", "are", "was", "has", "have", "get", "got", "let", "know", "ask", "post",
            "share", "forward", "answer", "respond", "write", "from", "into", "onto", "out", "off", "over", "who", "one", "two",
        )
        const val DUPLICATE_WINDOW_MS = 120_000L
        const val MAX_SENDS_PER_APP_MIN = 10
        const val MAX_SENDS_PER_MIN = 30
        const val MIN_GAP_MS = 1_200L
        const val GAP_JITTER_MS = 1_300L
        const val APPROVAL_TIMEOUT_MS = 90_000L
    }
}
