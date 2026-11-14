package com.blueparticlestudios.pasiphae.core.act

import android.graphics.Rect
import android.view.accessibility.AccessibilityNodeInfo
import com.blueparticlestudios.pasiphae.core.PasiphaeService
import com.blueparticlestudios.pasiphae.core.StepError
import com.blueparticlestudios.pasiphae.core.int
import com.blueparticlestudios.pasiphae.core.bool
import com.blueparticlestudios.pasiphae.core.norm
import com.blueparticlestudios.pasiphae.core.screen.Element
import com.blueparticlestudios.pasiphae.core.str
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.jsonPrimitive

sealed interface Target {
    class Node(val node: AccessibilityNodeInfo, val label: String, val inList: Boolean = false) : Target {
        fun bounds(): Rect = Rect().also { node.getBoundsInScreen(it) }
    }
    class Point(val x: Float, val y: Float) : Target
}

/**
 * Resolves what Claude points at into something the phone can touch.
 *
 *   12                         → ref from the last screen Claude saw
 *   "Send"                     → text/description match
 *   {"ref": 12}
 *   {"text": "Ada", "exact": true, "nth": 2}
 *   {"id": "send"}             → resource id
 *   {"xy": [0.5, 0.9]}         → normalized screen position (canvas/games only)
 *
 * Never guesses: an ambiguous match fails with the candidates listed.
 */
class Targets(private val svc: PasiphaeService) {
    private companion object {
        const val REFIND_TRIES = 4
        const val REFIND_GAP_MS = 120L
    }

    fun resolve(spec: JsonElement): Target = when (spec) {
        is JsonPrimitive ->
            if (!spec.isString && spec.doubleOrNull != null) byRef(spec.jsonPrimitive.content.toDouble().toInt())
            else byText(spec.content, exact = false, nth = null)
        is JsonObject -> {
            val o = spec
            when {
                o.int("ref") != null -> byRef(o.int("ref")!!)
                o["xy"] != null -> point(o["xy"]!!)
                o.str("text") != null -> byText(o.str("text")!!, o.bool("exact") == true, o.int("nth"))
                o.str("desc") != null -> byText(o.str("desc")!!, o.bool("exact") == true, o.int("nth"))
                o.str("id") != null -> byId(o.str("id")!!, o.int("nth"))
                else -> throw StepError("BAD_TARGET", "Target needs one of: ref, text, desc, id, xy")
            }
        }
        else -> throw StepError("BAD_TARGET", "Target must be a ref number, a text string, or an object")
    }

    /** Like [resolve] but a point is not acceptable (typing, scrolling a specific list). */
    fun resolveNode(spec: JsonElement): Target.Node =
        resolve(spec) as? Target.Node ?: throw StepError("BAD_TARGET", "This step needs an element, not a screen position")

    /**
     * A ref is only trusted as-is if nothing on screen has changed since Claude
     * saw it. Otherwise it is re-found by fingerprint on a fresh read, because
     * list rows get recycled: the same view can now show a *different* chat,
     * and tapping it would act on the wrong person.
     */
    private fun byRef(ref: Int): Target.Node {
        val snap = svc.reader.last ?: throw StepError("NO_SCREEN", "No screen seen yet. Observe first, or target by text.")
        val el = snap.byRef(ref) ?: throw StepError("BAD_REF", "No [$ref] on screen ${snap.id} (it has ${snap.elements.size} elements).")
        val unchanged = svc.settle.lastChangeAt <= snap.takenAt
        if (unchanged && el.node.refresh() && el.node.isVisibleToUser) return Target.Node(el.node, el.label, el.inList)

        // Live screens (comment feeds, chats) re-layout constantly; give the element
        // a few short chances to be found again before calling it gone.
        repeat(REFIND_TRIES) { attempt ->
            val fresh = svc.reader.snapshot(remember = false)
            val match = fresh.elements.firstOrNull { it.fingerprint == el.fingerprint }
                ?: fresh.elements.filter { el.label.isNotEmpty() && it.role == el.role && it.label == el.label }.singleOrNull()
                ?: fresh.elements.filter { el.viewId != null && it.role == el.role && it.viewId == el.viewId }.singleOrNull()
            if (match != null) return Target.Node(match.node, match.label, match.inList)
            if (attempt < REFIND_TRIES - 1) Thread.sleep(REFIND_GAP_MS)
        }
        throw StepError("STALE_REF", "[$ref] ${el.role} \"${el.label}\" is no longer on screen. Target it by text, or observe again.")
    }

    private fun byText(text: String, exact: Boolean, nth: Int?): Target.Node {
        val snap = svc.reader.snapshot(remember = false)
        val q = norm(text)
        if (q.isEmpty()) throw StepError("BAD_TARGET", "Empty text target")
        fun hay(e: Element) = listOfNotNull(norm(e.label), e.value?.let(::norm))
        val exactHits = snap.elements.filter { e -> hay(e).any { it == q } }
        val containsHits = snap.elements.filter { e -> hay(e).any { it.contains(q) } }
        // Something you can act on beats a heading with the same words:
        // "About phone" should hit the menu row, not the page title.
        val pool = when {
            exact -> exactHits
            exactHits.any { !it.isPassive } -> exactHits.filterNot { it.isPassive }
            containsHits.any { !it.isPassive } -> containsHits.filterNot { it.isPassive }
            exactHits.isNotEmpty() -> exactHits
            else -> containsHits
        }
        val hit = choose(pool, nth, "\"$text\"")
        return Target.Node(hit.node, text, hit.inList)
    }

    private fun byId(id: String, nth: Int?): Target.Node {
        val snap = svc.reader.snapshot(remember = false)
        val pool = snap.elements.filter { it.viewId == id }
        val hit = choose(pool, nth, "id=$id")
        return Target.Node(hit.node, id, hit.inList)
    }

    private fun choose(pool: List<Element>, nth: Int?, what: String): Element {
        if (pool.isEmpty()) throw StepError("NOT_FOUND", "Nothing matching $what on screen.")
        if (nth != null) {
            return pool.getOrNull(nth - 1)
                ?: throw StepError("NOT_FOUND", "Only ${pool.size} matches for $what; nth=$nth is out of range.")
        }
        if (pool.size == 1) return pool[0]
        // Prefer the one thing you can actually act on over headings/labels with the same text.
        val actionable = pool.filterNot { it.isPassive }
        if (actionable.size == 1) return actionable[0]
        val list = pool.take(6).joinToString("; ") { "${it.role} \"${it.label}\"" }
        throw StepError("AMBIGUOUS", "${pool.size} matches for $what: $list. Add \"nth\" (1-based) or be more specific.")
    }

    private fun point(xy: JsonElement): Target.Point {
        val a = xy as? JsonArray
        val x = a?.getOrNull(0)?.jsonPrimitive?.doubleOrNull
        val y = a?.getOrNull(1)?.jsonPrimitive?.doubleOrNull
        if (x == null || y == null || x !in 0.0..1.0 || y !in 0.0..1.0) {
            throw StepError("BAD_TARGET", "xy must be [x, y] with both between 0 and 1")
        }
        val (w, h) = svc.reader.screenSize()
        return Target.Point((x * w).toFloat(), (y * h).toFloat())
    }
}
