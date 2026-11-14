package com.blueparticlestudios.pasiphae.core.screen

/**
 * Everything the screen reader knows about one accessibility node, copied out
 * of AccessibilityNodeInfo so decisions about it are plain, testable Kotlin.
 */
data class NodeFacts(
    /** Short class name: "Button", "TextView", "RecyclerView", "View" (Compose)… */
    val className: String,
    /** Visible text, or null. Never the hint. */
    val text: String?,
    /** contentDescription: what TalkBack would say for icons/images. */
    val desc: String?,
    /** Placeholder text of an empty field ("Message", "Search…"). */
    val hint: String?,
    /** Resource id without the package, e.g. "send" or "conversation_list". */
    val viewId: String?,
    val clickable: Boolean,
    val longClickable: Boolean,
    val editable: Boolean,
    val checkable: Boolean,
    val checked: Boolean,
    val selected: Boolean,
    val scrollable: Boolean,
    val focused: Boolean,
    val enabled: Boolean,
    val password: Boolean,
    /** On screen and at least 1×1 px. Invisible subtrees are skipped before pruning. */
    val visible: Boolean,
    val widthPx: Int,
    val heightPx: Int,
    val childCount: Int,
    /** e.g. "On", "Muted", "3 unread", set by apps for custom widgets. */
    val stateDescription: String?,
    /** Share of the screen this node covers, 0–1. A "row" covering half the screen isn't a row. */
    val screenFraction: Float = 0f,
) {
    val hasText: Boolean get() = !text.isNullOrBlank() || !desc.isNullOrBlank()
    val isActionable: Boolean get() = clickable || longClickable || editable || checkable || scrollable
}
