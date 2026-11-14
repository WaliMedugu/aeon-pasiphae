package com.blueparticlestudios.pasiphae.core.screen

import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityNodeInfo.AccessibilityAction

/**
 * Which way a scrollable container can actually move, and the action that does it.
 *
 * Generic SCROLL_FORWARD says nothing about direction: on TikTok the outer
 * pager's "forward" is a sideways swipe into the advertiser's page. So we
 * prefer explicit directional actions, then forward/backward only when the
 * layout's orientation is known. Everything else is "unknown" and loses to a
 * real finger swipe.
 */
object Scrolling {

    enum class Dir(val arrow: Char) { DOWN('↓'), UP('↑'), LEFT('←'), RIGHT('→') }

    /** Direction → accessibility action id that moves the content that way. */
    fun moves(node: AccessibilityNodeInfo): Map<Dir, Int> {
        val ids = node.actionList.map { it.id }.toSet()
        val out = LinkedHashMap<Dir, Int>()
        fun pick(dir: Dir, vararg actions: AccessibilityAction) {
            actions.firstOrNull { it.id in ids }?.let { out[dir] = it.id }
        }
        pick(Dir.DOWN, AccessibilityAction.ACTION_SCROLL_DOWN, AccessibilityAction.ACTION_PAGE_DOWN)
        pick(Dir.UP, AccessibilityAction.ACTION_SCROLL_UP, AccessibilityAction.ACTION_PAGE_UP)
        pick(Dir.LEFT, AccessibilityAction.ACTION_SCROLL_LEFT, AccessibilityAction.ACTION_PAGE_LEFT)
        pick(Dir.RIGHT, AccessibilityAction.ACTION_SCROLL_RIGHT, AccessibilityAction.ACTION_PAGE_RIGHT)
        if (out.isNotEmpty()) return out

        val fwd = AccessibilityAction.ACTION_SCROLL_FORWARD.id
        val back = AccessibilityAction.ACTION_SCROLL_BACKWARD.id
        when (orientation(node)) {
            Orientation.VERTICAL -> { if (fwd in ids) out[Dir.DOWN] = fwd; if (back in ids) out[Dir.UP] = back }
            Orientation.HORIZONTAL -> { if (fwd in ids) out[Dir.RIGHT] = fwd; if (back in ids) out[Dir.LEFT] = back }
            Orientation.UNKNOWN -> Unit
        }
        return out
    }

    /** True if the node scrolls but we can't tell which way ("scroll?"). */
    fun unknownDirection(node: AccessibilityNodeInfo): Boolean = node.isScrollable && moves(node).isEmpty()

    private enum class Orientation { VERTICAL, HORIZONTAL, UNKNOWN }

    private fun orientation(node: AccessibilityNodeInfo): Orientation {
        node.collectionInfo?.let { ci ->
            if (ci.rowCount > 1 && ci.columnCount <= 1) return Orientation.VERTICAL
            if (ci.columnCount > 1 && ci.rowCount <= 1) return Orientation.HORIZONTAL
        }
        val cls = node.className?.toString().orEmpty()
        return when {
            cls.endsWith("HorizontalScrollView") -> Orientation.HORIZONTAL
            cls.endsWith("ScrollView") || cls.endsWith("ListView") -> Orientation.VERTICAL
            else -> Orientation.UNKNOWN
        }
    }

    fun flag(node: AccessibilityNodeInfo): String {
        val m = moves(node)
        return if (m.isEmpty()) "scroll?" else "scroll" + m.keys.joinToString("") { it.arrow.toString() }
    }
}
