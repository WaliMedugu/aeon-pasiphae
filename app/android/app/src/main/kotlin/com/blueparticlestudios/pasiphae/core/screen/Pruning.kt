package com.blueparticlestudios.pasiphae.core.screen

/**
 * Decides whether a node earns its own numbered line in what Claude sees.
 *
 * How it's used (see ScreenReader.walk):
 *  - Invisible / zero-size nodes never reach this function; their whole subtree is skipped.
 *  - Called for every other node. Returning false does NOT hide the subtree:
 *    children are still walked and may be shown.
 *  - When a shown node is actionable (and not a list), the text of everything
 *    beneath it is merged into its label, so a chat row becomes ONE line:
 *      [5] item "Ada Okafor · see you at 5? · 10:42 · 2 unread"
 *    Inside such a row this function is only asked about nested *actionable*
 *    nodes (e.g. a checkbox or a "more" button in the row).
 *
 * Every extra line costs Claude tokens and attention; every missing line is
 * something Claude can't see or tap. That trade-off lives here.
 */
internal fun isWorthShowing(n: NodeFacts): Boolean {
    if (!n.isActionable) {
        // Passive nodes only matter if they say something: headings, message
        // bodies, an image's description. Bare layouts and decorations cost
        // tokens and give Claude nothing.
        return n.hasText
    }
    // Fields, toggles and lists are always meaningful, labelled or not.
    if (n.editable || n.checkable || n.scrollable) return true
    // A wordless clickable covering most of the screen is a backdrop
    // ("tap outside to close"), even when it has an id. TikTok's comment
    // sheet sits on one; treating it as a control swallowed every comment.
    if (!n.hasText && n.screenFraction > 0.5f) return false
    // Clickable with its own words or an id: a real control.
    if (n.hasText || n.viewId != null) return true
    // Unlabelled clickable *container*: show it only if it looks like a row or
    // a card, so its children's text gets merged into one tappable line.
    // A tall, child-heavy unlabelled clickable is a tap-catcher or panel;
    // showing it would swallow the whole screen's text into one line.
    // (TikTok's whole comments sheet is a short-and-wide unlabelled clickable:
    // without the size check, every comment collapsed into one line.)
    val looksLikeRow = n.childCount in 1..6 && n.heightPx <= n.widthPx * 1.5 && n.screenFraction < 0.25f
    return looksLikeRow
}
