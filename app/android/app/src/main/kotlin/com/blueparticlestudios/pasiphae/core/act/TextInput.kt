package com.blueparticlestudios.pasiphae.core.act

import android.content.ClipData
import android.content.ClipboardManager
import android.os.Build
import android.os.Bundle
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityNodeInfo.AccessibilityAction
import android.view.inputmethod.EditorInfo
import com.blueparticlestudios.pasiphae.core.PasiphaeService
import com.blueparticlestudios.pasiphae.core.StepError
import com.blueparticlestudios.pasiphae.core.norm
import kotlinx.coroutines.delay

/**
 * Typing that works in stubborn apps. Tries, in order:
 *  1. ACTION_SET_TEXT: instant, works in most native and Compose fields.
 *  2. Accessibility input-method API (Android 13+): types like a real keyboard,
 *     for fields that ignore set-text (some React Native / custom editors).
 *  3. Clipboard + paste.
 * Each attempt is verified by reading the field back.
 */
class TextInput(private val svc: PasiphaeService) {

    suspend fun type(node: AccessibilityNodeInfo, text: String, replace: Boolean): String {
        val before = current(node)
        val want = if (replace) text else before + text

        val args = Bundle().apply {
            putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, want)
        }
        if (node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args) && landed(node, want, before)) return "set_text"

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val ic = svc.inputMethod?.currentInputConnection
            if (ic != null) {
                if (replace) ic.performContextMenuAction(android.R.id.selectAll)
                ic.commitText(text, 1, null)
                if (landed(node, want, before)) return "keyboard"
            }
        }

        val clipboard = svc.getSystemService(ClipboardManager::class.java)
        clipboard.setPrimaryClip(ClipData.newPlainText("pasiphae", text))
        if (replace) {
            node.performAction(AccessibilityNodeInfo.ACTION_SET_SELECTION, Bundle().apply {
                putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_START_INT, 0)
                putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_END_INT, before.length)
            })
        }
        if (node.performAction(AccessibilityNodeInfo.ACTION_PASTE) && landed(node, want, before)) return "paste"

        throw StepError("TYPE_FAILED", "The field didn't accept text (tried set-text, keyboard, paste). Try tapping the field first.")
    }

    /** Press the keyboard's action key (Send / Search / Go / Done) for this field. */
    suspend fun submit(node: AccessibilityNodeInfo?): String {
        val enter = AccessibilityAction.ACTION_IME_ENTER.id
        if (node != null && node.actionList.any { it.id == enter } && node.performAction(enter)) return "ime_enter"
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU && tapKeyboardActionKey(node)) return "keyboard_key"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val im = svc.inputMethod
            val ic = im?.currentInputConnection
            if (ic != null) {
                val action = (im.currentInputEditorInfo?.imeOptions ?: 0) and EditorInfo.IME_MASK_ACTION
                ic.performEditorAction(if (action == EditorInfo.IME_ACTION_NONE) EditorInfo.IME_ACTION_DONE else action)
                return "editor_action"
            }
        }
        if (tapKeyboardActionKey(node)) return "keyboard_key"
        throw StepError("NO_SUBMIT", "This field has no keyboard action. Tap the app's Send button instead.")
    }

    /**
     * Last resort, and what a person would do: tap the on-screen keyboard's
     * action key (Search / Go / Done / Send / Enter). Keyboards expose their keys
     * to accessibility so screen readers can announce them.
     */
    private suspend fun tapKeyboardActionKey(field: AccessibilityNodeInfo?): Boolean {
        fun imeWindow() = svc.windows.firstOrNull { it.type == android.view.accessibility.AccessibilityWindowInfo.TYPE_INPUT_METHOD }
        // Its keys live on the keyboard: let it show for this one press.
        svc.executor.keyboard(hidden = false)
        var win = imeWindow()
        if (win == null && field != null) {
            // Instant typing doesn't raise the keyboard; tap the field like a person would.
            field.performAction(AccessibilityNodeInfo.ACTION_CLICK)
            repeat(12) { if (win == null) { delay(80); win = imeWindow() } }
        }
        val ime = win ?: return false

        // 1. A labelled key (keyboards that expose keys to accessibility).
        ime.root?.let { root ->
            val queue = ArrayDeque(listOf(root))
            var seen = 0
            while (queue.isNotEmpty() && seen++ < 600) {
                val n = queue.removeFirst()
                val label = (n.contentDescription ?: n.text)?.toString()?.trim()?.lowercase().orEmpty()
                // Virtual key views accept ACTION_CLICK even when isClickable is false.
                if (label in ACTION_KEY_LABELS && n.isVisibleToUser && n.performAction(AccessibilityNodeInfo.ACTION_CLICK)) return true
                for (i in 0 until n.childCount) n.getChild(i)?.let(queue::addLast)
            }
        }

        // 2. Keyboards that hide their keys (Gboard without a screen reader): the action
        //    key sits bottom-right on every major keyboard. Tap it, then verify.
        val r = android.graphics.Rect().also { ime.getBoundsInScreen(it) }
        if (r.height() < 150) return false
        val before = field?.let { it.refresh(); current(it) }
        gestures.tap(r.right - r.width() * 0.075f, r.bottom - r.height() * 0.11f)
        delay(300)
        if (field != null && before != null && field.refresh()) {
            val after = current(field)
            // Submitted fields keep their text (search) or clear (chat). Anything else
            // means another key was hit: put the text back and report failure.
            if (after != before && after.isNotEmpty()) {
                field.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, Bundle().apply {
                    putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, before)
                })
                return false
            }
        }
        return true
    }

    private val gestures = Gestures(svc)

    /** What's really typed in the field: placeholders ("Message") don't count, even in apps that report them as text. */
    fun current(node: AccessibilityNodeInfo): String {
        if (node.isShowingHintText) return ""
        val text = node.text?.toString().orEmpty()
        val hint = node.hintText?.toString()
        return if (hint != null && text.trim() == hint.trim()) "" else text
    }

    private companion object {
        val ACTION_KEY_LABELS = setOf("search", "go", "done", "send", "enter", "next", "return", "↵", "⏎", "submit")
    }

    /** Apps apply text asynchronously and may reformat it (emoji, auto-caps), so poll briefly and compare loosely. */
    private suspend fun landed(node: AccessibilityNodeInfo, want: String, before: String): Boolean {
        repeat(6) {
            node.refresh()
            val now = current(node)
            if (norm(now) == norm(want)) return true
            if (now != before && norm(now).contains(norm(want).takeLast(12))) return true
            delay(25)
        }
        return false
    }
}
