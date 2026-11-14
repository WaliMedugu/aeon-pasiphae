package com.blueparticlestudios.pasiphae.core.screen

import android.graphics.Rect
import android.view.WindowManager
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityNodeInfo.AccessibilityAction
import android.view.accessibility.AccessibilityWindowInfo
import com.blueparticlestudios.pasiphae.core.PasiphaeService
import com.blueparticlestudios.pasiphae.core.now

/**
 * Turns the live accessibility tree into a [Snapshot]: numbered, merged, pruned
 * lines that read like a screen reader would say them.
 *
 * Pipeline per window: walk → (skip invisible) → isWorthShowing → merge row text
 * into its clickable parent → number → render.
 */
class ScreenReader(private val svc: PasiphaeService) {

    /** The last snapshot Claude was shown. `[ref]` numbers refer to this one. */
    @Volatile var last: Snapshot? = null
        private set

    /**
     * @param remember true when the result is shown to Claude (refs become valid);
     *   false for internal checks (expect, wait_for, selector lookups) so they
     *   never invalidate refs Claude is holding.
     */
    /** Screen area in px², refreshed per read; used for NodeFacts.screenFraction. */
    @Volatile private var screenArea = 1L

    fun snapshot(remember: Boolean = true): Snapshot {
        val t0 = now()
        val (width, height) = screenSize()
        screenArea = maxOf(1L, width.toLong() * height)
        val roots = collectRoots(width, height)
        val out = ArrayList<Building>()
        val budget = intArrayOf(MAX_NODES)
        roots.windows.forEachIndexed { wi, w ->
            walk(roots.nodes[wi], Walk(w.pkg, wi, out, budget), depth = 0, anchor = w.pkg, merge = null)
        }
        val elements = assignRefs(out.map { it.freeze(ref = 0) }, if (remember) last else null, roots.activePkg)
        val id = Integer.toHexString(elements.joinToString("\n") { it.fingerprint + it.flags + it.value }.hashCode())
            .padStart(8, '0').takeLast(6)
        val hidden = roots.windows.isEmpty()
        val snap = Snapshot(
            id = id,
            pkg = roots.activePkg ?: svc.foregroundClassPkg.takeIf { hidden },
            hidden = hidden,
            activity = svc.foregroundClass?.takeIf { roots.activePkg != null && svc.foregroundClassPkg == roots.activePkg },
            width = width,
            height = height,
            keyboard = roots.keyboard,
            windows = roots.windows,
            elements = elements,
            takenAt = t0,
            tookMs = now() - t0,
        )
        if (remember) last = snap
        return snap
    }

    /**
     * Stable ref numbers: an element Claude already saw keeps its number on the
     * next screen of the same app, so after an action Claude only needs the lines
     * that changed (see Snapshot.renderUpdate). New elements get fresh numbers.
     */
    private fun assignRefs(fresh: List<Element>, prev: Snapshot?, pkg: String?): List<Element> {
        if (prev == null || prev.pkg != pkg || prev.elements.isEmpty()) return fresh.mapIndexed { i, e -> e.withRef(i + 1) }
        val previous = HashMap<String, Int>(prev.elements.size * 2)
        for (e in prev.elements) previous.putIfAbsent(e.fingerprint, e.ref)
        val used = HashSet<Int>()
        val refs = IntArray(fresh.size)
        fresh.forEachIndexed { i, e ->
            val r = previous[e.fingerprint]
            if (r != null && used.add(r)) refs[i] = r
        }
        var next = (prev.elements.maxOf { it.ref }).coerceAtLeast(fresh.size) + 1
        return fresh.mapIndexed { i, e ->
            val r = if (refs[i] != 0) refs[i] else next++
            e.withRef(r)
        }
    }

    /**
     * Debug view: every node with its raw facts, before pruning and merging.
     * Flags: C clickable · L long-clickable · E editable · K checkable · S scrollable · ! invisible
     */
    fun rawDump(maxNodes: Int = 600): String {
        val (width, height) = screenSize()
        screenArea = maxOf(1L, width.toLong() * height)
        val roots = collectRoots(width, height)
        val sb = StringBuilder()
        val r = Rect()
        var count = 0
        fun dump(n: AccessibilityNodeInfo, depth: Int) {
            if (++count > maxNodes) return
            val f = facts(n, r)
            val flags = buildString {
                if (f.clickable) append('C'); if (f.longClickable) append('L'); if (f.editable) append('E')
                if (f.checkable) append('K'); if (f.scrollable) append('S'); if (!f.visible) append('!')
            }
            sb.append("  ".repeat(depth)).append(f.className)
            if (flags.isNotEmpty()) sb.append(" [").append(flags).append(']')
            if (f.scrollable) sb.append(' ').append(Scrolling.flag(n))
            f.viewId?.let { sb.append(" #").append(it) }
            f.text?.let { sb.append(" text=\"").append(it.take(60)).append('"') }
            f.desc?.let { sb.append(" desc=\"").append(it.take(60)).append('"') }
            f.hint?.let { sb.append(" hint=\"").append(it.take(40)).append('"') }
            sb.append(' ').append(r.toShortString()).append(" show=").append(if (f.visible) isWorthShowing(f) else "-").append('\n')
            for (i in 0 until n.childCount) n.getChild(i)?.let { dump(it, depth + 1) }
        }
        roots.windows.forEachIndexed { i, w ->
            sb.append("── ").append(w.kind).append(": ").append(w.pkg).append('\n')
            dump(roots.nodes[i], 0)
        }
        if (count > maxNodes) sb.append("… truncated at $maxNodes nodes\n")
        return sb.toString()
    }

    fun screenSize(): Pair<Int, Int> = try {
        val b = svc.getSystemService(WindowManager::class.java).currentWindowMetrics.bounds
        b.width() to b.height()
    } catch (e: Exception) {
        val m = svc.resources.displayMetrics
        m.widthPixels to m.heightPixels
    }

    // ── windows ────────────────────────────────────────────────────────────

    private class Roots(
        val windows: List<WindowInfo>,
        val nodes: List<AccessibilityNodeInfo>,
        val activePkg: String?,
        val keyboard: Boolean,
    )

    /**
     * Top-most first, so a dialog is read before the screen behind it.
     * Skips: the keyboard (reported as a flag), our own overlay, split-screen
     * divider, and small system windows (status/nav bar). A large or active
     * system window (notification shade, permission prompt) is kept.
     */
    private fun collectRoots(width: Int, height: Int): Roots {
        val infos = ArrayList<WindowInfo>()
        val nodes = ArrayList<AccessibilityNodeInfo>()
        var keyboard = false
        var activePkg: String? = null
        val r = Rect()
        val windows = try { svc.windows } catch (e: Exception) { emptyList() }
        for (w in windows.sortedByDescending { it.layer }) {
            when (w.type) {
                AccessibilityWindowInfo.TYPE_INPUT_METHOD -> { keyboard = true; continue }
                AccessibilityWindowInfo.TYPE_APPLICATION -> Unit
                AccessibilityWindowInfo.TYPE_SYSTEM -> {
                    w.getBoundsInScreen(r)
                    val big = r.width().toLong() * r.height() > 0.3 * width * height
                    if (!(w.isActive || w.isFocused || big)) continue
                }
                else -> continue
            }
            val root = w.root ?: continue
            val pkg = root.packageName?.toString() ?: continue
            if (pkg == svc.packageName) continue
            if (w.isActive && activePkg == null) activePkg = pkg
            infos += WindowInfo(pkg, if (w.type == AccessibilityWindowInfo.TYPE_SYSTEM) "system" else "app", w.isActive)
            nodes += root
        }
        if (nodes.isEmpty()) {
            svc.rootInActiveWindow?.let { root ->
                val pkg = root.packageName?.toString()
                if (pkg != null && pkg != svc.packageName) {
                    infos += WindowInfo(pkg, "app", true); nodes += root; activePkg = pkg
                }
            }
        }
        return Roots(infos, nodes, activePkg ?: infos.firstOrNull()?.pkg, keyboard)
    }

    // ── tree walk ─────────────────────────────────────────────────────────

    private class Walk(val pkg: String, val window: Int, val out: MutableList<Building>, val budget: IntArray) {
        val rect = Rect()
    }

    /** An element under construction: its label isn't final until its children are walked. */
    private class Building(
        val facts: NodeFacts,
        val role: String,
        val depth: Int,
        val bounds: Rect,
        val anchor: String,
        val pkg: String,
        val window: Int,
        val node: AccessibilityNodeInfo,
        val inList: Boolean,
    ) {
        val merged = ArrayList<String>(4)

        fun absorb(f: NodeFacts) {
            for (s in arrayOf(f.text, f.desc, f.stateDescription)) {
                if (!s.isNullOrBlank() && merged.size < MAX_MERGED && s !in merged) merged += s
            }
        }

        fun freeze(ref: Int): Element {
            val f = facts
            val label = if (role == "field") {
                f.hint ?: f.desc ?: merged.firstOrNull() ?: ""
            } else {
                (listOfNotNull(f.text, f.desc) + merged).distinct().joinToString(" · ")
            }.clean()
            val value = if (role != "field") null else when {
                f.password -> if (f.text.isNullOrEmpty()) "" else "•••"
                else -> f.text.orEmpty().clean(MAX_VALUE)
            }
            val flags = buildList {
                if (f.selected) add("selected")
                if (f.checkable) add(if (f.checked) "on" else "off")
                if (!f.enabled) add("disabled")
                if (f.focused && role == "field") add("focused")
                if (f.scrollable) add(Scrolling.flag(node))
                if (f.longClickable && !f.clickable) add("long-press")
                if (!f.checkable && f.stateDescription != null && f.stateDescription !in merged) add("(${f.stateDescription.clean(40)})")
                if (label.isEmpty() && f.viewId != null) add("id=${f.viewId}")
            }
            val fingerprint = "$pkg|$role|${f.viewId}|${norm48(label)}|$anchor"
            return Element(ref, role, label, value, flags, depth, bounds, f.viewId, fingerprint, window, node, inList)
        }
    }

    private fun walk(node: AccessibilityNodeInfo, w: Walk, depth: Int, anchor: String, merge: Building?, inList: Boolean = false) {
        if (--w.budget[0] < 0) return
        val f = facts(node, w.rect)
        if (!f.visible) return
        val myAnchor = f.viewId ?: anchor
        // Inside a row, a nested control gets its own line only if it says what it
        // is (or is a field/toggle). Unlabelled wrappers like WhatsApp's per-row
        // "contact_selector" would add a meaningless line to every chat.
        val shown = if (merge == null) {
            isWorthShowing(f)
        } else {
            f.isActionable && (f.hasText || f.editable || f.checkable) && isWorthShowing(f)
        }

        if (shown) {
            val b = Building(f, roleOf(f), depth, Rect(w.rect), myAnchor, w.pkg, w.window, node, inList)
            w.out += b
            // A clickable *row* swallows its children's text. A list doesn't, and
            // neither does a big clickable panel: its contents stay separate lines.
            val childMerge = if (f.isActionable && !f.scrollable && f.screenFraction < ROW_MAX_FRACTION) b else null
            forEachChild(node) { i, c -> walk(c, w, depth + 1, "$myAnchor/$i", childMerge, inList || f.scrollable) }
        } else {
            merge?.absorb(f)
            forEachChild(node) { i, c -> walk(c, w, depth, "$myAnchor/$i", merge, inList || f.scrollable) }
        }
    }

    private inline fun forEachChild(node: AccessibilityNodeInfo, block: (Int, AccessibilityNodeInfo) -> Unit) {
        for (i in 0 until node.childCount) node.getChild(i)?.let { block(i, it) }
    }

    private fun facts(n: AccessibilityNodeInfo, r: Rect): NodeFacts {
        n.getBoundsInScreen(r)
        val showingHint = n.isShowingHintText
        val raw = meaningful(n.text?.toString()).orEmpty()
        val hint = n.hintText?.toString()?.trim()?.ifEmpty { null } ?: raw.takeIf { showingHint && it.isNotEmpty() }
        @Suppress("DEPRECATION")
        return NodeFacts(
            className = n.className?.toString()?.substringAfterLast('.').orEmpty(),
            text = if (showingHint) null else raw.ifEmpty { null },
            desc = meaningful(n.contentDescription?.toString()),
            hint = hint,
            viewId = n.viewIdResourceName?.substringAfter(":id/"),
            clickable = n.isClickable,
            longClickable = n.isLongClickable,
            editable = n.isEditable,
            checkable = n.isCheckable,
            checked = n.isChecked,
            selected = n.isSelected,
            scrollable = n.isScrollable,
            focused = n.isFocused,
            enabled = n.isEnabled,
            password = n.isPassword,
            visible = n.isVisibleToUser && r.width() > 0 && r.height() > 0,
            widthPx = r.width(),
            heightPx = r.height(),
            childCount = n.childCount,
            stateDescription = n.stateDescription?.toString()?.trim()?.ifEmpty { null },
            screenFraction = (r.width().toLong() * r.height()).toFloat() / screenArea,
        )
    }

    companion object {
        /** Hard stop for pathological trees (huge WebViews). */
        const val MAX_NODES = 2500
        const val MAX_MERGED = 8
        /** Above this share of the screen, a clickable is a panel, not a row. */
        const val ROW_MAX_FRACTION = 0.25f
        const val MAX_LABEL = 160
        const val MAX_VALUE = 300

        private val INVISIBLE = Regex("[\u200B-\u200F\u202A-\u202E\u2066-\u2069\uFEFF]")
        private val RESOURCE_NUMBER = Regex("^@?[0-9]{6,}$")
        private val INTERNAL_NAME = Regex("^[a-z][a-z0-9]*(_[a-z0-9]+)+$")

        /**
         * Text worth Claude's tokens. Drops what apps leak by accident: raw resource
         * numbers ("2131232931", "@2131823438"), internal view names
         * ("avatar_container", "feed_snap_smart_cta_button") and invisible
         * direction marks. Seen in Snapchat and TikTok.
         */
        fun meaningful(s: String?): String? {
            val t = s?.replace(INVISIBLE, "")?.trim()?.ifEmpty { null } ?: return null
            if (RESOURCE_NUMBER.matches(t) || INTERNAL_NAME.matches(t)) return null
            return t
        }

        fun roleOf(f: NodeFacts): String {
            val c = f.className
            return when {
                f.editable -> "field"
                c.endsWith("Switch") || c.endsWith("SwitchCompat") || c.endsWith("SwitchMaterial") -> "switch"
                c.endsWith("CheckBox") -> "checkbox"
                c.endsWith("RadioButton") -> "radio"
                f.scrollable -> "list"
                c.endsWith("Button") -> "button"
                c.endsWith("ImageView") || c == "Image" -> if (f.clickable) "button" else "image"
                f.clickable || f.longClickable -> "item"
                else -> "text"
            }
        }

        private fun String.clean(max: Int = MAX_LABEL): String {
            val s = replace('"', '\'').replace(Regex("\\s+"), " ").trim()
            return if (s.length <= max) s else s.take(max - 1) + "…"
        }

        private fun norm48(s: String) = s.lowercase().take(48)
    }
}
