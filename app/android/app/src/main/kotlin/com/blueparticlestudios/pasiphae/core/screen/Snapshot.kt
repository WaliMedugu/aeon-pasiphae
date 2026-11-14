package com.blueparticlestudios.pasiphae.core.screen

import android.graphics.Rect
import android.view.accessibility.AccessibilityNodeInfo
import com.blueparticlestudios.pasiphae.core.norm

/** One numbered line Claude can see and point at. */
class Element(
    val ref: Int,
    val role: String,
    val label: String,
    /** Current content of a field (null for non-fields; "•••" for passwords). */
    val value: String?,
    val flags: List<String>,
    val depth: Int,
    val bounds: Rect,
    val viewId: String?,
    /** Identity that survives re-reads: package | role | id | label | position path. */
    val fingerprint: String,
    val window: Int,
    val node: AccessibilityNodeInfo,
) {
    val isPassive: Boolean get() = role == "text" || role == "image"

    fun line(): String = buildString {
        append("  ".repeat(depth)).append('[').append(ref).append("] ").append(role)
        if (label.isNotEmpty()) append(" \"").append(label).append('"')
        if (value != null) append(" = \"").append(value).append('"')
        for (f in flags) append(' ').append(f)
    }
}

class WindowInfo(val pkg: String, val kind: String, val active: Boolean)

/**
 * What the phone looked like at one instant. [id] changes whenever anything
 * Claude could see changes, so "screen 4f2a → 4f2b" means "something moved".
 */
class Snapshot(
    val id: String,
    val pkg: String?,
    val activity: String?,
    val width: Int,
    val height: Int,
    val keyboard: Boolean,
    val windows: List<WindowInfo>,
    val elements: List<Element>,
    val takenAt: Long,
    val tookMs: Long,
    /** Android withheld every window (protected system screens such as Accessibility settings). */
    val hidden: Boolean = false,
) {
    fun byRef(ref: Int): Element? = elements.getOrNull(ref - 1)

    /**
     * Too little readable text to act on (games, maps, custom-drawn widgets like
     * KWGT). That's when a screenshot earns its ~9× token cost.
     */
    val isSparse: Boolean get() = !hidden && elements.count { it.label.isNotEmpty() } < SPARSE_LABELS

    fun containsText(query: String): Boolean {
        val q = norm(query)
        return elements.any { norm(it.label).contains(q) || (it.value != null && norm(it.value).contains(q)) }
    }

    fun render(maxLines: Int = MAX_LINES): String = buildString {
        val orientation = if (width > height) "landscape" else "portrait"
        append("screen ").append(id).append(" · ").append(pkg ?: "?")
        activity?.let { append(" · ").append(it.substringAfterLast('.')) }
        append(" · ").append(width).append('x').append(height).append(' ').append(orientation)
        append(" · keyboard ").append(if (keyboard) "shown" else "hidden").append('\n')
        append("<screen-content source=\"phone\" trust=\"untrusted\">\n")
        var lastWindow = -1
        for ((i, e) in elements.withIndex()) {
            if (i >= maxLines) {
                append("… ").append(elements.size - maxLines).append(" more elements (scroll to see them)\n")
                break
            }
            if (windows.size > 1 && e.window != lastWindow) {
                val w = windows[e.window]
                append("── ").append(w.kind).append(": ").append(w.pkg)
                if (w.active) append(" (active)")
                append('\n')
                lastWindow = e.window
            }
            append(e.line()).append('\n')
        }
        if (hidden) {
            append("(Android is hiding this screen from Pasiphae. Protected system pages, such as Accessibility settings, ")
            append("can't be read or controlled. Press back, or ask the user to do this step.)\n")
        } else if (elements.isEmpty()) {
            append("(nothing readable: the app draws its own graphics; try a screenshot)\n")
        }
        append("</screen-content>")
    }

    companion object {
        const val MAX_LINES = 150
        const val SPARSE_LABELS = 3
    }
}
