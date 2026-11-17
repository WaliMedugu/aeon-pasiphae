package com.blueparticlestudios.pasiphae.core.act

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.PixelFormat
import android.graphics.RadialGradient
import android.graphics.RectF
import android.graphics.Shader
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Handler
import android.os.Looper
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.TextUtils
import android.text.style.ForegroundColorSpan
import android.text.style.StyleSpan
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.view.animation.OvershootInterpolator
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import com.blueparticlestudios.pasiphae.core.PasiphaeService
import kotlin.math.cos
import kotlin.math.sin

/**
 * The power-button bar, once you've sent something, becomes this: a pill at the
 * top of the screen with a tiny Pasiphae orbiting inside it and what it's doing
 * right now. It's an accessibility overlay, so it stays above any app Pasiphae
 * opens, never takes focus, and lets every other touch through to your app.
 *
 * Tap it and it opens up: the steps so far, what it's thinking, what it's about
 * to do, a Chat button (the bar, to talk to it) and Continue after a stop.
 * Only ✕ stops a run; nothing else does.
 */
object AssistIsland {
    enum class State { WORKING, DONE, ERROR }

    interface Listener {
        fun onStop()
        fun onOpen()
        fun onClose()
        fun onContinue()
        fun onChoice(text: String)
        fun onOther()
    }

    var listener: Listener? = null

    private val main = Handler(Looper.getMainLooper())
    private var root: LinearLayout? = null
    private var card: GlassCard? = null
    private var label: TextView? = null
    private var details: LinearLayout? = null
    private var story: TextView? = null
    private var storyScroll: ScrollView? = null
    private var cont: TextView? = null
    private var orb: OrbView? = null
    private var lp: WindowManager.LayoutParams? = null
    private var state = State.WORKING
    private var expanded = false

    // What the open island shows.
    private var log: List<String> = emptyList()
    private var plan: List<String> = emptyList()
    private var canContinue = false
    private var lastText = ""
    private var choices: List<String> = emptyList()
    private var choiceRow: LinearLayout? = null

    /** Her options as buttons, plus Other (type your own). */
    private fun buildChoices() {
        val row = choiceRow ?: return
        row.removeAllViews()
        row.visibility = if (choices.isEmpty()) View.GONE else View.VISIBLE
        if (choices.isEmpty()) return
        val ctx = row.context
        val d = ctx.resources.displayMetrics.density
        val font = try { Typeface.createFromAsset(ctx.assets, "flutter_assets/assets/fonts/Geist-500.ttf") } catch (_: Exception) { Typeface.DEFAULT_BOLD }
        fun chip(text: String, quiet: Boolean, onTap: () -> Unit) = TextView(ctx).apply {
            this.text = text
            typeface = font
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            setTextColor(if (quiet) 0xCCFFFFFF.toInt() else Color.WHITE)
            setPadding((14 * d).toInt(), (9 * d).toInt(), (14 * d).toInt(), (9 * d).toInt())
            background = GradientDrawable().apply {
                cornerRadius = 18 * d
                setColor(if (quiet) 0x14FFFFFF else 0x2EFFFFFF)
                setStroke(1, 0x40FFFFFF)
            }
            setOnClickListener { onTap() }
        }
        val lp = { LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply { bottomMargin = (8 * d).toInt(); marginEnd = (8 * d).toInt() } }
        // Wrap onto lines: a simple flow of rows.
        var line = LinearLayout(ctx).apply { orientation = LinearLayout.HORIZONTAL }
        row.addView(line)
        var used = 0f
        val max = ctx.resources.displayMetrics.widthPixels - 70 * d
        val all = choices.map { c -> chip(c, false) { choices = emptyList(); buildChoices(); listener?.onChoice(c) } } +
            chip("Other…", true) { listener?.onOther() }
        for (v in all) {
            v.measure(0, 0)
            val w = v.measuredWidth + 8 * d
            if (used > 0 && used + w > max) {
                line = LinearLayout(ctx).apply { orientation = LinearLayout.HORIZONTAL }
                row.addView(line)
                used = 0f
            }
            line.addView(v, lp())
            used += w
        }
    }

    val showing get() = root != null

    /** Is this screen point on the island? (So touching it isn't "using the phone".) */
    fun contains(x: Float, y: Float): Boolean {
        val c = card ?: return false
        if (!c.isAttachedToWindow) return false
        val at = IntArray(2)
        c.getLocationOnScreen(at)
        return x >= at[0] && x <= at[0] + c.width && y >= at[1] && y <= at[1] + c.height
    }

    /**
     * Shows the island, rising from where the bar was ([fromBottomPx] above the
     * bottom edge), or updates it if it's already up. False if Pasiphae's
     * accessibility service isn't running (no overlay possible).
     * [log]: the run so far (lines starting "~" are its thinking). [plan]: next actions.
     */
    fun show(
        text: String,
        newState: State,
        fromBottomPx: Int,
        log: List<String> = emptyList(),
        plan: List<String> = emptyList(),
        canContinue: Boolean = false,
        choices: List<String> = emptyList(),
    ): Boolean {
        val svc = PasiphaeService.instance ?: return false
        main.post {
            if (root == null) create(svc, fromBottomPx)
            state = newState
            lastText = text
            this.log = log
            this.plan = plan
            this.canContinue = canContinue
            // A question with options opens the island so you can tap one.
            if (choices.isNotEmpty() && choices != this.choices) expanded = true
            this.choices = choices
            buildChoices()
            label?.text = text
            orb?.state = newState
            refresh()
        }
        return true
    }

    fun hide() = main.post {
        val v = root ?: return@post
        LiquidGlass.stop("island")
        root = null
        card = null
        label = null
        details = null
        story = null
        storyScroll = null
        cont = null
        choiceRow = null
        choices = emptyList()
        expanded = false
        orb?.stop()
        orb = null
        v.animate().alpha(0f).scaleX(0.85f).scaleY(0.85f).setDuration(180).withEndAction {
            try { v.context.getSystemService(WindowManager::class.java).removeView(v) } catch (_: Exception) {}
        }.start()
    }

    /** Open or fold the island. */
    private fun toggle() {
        expanded = !expanded
        refresh()
    }

    private fun refresh() {
        val c = card ?: return
        val d = details ?: return
        val l = label ?: return
        l.text = lastText
        val dm = c.resources.displayMetrics
        val r = root ?: return
        d.visibility = if (expanded) View.VISIBLE else View.GONE
        l.maxLines = if (expanded) 4 else 1
        l.maxWidth = if (expanded) Int.MAX_VALUE else (dm.widthPixels * 0.55f).toInt()
        // Open: the text takes the room between the orb and ✕. Folded: just its own width.
        // Folded, the window only grows if the text asks for an exact width.
        val want = (l.paint.measureText(l.text.toString()) + l.paddingLeft + l.paddingRight + 2).toInt()
        l.layoutParams = if (expanded) LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
        else LinearLayout.LayoutParams(want.coerceAtMost((dm.widthPixels * 0.6f).toInt()), LinearLayout.LayoutParams.WRAP_CONTENT)
        cont?.visibility = if (canContinue && state != State.WORKING) View.VISIBLE else View.GONE
        c.cornerRadius = if (expanded) 28 * dm.density else 25 * dm.density
        c.dense = expanded
        c.invalidateOutline()
        c.layoutParams = (c.layoutParams as LinearLayout.LayoutParams).apply {
            width = if (expanded) dm.widthPixels - (24 * dm.density).toInt() else LinearLayout.LayoutParams.WRAP_CONTENT
        }
        if (expanded) {
            // Open, the answer is in the story below: the header just says how it went.
            l.text = when (state) {
                State.WORKING -> "Working"
                State.DONE -> "Done"
                State.ERROR -> "Stopped"
            }
            story?.text = buildStory()
            storyScroll?.post { storyScroll?.fullScroll(View.FOCUS_DOWN) }
        }
        // New text: the window (sized to its content) must measure again, or it
        // keeps the old width and squeezes the words ("O…").
        l.requestLayout()
        r.requestLayout()
        try { c.context.getSystemService(WindowManager::class.java).updateViewLayout(r, lp) } catch (_: Exception) {}
    }

    /** Its plan (long jobs only), then its latest thinking (italic) or the answer. */
    private fun buildStory(): CharSequence {
        val sb = SpannableStringBuilder()
        fun line(s: String, color: Int, italic: Boolean = false, gapBefore: Boolean = false) {
            if (sb.isNotEmpty()) sb.append(if (gapBefore) "\n\n" else "\n")
            val start = sb.length
            sb.append(s)
            sb.setSpan(ForegroundColorSpan(color), start, sb.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            if (italic) sb.setSpan(StyleSpan(Typeface.ITALIC), start, sb.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
        }
        plan.forEachIndexed { i, p -> line("${i + 1}   $p", 0xD9FFFFFF.toInt()) }
        log.forEachIndexed { i, s ->
            val gap = i == 0 && plan.isNotEmpty()
            if (s.startsWith("~")) line(s.drop(1).trim(), 0xB3C9C2FF.toInt(), italic = true, gapBefore = gap)
            else line(s, Color.WHITE, gapBefore = gap)
        }
        if (sb.isEmpty()) line(if (state == State.WORKING) "Working on it…" else "Done.", 0x99FFFFFF.toInt())
        return sb
    }

    private fun create(svc: PasiphaeService, fromBottomPx: Int) {
        val dm = svc.resources.displayMetrics
        fun dp(v: Float) = (v * dm.density)
        val wm = svc.getSystemService(WindowManager::class.java)
        val geist = try { Typeface.createFromAsset(svc.assets, "flutter_assets/assets/fonts/Geist-500.ttf") } catch (_: Exception) { Typeface.DEFAULT_BOLD }

        val h = dp(50f).toInt()
        // Liquid glass: the app behind, bent by a lens (see LiquidGlass).
        val c = GlassCard(svc).apply {
            orientation = LinearLayout.VERTICAL
            cornerRadius = h / 2f
            outlineProvider = object : android.view.ViewOutlineProvider() {
                override fun getOutline(view: View, outline: android.graphics.Outline) {
                    outline.setRoundRect(0, 0, view.width, view.height, (view as GlassCard).cornerRadius)
                }
            }
            elevation = dp(10f)
        }
        LiquidGlass.start(svc, "island") { c.postInvalidate() }

        // The pill: orb, what it's doing, ✕.
        val pill = LinearLayout(svc).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = h
            setPadding(dp(8f).toInt(), dp(4f).toInt(), dp(7f).toInt(), dp(4f).toInt())
        }
        val o = OrbView(svc)
        pill.addView(o, LinearLayout.LayoutParams(dp(34f).toInt(), dp(34f).toInt()))
        val t = TextView(svc).apply {
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            typeface = geist
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            maxWidth = (dm.widthPixels * 0.55f).toInt()
            setPadding(dp(10f).toInt(), 0, dp(10f).toInt(), 0)
        }
        pill.addView(t, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT))
        val x = TextView(svc).apply {
            text = "✕"
            setTextColor(0xCCFFFFFF.toInt())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            gravity = Gravity.CENTER
            background = GradientDrawable().apply { shape = GradientDrawable.OVAL; setColor(0x1FFFFFFF) }
            contentDescription = "Stop or close"
            setOnClickListener { if (state == State.WORKING) listener?.onStop() else listener?.onClose() }
        }
        pill.addView(x, LinearLayout.LayoutParams(dp(32f).toInt(), dp(32f).toInt()))
        pill.setOnClickListener { toggle() }
        c.addView(pill, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT))

        // Opened: the story so far and the buttons.
        val det = LinearLayout(svc).apply {
            orientation = LinearLayout.VERTICAL
            visibility = View.GONE
            setPadding(dp(16f).toInt(), 0, dp(14f).toInt(), dp(12f).toInt())
        }
        val sv = ScrollView(svc).apply { isVerticalScrollBarEnabled = false }
        val st = TextView(svc).apply {
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            setLineSpacing(dp(3f), 1f)
            typeface = geist
        }
        sv.addView(st)
        det.addView(sv, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply {
            topMargin = dp(2f).toInt()
        })
        // Keep it to about a third of the screen; the rest scrolls.
        sv.viewTreeObserver.addOnGlobalLayoutListener {
            val max = (dm.heightPixels * 0.34f).toInt()
            if (sv.height > max) sv.layoutParams = sv.layoutParams.apply { height = max }
        }

        val opts = LinearLayout(svc).apply {
            orientation = LinearLayout.VERTICAL
            visibility = View.GONE
            setPadding(0, dp(12f).toInt(), 0, 0)
        }
        det.addView(opts, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT))
        choiceRow = opts

        val buttons = LinearLayout(svc).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.END
            setPadding(0, dp(10f).toInt(), 0, 0)
        }
        fun button(text: String, primary: Boolean, onTap: () -> Unit) = TextView(svc).apply {
            this.text = text
            typeface = geist
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13.5f)
            setTextColor(if (primary) 0xFF121217.toInt() else Color.WHITE)
            gravity = Gravity.CENTER
            setPadding(dp(16f).toInt(), dp(8f).toInt(), dp(16f).toInt(), dp(8f).toInt())
            background = GradientDrawable().apply { cornerRadius = dp(18f); setColor(if (primary) 0xFFE9E4FF.toInt() else 0x26FFFFFF) }
            setOnClickListener { onTap() }
        }
        val co = button("Continue", primary = false) { listener?.onContinue() }.apply { visibility = View.GONE }
        val chat = button("Chat", primary = true) {
            expanded = false
            listener?.onOpen()
        }
        buttons.addView(co, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply { marginEnd = dp(8f).toInt() })
        buttons.addView(chat)
        det.addView(buttons)
        c.addView(det, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT))

        // Wrap so the card keeps its own size inside the window.
        val holder = LinearLayout(svc).apply {
            gravity = Gravity.CENTER_HORIZONTAL
            addView(c, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT))
        }

        val top = topY(svc)
        // The bar was right here: the island takes its place (no rise).
        val start = if (fromBottomPx <= 0) top else dm.heightPixels - fromBottomPx - h
        val params = WindowManager.LayoutParams(
            WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
                WindowManager.LayoutParams.FLAG_HARDWARE_ACCELERATED,
            PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL
            y = start
        }
        wm.addView(holder, params)
        root = holder
        card = c
        label = t
        details = det
        story = st
        storyScroll = sv
        cont = co
        orb = o
        lp = params

        // The bar's light lifts off and floats up into its place.
        holder.alpha = 0f
        holder.scaleX = 0.92f
        holder.scaleY = 0.92f
        holder.animate().alpha(1f).scaleX(1f).scaleY(1f).setDuration(220).start()
        ValueAnimator.ofInt(start, top).apply {
            duration = 520
            interpolator = OvershootInterpolator(0.9f)
            addUpdateListener {
                val p = lp ?: return@addUpdateListener
                if (root !== holder) return@addUpdateListener
                p.y = it.animatedValue as Int
                try { wm.updateViewLayout(holder, p) } catch (_: Exception) {}
            }
            start()
        }
    }

    /** Where the island (and the bar, which becomes it) sits: just under the status bar. */
    fun topY(ctx: Context) = statusBarHeight(ctx) + (8 * ctx.resources.displayMetrics.density).toInt()

    private fun statusBarHeight(ctx: Context): Int {
        val id = ctx.resources.getIdentifier("status_bar_height", "dimen", "android")
        return if (id > 0) ctx.resources.getDimensionPixelSize(id) else (24 * ctx.resources.displayMetrics.density).toInt()
    }

    /** A tiny Pasiphae: a lit moon with a dot running along a tilted orbit. */
    private class OrbView(ctx: Context) : View(ctx) {
        var state = State.WORKING
            set(v) {
                field = v
                invalidate()
            }
        private var angle = 0f
        private val spin = ValueAnimator.ofFloat(0f, (Math.PI * 2).toFloat()).apply {
            duration = 1600
            repeatCount = ValueAnimator.INFINITE
            interpolator = null
            addUpdateListener {
                if (state == State.WORKING) {
                    angle = it.animatedValue as Float
                    invalidate()
                }
            }
            start()
        }
        private val p = Paint(Paint.ANTI_ALIAS_FLAG)

        fun stop() = spin.cancel()

        override fun onDetachedFromWindow() {
            super.onDetachedFromWindow()
            spin.cancel()
        }

        override fun onDraw(c: Canvas) {
            val w = width.toFloat()
            val cx = w / 2
            val cy = height / 2f
            val r = w * 0.22f
            val accent = when (state) {
                State.WORKING -> 0xFFAE9FFF.toInt()
                State.DONE -> 0xFF7CF2C0.toInt()
                State.ERROR -> 0xFFFF6A88.toInt()
            }
            // Glow
            p.style = Paint.Style.FILL
            p.shader = RadialGradient(cx, cy, w * 0.5f, intArrayOf(accent and 0x66FFFFFF, 0x00000000), null, Shader.TileMode.CLAMP)
            c.drawCircle(cx, cy, w * 0.5f, p)
            // Moon: lit from the top-left
            p.shader = RadialGradient(cx - r * 0.4f, cy - r * 0.4f, r * 1.6f, intArrayOf(0xFFFFFFFF.toInt(), accent), null, Shader.TileMode.CLAMP)
            c.drawCircle(cx, cy, r, p)
            p.shader = null
            // Orbit, tilted
            c.save()
            c.rotate(-22f, cx, cy)
            p.style = Paint.Style.STROKE
            p.strokeWidth = w * 0.035f
            p.color = (accent and 0x00FFFFFF) or 0x99000000.toInt()
            val oval = RectF(cx - w * 0.44f, cy - w * 0.15f, cx + w * 0.44f, cy + w * 0.15f)
            c.drawOval(oval, p)
            // The dot travelling the orbit (in front of the moon on the near half)
            p.style = Paint.Style.FILL
            p.color = Color.WHITE
            val dx = cos(angle.toDouble()).toFloat() * w * 0.44f
            val dy = sin(angle.toDouble()).toFloat() * w * 0.15f
            c.drawCircle(cx + dx, cy + dy, w * 0.06f, p)
            c.restore()
        }
    }
}
