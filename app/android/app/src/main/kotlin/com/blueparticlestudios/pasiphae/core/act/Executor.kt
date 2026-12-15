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
import android.graphics.Rect
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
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
    private val gestures = Gestures(svc).also { g ->
        // The pointer is the finger: it travels to where every touch starts and
        // traces it as it happens (taps, swipes, drawing, handwriting).
        g.onStroke = { path, ms -> follow(path, ms) }
        g.onFingers = { fingers ->
            // The pointer is the first finger; each other finger shows as a ghost.
            follow(fingers.first().path, 0)
            overlay.fingers(fingers)
        }
    }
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
        penJob?.join() // the pen from the last batch finishes first
        val penNote = penReport.also { penReport = null }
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
        TouchWatcher.start(svc, "act")
        // Pasiphae types without the keyboard: keep it out of the way (more screen to see).
        keyboard(hidden = true)
        busy = true

        val t0 = now()
        val results = ArrayList<JsonObject>(steps.size)
        var completed = 0
        var stoppedAt: Int? = null
        // Whoever asked (Claude, Metis, the bar, USB): while Pasiphae touches the
        // phone, the island is up with Stop on it.
        ControlIsland.begin()
        try {
            for ((i, raw) in steps.withIndex()) {
                val step = raw as? JsonObject
                    ?: throw StepError("BAD_STEP", "Step ${i + 1} must be an object like {\"tap\": \"Send\"}")
                // You touched the screen: ask you to hold on, wait for your hands to
                // leave it, then carry on (each step re-checks the screen anyway).
                if (TouchWatcher.touched) TouchWatcher.holdOn(svc)
                // The pen as the very last step writes in the background (unless "wait": true).
                penInBackground = i == steps.size - 1 && step.keys.any { it == "write" || it == "draw" } && step.bool("wait") != true
                val r = runStep(i + 1, step)
                results += r
                if (r["ok"] == JsonPrimitive(true)) completed++
                else if (step.str("on_fail") != "continue" || r["error"] == JsonPrimitive("PAUSED")) { stoppedAt = i + 1; break }
            }
        } finally {
            ControlIsland.end()
            busy = false
            keyboard(hidden = false)
            TouchWatcher.stop("act")
            penInBackground = false
            if (penJob == null) { // still writing: the pen keeps the pointer and outline
                overlay.kind(PointerKind.POINTER)
                overlay.hideSoon()
            }
        }
        val snap = if (observe == "none") null else svc.reader.snapshot()
        val shot = snap?.takeIf { gate.level(it.pkg) != Trust.BLOCKED }?.let { maybeScreenshot(args, it) }
        buildJsonObject {
            if (shot != null) put("screenshot_jpeg_base64", Base64.encodeToString(shot, Base64.NO_WRAP))
            put("ok", stoppedAt == null)
            penNote?.let { put("background", "Before this batch, $it.") }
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
            ControlIsland.ensure() // hidden mid-batch (the bar closed, say)? back it comes
            val mark = svc.settle.mark()
            overlay.kind(if (op == "write" || op == "draw") PointerKind.PEN else PointerKind.POINTER)
            if (op != "tap" && op != "long_press") narrate(op, step.getValue(op))?.let(overlay::say)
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

    private suspend fun follow(path: android.graphics.Path, ms: Long) {
        val start = FloatArray(2).also { android.graphics.PathMeasure(path, false).getPosTan(0f, it, null) }
        val aim = overlay.aim
        val far = aim == null || kotlin.math.hypot(aim.first - start[0], aim.second - start[1]) > 6 * svc.resources.displayMetrics.density
        if (far) {
            // Pen up: move over to where the next touch begins (shorter hops are quicker).
            val dist = if (aim == null) 0f else kotlin.math.hypot(aim.first - start[0], aim.second - start[1])
            overlay.point(start[0], start[1], null)
            delay((90 + dist / svc.resources.displayMetrics.density * 0.6f).toLong().coerceAtMost(DrivingOverlay.GLIDE_MS - 40))
        }
        overlay.trace(path, ms)
    }

    /**
     * A scroll done through the app itself (no touch needed) still gets the
     * finger: the pointer swipes across the list first, the way a person would.
     */
    private suspend fun fingerScroll(node: AccessibilityNodeInfo, want: Scrolling.Dir) {
        val b = Rect().also { node.getBoundsInScreen(it) }
        if (b.isEmpty) return
        val cx = b.exactCenterX()
        val cy = b.exactCenterY()
        val dy = b.height() * 0.22f
        val dx = b.width() * 0.25f
        val (from, to) = when (want) {
            Scrolling.Dir.DOWN -> (cx to cy + dy) to (cx to cy - dy)
            Scrolling.Dir.UP -> (cx to cy - dy) to (cx to cy + dy)
            Scrolling.Dir.RIGHT -> (cx + dx to cy) to (cx - dx to cy)
            Scrolling.Dir.LEFT -> (cx - dx to cy) to (cx + dx to cy)
        }
        val path = android.graphics.Path().apply { moveTo(from.first, from.second); lineTo(to.first, to.second) }
        follow(path, FINGER_SCROLL_MS)
        delay(FINGER_SCROLL_MS)
    }

    /** Glide Pasiphae's pointer onto the target, saying what it's doing, then touch. */
    private suspend fun pointAt(x: Float, y: Float, say: String) {
        overlay.point(x, y, say)
        delay(DrivingOverlay.GLIDE_MS - 60) // touch as it lands, not after
    }

    private fun tapping(label: String, long: Boolean): String {
        val l = label.trim().replace(Regex("\\s+"), " ")
        val short = if (l.length > 28) l.take(27).trimEnd() + "…" else l
        return if (short.isEmpty()) (if (long) "Holding" else "Tapping") else "${if (long) "Holding" else "Tapping"} “$short”"
    }

    /** What the pointer says for a step that isn't a tap. */
    private fun narrate(op: String, arg: JsonElement): String? {
        val o = arg as? JsonObject
        fun cut(s: String?, n: Int = 24) = s?.trim()?.let { if (it.length > n) it.take(n - 1).trimEnd() + "…" else it }
        return when (op) {
            "open_app" -> "Opening ${cut(o?.str("app") ?: arg.asText())}"
            "open_url" -> "Opening the link"
            "type" -> {
                val text = o?.str("text") ?: arg.asText()
                if (text.isNullOrBlank()) "Typing" else "Typing “${cut(text)}”"
            }
            "key" -> when (arg.asText()) {
                "back" -> "Going back"
                "home" -> "Going home"
                "enter" -> "Pressing enter"
                "recents" -> "Opening recent apps"
                "notifications" -> "Opening notifications"
                else -> null
            }
            "scroll" -> "Scrolling ${o?.str("dir") ?: arg.asText() ?: "down"}"
            "read" -> "Reading the list"
            "swipe" -> "Swiping"
            "draw" -> "Drawing"
            "double_tap" -> "Double-tapping"
            "pinch" -> if ((o?.num("scale") ?: 2.0) >= 1.0) "Zooming in" else "Zooming out"
            "rotate" -> "Rotating"
            "drag" -> "Dragging"
            "fling" -> "Flinging ${o?.str("dir") ?: arg.asText() ?: "up"}"
            "two_finger_swipe" -> "Two-finger swipe"
            "gesture" -> "Gesturing"
            "write" -> cut(o?.str("text") ?: arg.asText(), 18)?.let { "Writing “$it”" } ?: "Writing"
            "wait_for" -> cut(o?.str("text") ?: arg.asText())?.let { "Waiting for “$it”" } ?: "Waiting"
            "sleep" -> "One moment"
            else -> null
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
        "draw" -> { gate.requireCanAct(foregroundPkg()); draw(arg) }
        "double_tap", "fling", "two_finger_swipe", "pinch", "rotate", "drag", "gesture" -> {
            gate.requireCanAct(foregroundPkg())
            Effect(Moves(op, arg).run())
        }
        "write" -> { gate.requireCanAct(foregroundPkg()); write(arg) }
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
        return gate.allowSend(pkg, appLabel(pkg), what, typed, step.bool("allow_duplicate") == true, said, screenHeader())
    }

    /** Text in the top fifth of the screen: the open chat's name, the page title. */
    private fun screenHeader(): List<String> {
        val root = svc.rootInActiveWindow ?: return emptyList()
        val limit = svc.reader.screenSize().second * 0.2f
        val out = ArrayList<String>()
        val r = android.graphics.Rect()
        fun walk(n: AccessibilityNodeInfo?, depth: Int) {
            if (n == null || depth > 25 || out.size >= 30) return
            n.getBoundsInScreen(r)
            if (r.top > limit) return
            listOfNotNull(n.text?.toString(), n.contentDescription?.toString()).firstOrNull { it.isNotBlank() }?.let { out += it.take(80) }
            for (i in 0 until n.childCount) walk(n.getChild(i), depth + 1)
        }
        walk(root, 0)
        return out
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
            pointAt(t.x, t.y, if (long) "Holding here" else "Tapping here")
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
            if (!b.isEmpty) {
                pointAt(b.exactCenterX(), b.exactCenterY(), tapping(t.label, long))
                overlay.ripple(b.exactCenterX(), b.exactCenterY())
            }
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
        pointAt(b.exactCenterX(), b.exactCenterY(), tapping(t.label, long))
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
        Rect().also { node.getBoundsInScreen(it) }.takeIf { !it.isEmpty }?.let { b ->
            pointAt(b.exactCenterX(), b.exactCenterY(), narrate("type", JsonPrimitive(text)) ?: "Typing")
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
            if (container != null) fingerScroll(container, want)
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
            if (action != null) fingerScroll(list.node, want)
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

    /**
     * "draw": {"strokes": [[[x,y],[x,y],…], …]}  (normalized 0–1)
     * Each stroke is one pen-down line through its points, drawn as a smooth curve
     * at a steady hand's speed. "smooth": false keeps sharp corners (straight lines).
     */
    private suspend fun draw(arg: JsonElement): Effect {
        val o = arg as? JsonObject ?: throw StepError("BAD_ARGS", "draw needs {svg: \"M…\", in: [x,y,w,h]} or {strokes: [[[x,y],…],…]}")
        if (o["svg"] != null) return drawSvg(o)
        val list = o["strokes"]?.jsonArray ?: throw StepError("BAD_ARGS", "draw needs \"svg\" path data or \"strokes\": [[[x,y],…],…]")
        if (list.size > MAX_STROKES) throw StepError("BAD_ARGS", "At most $MAX_STROKES strokes per draw step")
        val (w, h) = svc.reader.screenSize()
        val smooth = o.bool("smooth") != false
        val paths = list.mapIndexed { i, s ->
            val pts = (s as? JsonArray ?: throw StepError("BAD_ARGS", "Stroke ${i + 1} must be a list of [x, y]")).map { p ->
                val a = p as? JsonArray
                val x = a?.getOrNull(0)?.asText()?.toFloatOrNull()
                val y = a?.getOrNull(1)?.asText()?.toFloatOrNull()
                if (x == null || y == null || x !in 0f..1f || y !in 0f..1f) throw StepError("BAD_ARGS", "Stroke ${i + 1}: points are [x, y] in 0–1")
                x * w to y * h
            }
            if (pts.isEmpty()) throw StepError("BAD_ARGS", "Stroke ${i + 1} is empty")
            if (smooth) Handwriting.smooth(pts) else android.graphics.Path().apply {
                moveTo(pts[0].first, pts[0].second); pts.drop(1).forEach { lineTo(it.first, it.second) }
                if (pts.size == 1) lineTo(pts[0].first + 1, pts[0].second + 1)
            }
        }
        val bg = pen(paths, DRAW_DP_S)
        return Effect("${paths.size} strokes$bg", settle = bg.isEmpty())
    }

    /**
     * "draw": {"svg": "M20 30 C…", "in": [0.1, 0.25, 0.8, 0.5], "view": [100, 100]}
     * A picture as SVG path data (one string, or a list of them), designed in a
     * view box (default 100×100) and fitted, centred, into the "in" box (0–1).
     * Every "M" starts a new pen stroke. Curves, arcs and lines all work.
     */
    private suspend fun drawSvg(o: JsonObject): Effect {
        val (w, h) = svc.reader.screenSize()
        val sources = when (val s = o["svg"]) {
            is JsonArray -> s.mapNotNull { it.asText() }
            else -> listOfNotNull(s?.asText())
        }.filter { it.isNotBlank() }
        if (sources.isEmpty()) throw StepError("BAD_ARGS", "svg is empty")
        val view = o["view"]?.jsonArray?.mapNotNull { it.asText()?.toFloatOrNull() }?.takeIf { it.size == 2 && it[0] > 0 && it[1] > 0 } ?: listOf(100f, 100f)
        val box = o["in"]?.jsonArray?.mapNotNull { it.asText()?.toFloatOrNull() }?.takeIf { it.size == 4 } ?: listOf(0.1f, 0.25f, 0.8f, 0.5f)
        val bx = box[0] * w; val by = box[1] * h; val bw = box[2] * w; val bh = box[3] * h
        val scale = minOf(bw / view[0], bh / view[1])
        val m = android.graphics.Matrix().apply {
            postScale(scale, scale)
            postTranslate(bx + (bw - view[0] * scale) / 2f, by + (bh - view[1] * scale) / 2f)
        }
        val strokes = ArrayList<android.graphics.Path>()
        for (d in sources) {
            val whole = try {
                androidx.core.graphics.PathParser.createPathFromPathData(d)
            } catch (e: Exception) {
                throw StepError("BAD_ARGS", "Couldn't read the SVG path data: ${e.message ?: "invalid"}")
            } ?: throw StepError("BAD_ARGS", "Couldn't read the SVG path data")
            whole.transform(m)
            // One pen stroke per subpath (each M…), in the order they were written.
            val measure = android.graphics.PathMeasure(whole, false)
            do {
                if (measure.length > 0.5f) {
                    val part = android.graphics.Path()
                    measure.getSegment(0f, measure.length, part, true)
                    strokes += part
                }
            } while (measure.nextContour())
        }
        if (strokes.size > MAX_STROKES) throw StepError("BAD_ARGS", "At most $MAX_STROKES strokes per draw step")
        val bg = pen(strokes, DRAW_DP_S)
        return Effect("${strokes.size} strokes$bg", settle = bg.isEmpty())
    }

    /**
     * "write": {"text": "Happy birthday", "at": [0.1, 0.3], "size": 0.05, "width": 0.85}
     * Writes by hand, in Pasiphae's joined cursive. at = top-left of the writing;
     * size = letter height (x-height) as a share of the screen width; it wraps
     * before x = width.
     */
    private suspend fun write(arg: JsonElement): Effect {
        val o = arg as? JsonObject
        val text = o?.str("text") ?: arg.asText() ?: throw StepError("BAD_ARGS", "write needs \"text\"")
        if (text.isBlank()) throw StepError("BAD_ARGS", "Nothing to write")
        if (text.length > 400) throw StepError("BAD_ARGS", "Write up to 400 characters per step")
        val (w, h) = svc.reader.screenSize()
        val at = o?.get("at")?.jsonArray
        val ax = at?.getOrNull(0)?.asText()?.toFloatOrNull() ?: 0.08f
        val ay = at?.getOrNull(1)?.asText()?.toFloatOrNull() ?: 0.3f
        val size = (o?.num("size")?.toFloat() ?: 0.05f).coerceIn(0.015f, 0.3f)
        val right = (o?.num("width")?.toFloat() ?: 0.92f).coerceIn(ax + 0.05f, 1f)
        val unknown = text.filter { !Handwriting.knows(it) }.toSet()
        val paths = Handwriting.strokes(text, ax * w, ay * h, size * w, right * w)
        // Android samples an injected touch about every 16 ms along its path, so a
        // pen that's too fast for the letter size turns curves into corners. Pace
        // the pen by the letters instead: about four x-heights a second.
        val dpPerS = (size * w * WRITE_XHEIGHTS_S / svc.resources.displayMetrics.density).coerceIn(90f, WRITE_DP_S)
        val bg = pen(paths, dpPerS)
        return Effect((if (unknown.isEmpty()) "writing ${text.length} chars" else "writing it; can't write ${unknown.joinToString("")}") + bg, settle = bg.isEmpty())
    }

    /**
     * Puts each path down as one pen stroke, the pointer moving with the pen.
     *
     * Writing takes a while, and Pasiphae shouldn't go blank meanwhile: when the
     * pen is the last thing in a batch, it writes in the background and the
     * batch answers at once, so the AI can keep thinking, plan the next part or
     * talk to you while the pen moves. The next batch waits for the pen first.
     * Returns "" when it finished here, or a note saying it's still writing.
     */
    private suspend fun pen(paths: List<android.graphics.Path>, dpPerSecond: Float): String {
        val pxPerMs = dpPerSecond * svc.resources.displayMetrics.density / 1000f
        val strokes = paths.map { p ->
            val len = android.graphics.PathMeasure(p, false).let { m -> var total = 0f; do { total += m.length } while (m.nextContour()); total }
            p to (len / pxPerMs).toLong().coerceIn(40, 29_000)
        }
        suspend fun put() {
            for ((p, ms) in strokes) {
                gate.requireActive()
                ControlIsland.ensure()
                overlay.show() // keep the outline up while the pen is out
                overlay.kind(PointerKind.PEN)
                if (!gestures.draw(p, ms)) throw StepError("GESTURE_FAILED", "A pen stroke was cancelled")
                delay(PEN_LIFT_MS)
            }
        }
        if (!penInBackground) { put(); return "" }
        val seconds = (strokes.sumOf { it.second + PEN_LIFT_MS + 150 } / 1000.0).let { Math.round(it).toInt() }
        penReport = null
        TouchWatcher.start(svc, "pen")
        ControlIsland.begin() // the pen still has the phone: the island stays
        penJob = background.launch {
            try {
                put()
                penReport = "the pen finished"
            } catch (e: StepError) {
                penReport = "the pen stopped: ${e.code} ${e.message}"
            } catch (e: CancellationException) {
                penReport = if (Core.haltedAt != 0L) "the user pressed Stop, so the pen stopped" else "the pen was interrupted"
            } catch (e: Exception) {
                penReport = "the pen stopped: $e"
            } finally {
                ControlIsland.end()
                TouchWatcher.stop("pen")
                overlay.kind(PointerKind.POINTER)
                overlay.hideSoon()
                penJob = null
            }
        }
        return " · still writing in the background (~${seconds}s); your next phone_act waits for it"
    }

    /** The pen at work after its batch answered (null when it's idle). */
    @Volatile private var penJob: kotlinx.coroutines.Job? = null

    /** Stop: the pen lifts mid-drawing and the pointer and outline let go, now. */
    fun halt() {
        penJob?.cancel()
        overlay.letGo()
    }
    @Volatile private var penReport: String? = null
    private var penInBackground = false
    private val background = kotlinx.coroutines.CoroutineScope(kotlinx.coroutines.SupervisorJob() + kotlinx.coroutines.Dispatchers.Default)

    /**
     * Every other kind of touch Android knows:
     *   double_tap T
     *   pinch {at: T|[x,y], scale: 2 (zoom in) | 0.5 (zoom out), ms}
     *   rotate {at, degrees: 90 (clockwise; negative = anticlockwise), ms}
     *   drag {from: T|[x,y], to: T|[x,y], hold_ms: 650, ms: 600}   press, hold, move, let go
     *   fling "up"|"down"|"left"|"right" | {dir, at}                a fast flick
     *   two_finger_swipe {dir, at, ms}
     *   gesture {fingers: [{path: [[x,y],…], start_ms, ms}, …]}       anything else, up to 10 fingers
     * Coordinates are 0–1 of the screen; T is anything tap takes.
     */
    private inner class Moves(val op: String, val arg: JsonElement) {
        val o = arg as? JsonObject
        val w = svc.reader.screenSize().first.toFloat()
        val h = svc.reader.screenSize().second.toFloat()

        suspend fun run(): String = when (op) {
            "double_tap" -> {
                val (x, y) = spot(arg, w / 2 to h / 2)
                pointAt(x, y, "Double-tapping")
                overlay.ripple(x, y)
                touch(listOf(Gestures.Finger(dot(x, y), 0, 40), Gestures.Finger(dot(x, y), 140, 40)))
                "double tap"
            }
            "pinch" -> {
                val (cx, cy) = spot(o?.get("at"), w / 2 to h / 2)
                val scale = (o?.num("scale") ?: 2.0).toFloat().coerceIn(0.1f, 10f)
                val ms = (o?.num("ms") ?: 450.0).toLong()
                val d0 = if (scale >= 1f) w * 0.10f else w * 0.38f
                val d1 = (d0 * scale).coerceIn(w * 0.04f, w * 0.9f)
                val k = 0.7071f / 2f
                touch(listOf(
                    Gestures.Finger(line(cx - d0 * k, cy - d0 * k, cx - d1 * k, cy - d1 * k), 0, ms),
                    Gestures.Finger(line(cx + d0 * k, cy + d0 * k, cx + d1 * k, cy + d1 * k), 0, ms),
                ))
                if (scale >= 1f) "zoomed in" else "zoomed out"
            }
            "rotate" -> {
                val (cx, cy) = spot(o?.get("at"), w / 2 to h / 2)
                val deg = (o?.num("degrees") ?: 90.0).toFloat()
                val ms = (o?.num("ms") ?: 600.0).toLong()
                val r = w * 0.16f
                fun arc(from: Float) = android.graphics.Path().apply {
                    val steps = 24
                    for (i in 0..steps) {
                        val a = Math.toRadians((from + deg * i / steps).toDouble())
                        val x = cx + r * kotlin.math.cos(a).toFloat()
                        val y = cy + r * kotlin.math.sin(a).toFloat()
                        if (i == 0) moveTo(x, y) else lineTo(x, y)
                    }
                }
                touch(listOf(Gestures.Finger(arc(-135f), 0, ms), Gestures.Finger(arc(45f), 0, ms)))
                "rotated ${deg.toInt()}°"
            }
            "drag" -> {
                val (x1, y1) = spot(o?.get("from") ?: throw StepError("BAD_ARGS", "drag needs \"from\""), 0f to 0f)
                val (x2, y2) = spot(o.get("to") ?: throw StepError("BAD_ARGS", "drag needs \"to\""), 0f to 0f)
                if (!gestures.drag(x1, y1, x2, y2, (o.num("hold_ms") ?: 650.0).toLong(), (o.num("ms") ?: 600.0).toLong())) {
                    throw StepError("GESTURE_FAILED", "The drag was cancelled")
                }
                "dragged"
            }
            "fling" -> {
                val dir = o?.str("dir") ?: arg.asText() ?: "up"
                val (cx, cy) = spot(o?.get("at"), w / 2 to h / 2)
                val (dx, dy) = dirVector(dir, w * 0.45f, h * 0.45f)
                touch(listOf(Gestures.Finger(line(cx - dx / 2, cy - dy / 2, cx + dx / 2, cy + dy / 2), 0, 110)))
                "flung $dir"
            }
            "two_finger_swipe" -> {
                val dir = o?.str("dir") ?: arg.asText() ?: "up"
                val (cx, cy) = spot(o?.get("at"), w / 2 to h / 2)
                val ms = (o?.num("ms") ?: 320.0).toLong()
                val (dx, dy) = dirVector(dir, w * 0.4f, h * 0.35f)
                val gap = w * 0.06f
                val (ox, oy) = if (dx != 0f) 0f to gap else gap to 0f
                touch(listOf(
                    Gestures.Finger(line(cx - ox - dx / 2, cy - oy - dy / 2, cx - ox + dx / 2, cy - oy + dy / 2), 0, ms),
                    Gestures.Finger(line(cx + ox - dx / 2, cy + oy - dy / 2, cx + ox + dx / 2, cy + oy + dy / 2), 0, ms),
                ))
                "two-finger swipe $dir"
            }
            "gesture" -> {
                val list = o?.get("fingers")?.jsonArray ?: throw StepError("BAD_ARGS", "gesture needs \"fingers\": [{path, start_ms, ms}]")
                val fingers = list.mapIndexed { i, f ->
                    val fo = f as? JsonObject ?: throw StepError("BAD_ARGS", "finger ${i + 1} must be {path, start_ms, ms}")
                    val pts = fo["path"]?.jsonArray?.map { p ->
                        val a = p as? JsonArray
                        val x = a?.getOrNull(0)?.asText()?.toFloatOrNull()
                        val y = a?.getOrNull(1)?.asText()?.toFloatOrNull()
                        if (x == null || y == null || x !in 0f..1f || y !in 0f..1f) throw StepError("BAD_ARGS", "finger ${i + 1}: points are [x, y] in 0–1")
                        x * w to y * h
                    } ?: throw StepError("BAD_ARGS", "finger ${i + 1} needs a path")
                    if (pts.isEmpty()) throw StepError("BAD_ARGS", "finger ${i + 1} has an empty path")
                    val path = android.graphics.Path().apply {
                        moveTo(pts[0].first, pts[0].second)
                        pts.drop(1).forEach { lineTo(it.first, it.second) }
                    }
                    Gestures.Finger(path, (fo.num("start_ms") ?: 0.0).toLong(), (fo.num("ms") ?: 300.0).toLong())
                }
                if (fingers.size > 10) throw StepError("BAD_ARGS", "Up to 10 fingers")
                touch(fingers)
                "${fingers.size}-finger gesture"
            }
            else -> throw StepError("BAD_STEP", "Unknown op $op")
        }

        private suspend fun touch(f: List<Gestures.Finger>) {
            if (!gestures.fingers(f)) throw StepError("GESTURE_FAILED", "The gesture was cancelled")
        }

        private fun dot(x: Float, y: Float) = android.graphics.Path().apply { moveTo(x, y) }
        private fun line(x1: Float, y1: Float, x2: Float, y2: Float) = android.graphics.Path().apply {
            moveTo(x1.coerceIn(1f, w - 1), y1.coerceIn(1f, h - 1)); lineTo(x2.coerceIn(1f, w - 1), y2.coerceIn(1f, h - 1))
        }

        /** The way the finger moves for a direction (finger "up" moves content down the page). */
        private fun dirVector(dir: String, dx: Float, dy: Float) = when (dir.lowercase()) {
            "up" -> 0f to -dy
            "down" -> 0f to dy
            "left" -> -dx to 0f
            "right" -> dx to 0f
            else -> throw StepError("BAD_ARGS", "dir is up, down, left or right")
        }

        /** [x,y] in 0–1, or anything tap takes (its centre). */
        private fun spot(spec: JsonElement?, default: Pair<Float, Float>): Pair<Float, Float> {
            if (spec == null) return default
            (spec as? JsonArray)?.let { a ->
                val x = a.getOrNull(0)?.asText()?.toFloatOrNull()
                val y = a.getOrNull(1)?.asText()?.toFloatOrNull()
                if (x != null && y != null && x in 0f..1f && y in 0f..1f) return x * w to y * h
            }
            return when (val t = targets.resolve(spec)) {
                is Target.Point -> t.x to t.y
                is Target.Node -> t.bounds().let { b ->
                    if (b.isEmpty) throw StepError("NOT_VISIBLE", "\"${t.label}\" is not on screen")
                    b.exactCenterX() to b.exactCenterY()
                }
            }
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
        val OPS = listOf(
            "open_app", "open_url", "tap", "long_press", "double_tap", "type", "key", "scroll", "read", "swipe", "fling",
            "two_finger_swipe", "pinch", "rotate", "drag", "gesture", "draw", "write", "wait_for", "sleep",
        )
        /** Pen speeds, in dp per second: a calm hand for writing, a little quicker for drawing. */
        const val WRITE_DP_S = 330f
        const val WRITE_XHEIGHTS_S = 4f
        const val DRAW_DP_S = 240f
        const val MAX_STROKES = 300
        /** Labels like "@2131823438": an app forgot to resolve its string resource. */
        private val UNRESOLVED_LABEL = Regex("^@\\d+$")
        const val MAX_READ_SCROLLS = 25
        const val FINGER_SCROLL_MS = 260L
        const val PEN_LIFT_MS = 30L
        const val FIELD_WAIT_MS = 2500L
        const val RETYPE_DELAY_MS = 400L
        const val MAX_STEPS = 40
        const val TAP_MS = 40L
        const val LONG_PRESS_MS = 650L
        const val FOCUS_MS = 60L
        const val WAIT_POLL_MS = 80L
    }
}
