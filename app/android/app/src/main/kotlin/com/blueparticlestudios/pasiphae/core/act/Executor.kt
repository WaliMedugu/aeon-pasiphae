package com.blueparticlestudios.pasiphae.core.act

import android.accessibilityservice.AccessibilityService
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.util.Base64
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityNodeInfo.AccessibilityAction
import com.blueparticlestudios.pasiphae.core.Core
import com.blueparticlestudios.pasiphae.core.PasiphaeService
import com.blueparticlestudios.pasiphae.core.StepError
import com.blueparticlestudios.pasiphae.core.store.Trust
import com.blueparticlestudios.pasiphae.core.asText
import com.blueparticlestudios.pasiphae.core.bool
import com.blueparticlestudios.pasiphae.core.int
import com.blueparticlestudios.pasiphae.core.norm
import com.blueparticlestudios.pasiphae.core.now
import com.blueparticlestudios.pasiphae.core.num
import com.blueparticlestudios.pasiphae.core.obj
import com.blueparticlestudios.pasiphae.core.screen.Scrolling
import com.blueparticlestudios.pasiphae.core.str
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.put

/**
 * Runs Claude's batches. One batch = one Claude thinking turn, so everything
 * that can happen without a decision happens here: waiting, verifying,
 * scrolling, retrying lookups.
 *
 * Serialized by [mutex]: the phone has one pair of hands.
 */
class Executor(private val svc: PasiphaeService) {
    private val mutex = Mutex()
    private val targets = Targets(svc)
    private val gestures = Gestures(svc)
    private val input = TextInput(svc)
    private val gate get() = Core.gate
    val overlay = DrivingOverlay(svc)

    /** True while a batch runs: the app's moon speeds up so you see Claude acting. */
    @Volatile var busy = false
    private var said: String? = null
        private set

    /** Text typed in the current batch, per app: what a following "send" tap would send. */
    private val typedInBatch = HashMap<String, String>()
    private var source = "?"

    // ── tools ─────────────────────────────────────────────────────────────

    suspend fun observe(args: JsonObject, source: String = "?"): JsonObject = mutex.withLock {
        gate.requireActive()
        val t0 = now()
        if (args.bool("raw") == true) {
            gate.requireVisible(foregroundPkg())
            return@withLock buildJsonObject { put("screen", svc.reader.rawDump()); put("ms", now() - t0) }
        }
        val snap = svc.reader.snapshot()
        val visible = gate.level(snap.pkg) != Trust.BLOCKED
        val shot = if (visible) maybeScreenshot(args, snap) else null
        buildJsonObject {
            put("screen", screenFor(snap))
            put("snapshot", snap.id)
            put("read_ms", snap.tookMs)
            put("ms", now() - t0)
            if (shot != null) put("screenshot_jpeg_base64", Base64.encodeToString(shot, Base64.NO_WRAP))
        }
    }

    /**
     * What Claude gets to see: the rendered screen, minus blocked apps, plus any
     * notes about this app that make the next step faster.
     */
    private fun screenFor(
        snap: com.blueparticlestudios.pasiphae.core.screen.Snapshot,
        updateOf: com.blueparticlestudios.pasiphae.core.screen.Snapshot? = null,
    ): String {
        val pkg = snap.pkg
        if (pkg != null && gate.level(pkg) == Trust.BLOCKED) {
            return "screen ${snap.id} · $pkg\n(Pasiphae is not allowed to see this app. Press home, or ask the user to do this part.)"
        }
        // Notes only on arrival in an app, not on every update inside it.
        val arrived = updateOf?.pkg != pkg
        val body = snap.renderUpdate(updateOf)
        val notes = if (arrived) pkg?.let { Core.memory.notes(it) }.orEmpty() else emptyList()
        return if (notes.isEmpty()) body else body + "\nmemory($pkg): " + notes.joinToString(" | ")
    }

    /**
     * "screenshot": true → always; "auto" → only when the text reading is too thin
     * to act on; absent/false → never. A failed auto shot (secure app, rate
     * limit) is dropped silently: the text reading still stands.
     */
    private suspend fun maybeScreenshot(args: JsonObject, snap: com.blueparticlestudios.pasiphae.core.screen.Snapshot): ByteArray? {
        val mode = args["screenshot"]
        val want = mode == JsonPrimitive(true) || (mode == JsonPrimitive("auto") && snap.isSparse)
        if (!want) return null
        val maxSide = args.int("max_side") ?: 720
        val quality = args.int("quality") ?: 60
        return if (mode == JsonPrimitive(true)) {
            Screenshots.capture(svc, maxSide, quality)
        } else {
            try { Screenshots.capture(svc, maxSide, quality) } catch (e: StepError) { null }
        }
    }

    suspend fun act(args: JsonObject, source: String = "?"): JsonObject = mutex.withLock {
        gate.requireActive()
        val steps = (args["steps"] as? JsonArray)
            ?: throw StepError("BAD_ARGS", "act needs \"steps\": [ {...}, ... ]")
        if (steps.isEmpty() || steps.size > MAX_STEPS) throw StepError("BAD_ARGS", "1 to $MAX_STEPS steps per batch")
        val observe = args.str("observe") ?: "final"
        val seen = svc.reader.last // what Claude saw before this batch: updates are relative to it
        this.source = source
        // Your own words, from your own assistant (the relay strips this from anything else).
        said = args.str("_said")
        typedInBatch.clear()
        // A locked phone can't be used; say so instead of failing step by step.
        if (svc.getSystemService(android.app.KeyguardManager::class.java).isKeyguardLocked) {
            throw StepError("PHONE_LOCKED", "The phone is locked. Ask them to unlock it, then try again.")
        }
        overlay.show()
        TouchWatcher.start(svc)
        // Pasiphae types without the keyboard: keep it out of the way (more screen to see).
        keyboard(hidden = true)
        busy = true

        val t0 = now()
        val results = ArrayList<JsonObject>(steps.size)
        var completed = 0
        var stoppedAt: Int? = null
        try {
            for ((i, raw) in steps.withIndex()) {
                val step = raw as? JsonObject
                    ?: throw StepError("BAD_STEP", "Step ${i + 1} must be an object like {\"tap\": \"Send\"}")
                // You touched the screen: ask you to hold on, wait for your hands to
                // leave it, then carry on (each step re-checks the screen anyway).
                if (TouchWatcher.touched) TouchWatcher.holdOn(svc)
                val r = runStep(i + 1, step)
                results += r
                if (r["ok"] == JsonPrimitive(true)) completed++
                else if (step.str("on_fail") != "continue" || r["error"] == JsonPrimitive("PAUSED")) { stoppedAt = i + 1; break }
            }
        } finally {
            busy = false
            keyboard(hidden = false)
            TouchWatcher.stop()
            overlay.hideSoon()
        }
        val snap = if (observe == "none") null else svc.reader.snapshot()
        val shot = snap?.takeIf { gate.level(it.pkg) != Trust.BLOCKED }?.let { maybeScreenshot(args, it) }
        buildJsonObject {
            if (shot != null) put("screenshot_jpeg_base64", Base64.encodeToString(shot, Base64.NO_WRAP))
            put("ok", stoppedAt == null)
            put("completed", completed)
            put("total", steps.size)
            put("ms", now() - t0)
            stoppedAt?.let { put("stopped_at", it) }
            put("steps", JsonArray(results))
            if (snap != null) {
                put("screen", screenFor(snap, if (observe == "full") null else seen))
                put("snapshot", snap.id)
            }
        }
    }

    // ── one step ──────────────────────────────────────────────────────────

    /** What an op did, and how to wait for its consequences. */
    private class Effect(
        val detail: String? = null,
        val settle: Boolean = true,
        val expectWindow: Boolean = false,
        val items: List<String>? = null,
    )

    private suspend fun runStep(n: Int, step: JsonObject): JsonObject {
        val op = step.keys.firstOrNull { it in OPS }
        val t0 = now()
        val app = foregroundPkg()
        fun result(
            ok: Boolean, code: String? = null, message: String? = null, detail: String? = null,
            settle: SettleDetector.Settle? = null, items: List<String>? = null,
        ): JsonObject {
            audit(op, app, step, ok, code, detail)
            return buildJsonObject {
                put("step", n); put("op", op ?: "?"); put("ok", ok); put("ms", now() - t0)
                detail?.let { put("detail", it) }
                settle?.let {
                    put("settle_ms", it.ms)
                    if (it.timedOut) put("settle_timed_out", true)
                    it.cause?.let { c -> put("settle_last_event", c) }
                }
                items?.let { put("items", JsonArray(it.map(::JsonPrimitive))) }
                code?.let { put("error", it) }
                message?.let { put("message", it) }
            }
        }
        if (op == null) return result(false, "BAD_STEP", "No known op in ${step.keys}. Ops: ${OPS.joinToString()}")

        return try {
            gate.requireActive() // the user can pause mid-batch
            val mark = svc.settle.mark()
            val effect = perform(op, step.getValue(op), step)
            val settled = if (effect.settle) {
                val s = step.obj("settle")
                svc.settle.await(
                    mark, effect.expectWindow,
                    quietMs = s?.int("quiet_ms")?.toLong() ?: SettleDetector.DEFAULT_QUIET_MS,
                    capMs = s?.int("cap_ms")?.toLong() ?: SettleDetector.DEFAULT_CAP_MS,
                )
            } else null
            step.obj("expect")?.let { checkExpect(it) }
            result(true, detail = effect.detail, settle = settled, items = effect.items)
        } catch (e: StepError) {
            result(false, e.code, e.message)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            result(false, "INTERNAL", e.toString())
        }
    }

    private fun audit(op: String?, app: String?, step: JsonObject, ok: Boolean, code: String?, detail: String?) {
        val arg = op?.let { step[it] }
        val e = org.json.JSONObject()
            .put("src", source)
            .put("op", op ?: "?")
            .put("app", app ?: "")
            .put("ok", ok)
        if (op == "type") {
            val text = (arg as? JsonObject)?.str("text") ?: arg?.asText()
            e.put("text", text?.take(200))
        } else if (arg != null) {
            e.put("arg", arg.toString().take(120))
        }
        code?.let { e.put("error", it) }
        detail?.let { e.put("detail", it.take(120)) }
        // Human names for the activity feed ("WhatsApp", not "com.whatsapp").
        app?.takeIf { it.isNotEmpty() }?.let { e.put("label", appLabel(it)) }
        if (op == "open_app" && ok) detail?.substringBefore(" ")?.let { e.put("target", appLabel(it)) }
        Core.audit.add(e)
    }

    private suspend fun perform(op: String, arg: JsonElement, step: JsonObject): Effect = when (op) {
        "open_app" -> {
            val o = arg as? JsonObject
            val app = o?.str("app") ?: arg.asText() ?: throw StepError("BAD_ARGS", "open_app takes a package or app name")
            openApp(app, fresh = o?.bool("fresh") == true)
        }
        "open_url" -> openUrl(arg.asText() ?: throw StepError("BAD_ARGS", "open_url takes a URL or deep link"))
        "tap", "long_press" -> {
            val pkg = foregroundPkg()
            gate.requireCanAct(pkg)
            val o = arg as? JsonObject
            // {"tap": {"text": "About", "scroll": true}}: scroll the list until it's there, then tap.
            val t = try {
                targets.resolve(arg)
            } catch (e: StepError) {
                val text = o?.str("text")
                if (e.code != "NOT_FOUND" || o?.bool("scroll") != true || text == null) throw e
                scroll(JsonObject(mapOf("dir" to JsonPrimitive(o.str("dir") ?: "down"), "until" to JsonPrimitive(text))))
                targets.resolve(arg)
            }
            val sent = guardSend(t, pkg, step)
            val how = click(t, long = op == "long_press", forceTouch = o?.bool("touch") == true)
            if (sent != null && pkg != null) gate.recordSend(pkg, typedInBatch.remove(pkg))
            Effect(if (sent != null) "$how · send ($sent)" else how)
        }
        "type" -> {
            gate.requireCanAct(foregroundPkg())
            type(arg, step)
        }
        "key" -> key(arg.asText() ?: throw StepError("BAD_ARGS", "key takes a name like \"back\""), step)
        "scroll" -> { gate.requireVisible(foregroundPkg()); scroll(arg) }
        "read" -> { gate.requireVisible(foregroundPkg()); read(arg) }
        "swipe" -> { gate.requireCanAct(foregroundPkg()); swipe(arg) }
        "wait_for" -> waitFor(arg)
        "sleep" -> {
            val ms = (arg as? JsonPrimitive)?.content?.toLongOrNull()?.coerceIn(0, 10_000)
                ?: throw StepError("BAD_ARGS", "sleep takes milliseconds")
            delay(ms); Effect("${ms}ms", settle = false)
        }
        else -> throw StepError("BAD_STEP", "Unknown op $op")
    }

    // ── sends ─────────────────────────────────────────────────────────────

    /**
     * Is this tap irreversible (send/post/delete…)? If so, the safety gate must
     * allow it first: approval on the phone for "Ask" apps, pacing and limits for all.
     * An unlabeled button tapped right after typing counts too: that's how a
     * send arrow without a label (TikTok's post button) looks.
     */
    private suspend fun guardSend(t: Target, pkg: String?, step: JsonObject): String? {
        if (pkg == null) return null
        val (label, id) = when (t) {
            is Target.Node -> describe(t.node)
            is Target.Point -> null to null
        }
        val unlabeled = label.isNullOrBlank() || UNRESOLVED_LABEL.matches(label.trim())
        val typed = typedInBatch[pkg]
        val isSend = gate.looksLikeSend(label, id) || (typed != null && (unlabeled || t is Target.Point))
        if (!isSend) return null
        val what = when {
            !unlabeled -> "tap “${label!!.take(40)}”"
            typed != null -> "send “${typed.take(60)}”"
            else -> "tap a send button"
        }
        return gate.allowSend(pkg, appLabel(pkg), what, typed, step.bool("allow_duplicate") == true, said)
    }

    /** Hide the soft keyboard while acting; give it back after. */
    fun keyboard(hidden: Boolean) {
        try {
            svc.softKeyboardController.showMode =
                if (hidden) android.accessibilityservice.AccessibilityService.SHOW_MODE_HIDDEN
                else android.accessibilityservice.AccessibilityService.SHOW_MODE_AUTO
        } catch (_: Exception) {
        }
    }

    private fun describe(node: AccessibilityNodeInfo): Pair<String?, String?> {
        val label = listOfNotNull(node.text?.toString(), node.contentDescription?.toString())
            .firstOrNull { it.isNotBlank() }
        return label to node.viewIdResourceName?.substringAfter(":id/")
    }

    private fun appLabel(pkg: String): String = try {
        val pm = svc.packageManager
        pm.getApplicationLabel(pm.getApplicationInfo(pkg, 0)).toString()
    } catch (e: Exception) {
        pkg
    }

    // ── ops ───────────────────────────────────────────────────────────────

    private fun foregroundPkg(): String? = svc.rootInActiveWindow?.packageName?.toString()

    /**
     * Like tapping the icon: resumes where the app was left. With fresh=true the
     * app's task is restarted at its main screen, so a batch starts from a
     * known place instead of wherever the last session ended.
     */
    private fun openApp(nameOrPkg: String, fresh: Boolean): Effect {
        val pkg = Apps.resolve(svc, nameOrPkg)
        // Coming back to Pasiphae (to show the assistant's reply) is allowed; seeing it is not.
        if (pkg != svc.packageName) gate.requireVisible(pkg)
        val intent = svc.packageManager.getLaunchIntentForPackage(pkg)
            ?: throw StepError("APP_NOT_FOUND", "$pkg has no launcher screen")
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        intent.addFlags(if (fresh) Intent.FLAG_ACTIVITY_CLEAR_TASK else Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED)
        val alreadyThere = foregroundPkg() == pkg
        svc.startActivity(intent)
        // If the app is already in front (and not restarted) there may be no window change to wait for.
        return Effect(if (fresh) "$pkg (fresh)" else pkg, expectWindow = fresh || !alreadyThere)
    }

    private fun openUrl(url: String): Effect {
        val uri = Uri.parse(url)
        if (uri.scheme.isNullOrEmpty()) throw StepError("BAD_ARGS", "URL needs a scheme, e.g. https://")
        try {
            svc.startActivity(Intent(Intent.ACTION_VIEW, uri).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        } catch (e: ActivityNotFoundException) {
            throw StepError("NO_HANDLER", "No app on the phone opens $url")
        }
        return Effect(uri.host ?: uri.scheme)
    }

    /**
     * Acts on the element itself (exact, no coordinates), falling back to a real touch.
     *
     * Deliberately does NOT climb to a clickable ancestor: if a piece of text was
     * shown on its own line, its clickable ancestor (if any) was judged a
     * container by the reader, and clicking it acts on something else. That's
     * how a tap on the title "About phone" once opened the phone-name editor.
     */
    private suspend fun click(t: Target, long: Boolean, forceTouch: Boolean = false): String {
        if (t is Target.Point) {
            overlay.ripple(t.x, t.y)
            val ok = gestures.tap(t.x, t.y, if (long) LONG_PRESS_MS else TAP_MS)
            if (!ok) throw StepError("GESTURE_FAILED", "The touch was cancelled")
            return "touch(${t.x.toInt()},${t.y.toInt()})"
        }
        val node = (t as Target.Node).node
        if (!node.isVisibleToUser) {
            node.performAction(AccessibilityAction.ACTION_SHOW_ON_SCREEN.id)
            node.refresh()
        }
        val b = t.bounds()
        val can = if (long) node.isLongClickable else node.isClickable
        if (can && !forceTouch) {
            if (!node.isEnabled) throw StepError("DISABLED", "\"${t.label}\" is disabled")
            val action = if (long) AccessibilityNodeInfo.ACTION_LONG_CLICK else AccessibilityNodeInfo.ACTION_CLICK
            if (!b.isEmpty) overlay.ripple(b.exactCenterX(), b.exactCenterY())
            if (node.performAction(action)) return "click"
        } else if (!can && !node.isEditable && !node.isCheckable && !forceTouch && !t.inList) {
            // Plain text outside any list (a page title, a label): tapping it would
            // hit whatever happens to be underneath. Refuse rather than guess.
            throw StepError(
                "NOT_TAPPABLE",
                "\"${t.label}\" is plain text, not a control. Tap the button/row itself, or add \"touch\": true to tap it like a finger.",
            )
        }
        // A real finger tap on the element's own spot. Used for apps that draw list
        // rows as plain text (Snapchat), exactly what a person would tap.
        if (b.isEmpty) throw StepError("NOT_VISIBLE", "\"${t.label}\" is not on screen")
        overlay.ripple(b.exactCenterX(), b.exactCenterY())
        val ok = gestures.tap(b.exactCenterX(), b.exactCenterY(), if (long) LONG_PRESS_MS else TAP_MS)
        if (!ok) throw StepError("GESTURE_FAILED", "The touch on \"${t.label}\" was cancelled")
        return "touch"
    }

    /**
     *  "type": "hello"                                  → into the focused field
     *  "type": {"text": "hi", "into": "Message", "submit": true, "append": false}
     */
    private suspend fun type(arg: JsonElement, step: JsonObject): Effect {
        val o = arg as? JsonObject
        val text = o?.str("text") ?: arg.asText() ?: throw StepError("BAD_ARGS", "type needs text")
        // Typing replaces what's in the box (and any placeholder posing as text);
        // "append": true adds to it instead.
        val replace = !(o?.bool("append") == true || o?.bool("replace") == false)
        val into = o?.get("into")
        var node = into?.let { targets.resolveNode(it).node } ?: awaitFocusedField()
            ?: throw StepError("NO_FIELD", "No text field is focused. Add \"into\" to say which field.")
        if (node.isPassword) throw StepError("PASSWORD_FIELD", "Pasiphae never types into password fields. Ask the user to do this.")
        suspend fun focus(n: AccessibilityNodeInfo) {
            if (!n.isFocused) {
                n.performAction(AccessibilityNodeInfo.ACTION_CLICK) || n.performAction(AccessibilityNodeInfo.ACTION_FOCUS)
                delay(FOCUS_MS)
                n.refresh()
            }
        }
        focus(node)
        val how = if (text.isEmpty() && !replace) "nothing" else try {
            input.type(node, text, replace)
        } catch (e: StepError) {
            // Fields get swapped mid-transition (a search box animating into a
            // search screen). Re-find the live field once and try again.
            if (e.code != "TYPE_FAILED") throw e
            delay(RETYPE_DELAY_MS)
            val again = (into?.let { targets.resolveNode(it).node } ?: awaitFocusedField())
                ?.takeIf { !it.isPassword } ?: throw e
            node = again
            focus(node)
            input.type(node, text, replace) + "(retry)"
        }
        val pkg = node.packageName?.toString()
        val current = input.current(node).ifBlank { text }
        if (pkg != null && text.isNotEmpty()) typedInBatch[pkg] = current
        val submitted = if (o?.bool("submit") == true) {
            val sent = pkg?.let { gate.allowSend(it, appLabel(it), "send “${current.take(60)}”", current, step.bool("allow_duplicate") == true) }
            val r = "+" + input.submit(node)
            if (pkg != null) gate.recordSend(pkg, typedInBatch.remove(pkg))
            if (sent != null) "$r · send ($sent)" else r
        } else ""
        return Effect(how + submitted, settle = submitted.isNotEmpty())
    }

    /**
     * A field often appears a moment after the tap that opens it (a search
     * screen, a reply box). Wait briefly instead of failing immediately.
     */
    private suspend fun awaitFocusedField(): AccessibilityNodeInfo? {
        val t0 = now()
        while (true) {
            focusedField()?.let { return it }
            if (now() - t0 > FIELD_WAIT_MS) return null
            delay(WAIT_POLL_MS)
        }
    }

    private fun focusedField(): AccessibilityNodeInfo? =
        svc.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)?.takeIf { it.isEditable }
            ?: svc.reader.snapshot(remember = false).elements.filter { it.role == "field" }.singleOrNull()?.node

    private suspend fun key(name: String, step: JsonObject): Effect {
        val global = when (name.lowercase()) {
            "back" -> AccessibilityService.GLOBAL_ACTION_BACK
            "home" -> AccessibilityService.GLOBAL_ACTION_HOME
            "recents" -> AccessibilityService.GLOBAL_ACTION_RECENTS
            "notifications" -> AccessibilityService.GLOBAL_ACTION_NOTIFICATIONS
            "quick_settings" -> AccessibilityService.GLOBAL_ACTION_QUICK_SETTINGS
            "lock" -> AccessibilityService.GLOBAL_ACTION_LOCK_SCREEN
            "enter" -> {
                // Enter right after typing usually sends: same rules as a Send button.
                val pkg = foregroundPkg()
                gate.requireCanAct(pkg)
                val typed = pkg?.let { typedInBatch[it] }
                val sent = if (pkg != null && typed != null) {
                    gate.allowSend(pkg, appLabel(pkg), "send “${typed.take(60)}”", typed, step.bool("allow_duplicate") == true)
                } else null
                val how = input.submit(svc.findFocus(AccessibilityNodeInfo.FOCUS_INPUT))
                if (sent != null) gate.recordSend(pkg!!, typedInBatch.remove(pkg))
                return Effect(if (sent != null) "$how · send ($sent)" else how)
            }
            else -> throw StepError("BAD_ARGS", "Unknown key \"$name\". Keys: back, home, recents, notifications, quick_settings, lock, enter")
        }
        if (!svc.performGlobalAction(global)) throw StepError("KEY_FAILED", "The phone refused \"$name\"")
        return Effect(name)
    }

    /**
     *  "scroll": "down"
     *  "scroll": {"dir": "down", "in": 4, "until": "About phone", "max": 15}
     * With "until", keeps scrolling on the phone until the text appears: one Claude turn, many swipes.
     */
    private suspend fun scroll(arg: JsonElement): Effect {
        val o = arg as? JsonObject
        val dir = (o?.str("dir") ?: arg.asText() ?: "down").lowercase()
        val want = when (dir) {
            "down" -> Scrolling.Dir.DOWN
            "up" -> Scrolling.Dir.UP
            "left" -> Scrolling.Dir.LEFT
            "right" -> Scrolling.Dir.RIGHT
            else -> throw StepError("BAD_ARGS", "dir must be down/up/left/right")
        }
        val forward = want == Scrolling.Dir.DOWN || want == Scrolling.Dir.RIGHT
        val until = o?.str("until")
        val max = (o?.int("max") ?: if (until != null) 12 else 1).coerceIn(1, 40)
        val start = svc.reader.snapshot(remember = false)
        if (until != null && start.containsText(until)) return Effect("already visible")

        // Candidates, best first. "Moved" is judged by whether the screen actually
        // changed, not by the app's return value: wrappers like CoordinatorLayout
        // report success while only collapsing a title.
        // Order: containers that can provably move this way (innermost first) →
        // a real finger swipe (null) → containers whose direction is unknown.
        val explicit = o?.get("in")?.let { targets.resolveNode(it).node }
        val candidates: List<AccessibilityNodeInfo?> = if (explicit != null) {
            listOf(explicit)
        } else {
            val (known, unknown) = scrollCandidates(start).partition { Scrolling.moves(it).containsKey(want) }
            known + listOf<AccessibilityNodeInfo?>(null) + unknown
        }
        fun actionFor(n: AccessibilityNodeInfo): Int = Scrolling.moves(n)[want]
            ?: if (forward) AccessibilityAction.ACTION_SCROLL_FORWARD.id else AccessibilityAction.ACTION_SCROLL_BACKWARD.id
        var idx = 0
        var moves = 0
        var lastId = start.id
        while (moves < max && idx < candidates.size) {
            val container = candidates[idx]
            val mark = svc.settle.mark()
            val acted = container?.performAction(actionFor(container)) ?: swipeScreen(forward, dir)
            svc.settle.await(mark, expectWindow = false, quietMs = 90)
            val now = svc.reader.snapshot(remember = false)
            val moved = acted && now.id != lastId
            lastId = now.id
            if (until != null && now.containsText(until)) return Effect("found after ${moves + 1}", settle = false)
            if (!moved) { idx++; continue } // this container is stuck or at its end: try the next one
            moves++
        }
        if (until != null) {
            throw StepError("NOT_FOUND", if (moves < max) "Reached the end without finding \"$until\"" else "\"$until\" not found after $max scrolls")
        }
        return Effect(if (moves == 0) "nothing to scroll" else if (moves < max) "end of list after $moves" else "scrolled $moves", settle = false)
    }

    /**
     *  "read": {}  or  {"in": T, "max": 40, "dir": "down"}
     * Collects every row of a list (chats, emails, comments), scrolling on the
     * phone as needed, and returns them as items. One Claude turn instead of
     * scroll → look → scroll → look.
     */
    private suspend fun read(arg: JsonElement): Effect {
        val o = arg as? JsonObject
        val max = (o?.int("max") ?: 40).coerceIn(1, 200)
        val want = when ((o?.str("dir") ?: "down").lowercase()) {
            "up" -> Scrolling.Dir.UP
            "left" -> Scrolling.Dir.LEFT
            "right" -> Scrolling.Dir.RIGHT
            else -> Scrolling.Dir.DOWN
        }
        var snap = svc.reader.snapshot(remember = false)
        val start = o?.get("in")?.let { spec ->
            val node = targets.resolveNode(spec).node
            snap.elements.firstOrNull { it.node == node } ?: throw StepError("NOT_A_LIST", "That target isn't a list on this screen.")
        } ?: listElements(snap).firstOrNull() ?: throw StepError("NO_LIST", "No scrollable list on screen.")
        val fingerprint = start.fingerprint
        val viewId = start.viewId

        val items = LinkedHashSet<String>()
        var scrolls = 0
        while (items.size < max && scrolls <= MAX_READ_SCROLLS) {
            val els = snap.elements
            val idx = els.indexOfFirst { it.fingerprint == fingerprint }.takeIf { it >= 0 }
                ?: els.indexOfFirst { it.role == "list" && viewId != null && it.viewId == viewId }.takeIf { it >= 0 }
                ?: break
            val list = els[idx]
            var j = idx + 1
            while (j < els.size && els[j].depth > list.depth) {
                val e = els[j]
                if (e.depth == list.depth + 1 && e.label.isNotEmpty()) items += e.label
                if (items.size >= max) break
                j++
            }
            if (items.size >= max) break
            val mark = svc.settle.mark()
            val action = Scrolling.moves(list.node)[want]
            val acted = if (action != null) list.node.performAction(action) else swipeScreen(want == Scrolling.Dir.DOWN || want == Scrolling.Dir.RIGHT, want.name.lowercase())
            svc.settle.await(mark, expectWindow = false, quietMs = 90)
            val next = svc.reader.snapshot(remember = false)
            if (!acted || next.id == snap.id) break // end of list
            snap = next
            scrolls++
        }
        return Effect("${items.size} items after $scrolls scrolls", settle = false, items = items.toList().take(max))
    }

    private fun listElements(snap: com.blueparticlestudios.pasiphae.core.screen.Snapshot) =
        scrollCandidates(snap).mapNotNull { node -> snap.elements.firstOrNull { it.node == node } }

    /** Scrollable lists on screen: innermost first, then largest. */
    private fun scrollCandidates(snap: com.blueparticlestudios.pasiphae.core.screen.Snapshot): List<AccessibilityNodeInfo> {
        val els = snap.elements
        return els.withIndex()
            .filter { (_, e) -> e.role == "list" }
            .map { (i, e) ->
                var j = i + 1
                var hasInnerList = false
                while (j < els.size && els[j].depth > e.depth) { if (els[j].role == "list") hasInnerList = true; j++ }
                Triple(e, hasInnerList, e.bounds.width().toLong() * e.bounds.height())
            }
            .sortedWith(compareBy<Triple<com.blueparticlestudios.pasiphae.core.screen.Element, Boolean, Long>> { it.second }.thenByDescending { it.third })
            .map { it.first.node }
    }

    private suspend fun swipeScreen(forward: Boolean, dir: String): Boolean {
        val (w, h) = svc.reader.screenSize()
        val horizontal = dir == "left" || dir == "right"
        return if (horizontal) {
            val (a, b) = if (forward) 0.8f to 0.2f else 0.2f to 0.8f
            gestures.swipe(w * a, h * 0.5f, w * b, h * 0.5f)
        } else {
            val (a, b) = if (forward) 0.75f to 0.3f else 0.3f to 0.75f
            gestures.swipe(w * 0.5f, h * a, w * 0.5f, h * b)
        }
    }

    /** "swipe": {"from": [0.5, 0.8], "to": [0.5, 0.2], "ms": 250}  (normalized 0–1) */
    private suspend fun swipe(arg: JsonElement): Effect {
        val o = arg as? JsonObject ?: throw StepError("BAD_ARGS", "swipe needs {from:[x,y], to:[x,y]}")
        fun pt(k: String): Pair<Float, Float> {
            val a = o[k]?.jsonArray ?: throw StepError("BAD_ARGS", "swipe needs \"$k\": [x, y]")
            val x = a.getOrNull(0)?.asText()?.toFloatOrNull()
            val y = a.getOrNull(1)?.asText()?.toFloatOrNull()
            if (x == null || y == null || x !in 0f..1f || y !in 0f..1f) throw StepError("BAD_ARGS", "$k must be [x, y] in 0–1")
            return x to y
        }
        val (w, h) = svc.reader.screenSize()
        val (x1, y1) = pt("from"); val (x2, y2) = pt("to")
        val ms = (o.num("ms") ?: 250.0).toLong()
        if (!gestures.swipe(x1 * w, y1 * h, x2 * w, y2 * h, ms)) throw StepError("GESTURE_FAILED", "Swipe was cancelled")
        return Effect("swipe")
    }

    /**
     *  "wait_for": "Inbox"
     *  "wait_for": {"text": "Loading", "gone": true, "timeout_ms": 8000}
     */
    private suspend fun waitFor(arg: JsonElement): Effect {
        val o = arg as? JsonObject
        val text = o?.str("text") ?: arg.asText() ?: throw StepError("BAD_ARGS", "wait_for needs text")
        val gone = o?.bool("gone") == true
        val timeout = (o?.int("timeout_ms") ?: 5000).coerceIn(100, 20_000)
        val t0 = now()
        while (now() - t0 < timeout) {
            if (svc.reader.snapshot(remember = false).containsText(text) != gone) {
                return Effect("${now() - t0}ms", settle = false)
            }
            delay(WAIT_POLL_MS)
        }
        throw StepError("TIMEOUT", "\"$text\" ${if (gone) "still on screen" else "did not appear"} after ${timeout}ms")
    }

    /**
     * Guards make big batches safe: if the screen isn't what Claude predicted
     * (a pop-up, an update dialog), the batch stops instead of tapping blindly.
     * Waits briefly, so a guard doubles as "wait until ready".
     *   "expect": {"has_text": "Message", "not_text": "Error", "in_app": "com.whatsapp", "timeout_ms": 1500}
     */
    private suspend fun checkExpect(e: JsonObject) {
        val has = e.str("has_text")
        val not = e.str("not_text")
        val app = e.str("in_app")
        // Returns the moment the condition holds, so a generous default costs nothing
        // when the phone is fast. Heavy screens (a WhatsApp chat) take ~2 s to appear.
        val timeout = (e.int("timeout_ms") ?: 3000).coerceIn(0, 10_000)
        val t0 = now()
        var why: String
        while (true) {
            val snap = svc.reader.snapshot(remember = false)
            why = when {
                has != null && !snap.containsText(has) -> "expected \"$has\" on screen"
                not != null && snap.containsText(not) -> "expected \"$not\" to be gone"
                app != null && snap.pkg != app -> "expected app $app, but ${snap.pkg} is in front"
                else -> return
            }
            if (now() - t0 >= timeout) break
            delay(WAIT_POLL_MS)
        }
        throw StepError("EXPECT_FAILED", "$why. Stopped here; see the screen below.")
    }

    companion object {
        val OPS = listOf("open_app", "open_url", "tap", "long_press", "type", "key", "scroll", "read", "swipe", "wait_for", "sleep")
        /** Labels like "@2131823438": an app forgot to resolve its string resource. */
        private val UNRESOLVED_LABEL = Regex("^@\\d+$")
        const val MAX_READ_SCROLLS = 25
        const val FIELD_WAIT_MS = 2500L
        const val RETYPE_DELAY_MS = 400L
        const val MAX_STEPS = 40
        const val TAP_MS = 40L
        const val LONG_PRESS_MS = 650L
        const val FOCUS_MS = 60L
        const val WAIT_POLL_MS = 80L
    }
}
