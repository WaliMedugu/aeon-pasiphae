package com.blueparticlestudios.pasiphae.core.act

import android.content.Context
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Typeface

/**
 * "Vellum", Pasiphae's design system, for the native surfaces (island, bar,
 * approvals, the driving edge). Mirrors lib/ui/theme.dart: paper and ink with
 * one pigment, woad, in a day and a night palette. No glass, glow or gradient: tone and a hairline separate things.
 */
object Vellum {
    /** Night paper: follows the phone's dark theme. Call [sync] before drawing a surface. */
    @Volatile var dark = false

    fun sync(ctx: Context) {
        dark = (ctx.resources.configuration.uiMode and android.content.res.Configuration.UI_MODE_NIGHT_MASK) ==
            android.content.res.Configuration.UI_MODE_NIGHT_YES
    }

    val PAGE: Int get() = (if (dark) 0xFF1C1B19 else 0xFFF7F5F0).toInt() // vellum
    val SHEET: Int get() = (if (dark) 0xFF262522 else 0xFFFFFDFA).toInt() // raised paper
    val LINEN: Int get() = (if (dark) 0xFF302F2B else 0xFFEFEBE3).toInt() // filled controls
    val HAIRLINE: Int get() = (if (dark) 0xFF3A3833 else 0xFFDDD8CC).toInt()
    val INK: Int get() = (if (dark) 0xFFF3F1EA else 0xFF1C1B18).toInt() // carbon
    val INK_SOFT: Int get() = (if (dark) 0xFFB8B4A9 else 0xFF57544C).toInt()
    val INK_FAINT: Int get() = (if (dark) 0xFF8F8B81 else 0xFF74716A).toInt()
    val WOAD: Int get() = (if (dark) 0xFF95A3E6 else 0xFF3F4FA0).toInt() // Pasiphae
    val MOSS: Int get() = (if (dark) 0xFF93BB84 else 0xFF4A7340).toInt() // ready / done
    val OCHRE: Int get() = (if (dark) 0xFFDDA552 else 0xFF9E5F0E).toInt() // needs you
    val BRICK: Int get() = (if (dark) 0xFFE58A7C else 0xFFAD3A2D).toInt() // stopped / error

    fun sans(ctx: Context): Typeface =
        try { Typeface.createFromAsset(ctx.assets, "flutter_assets/assets/fonts/Geist-500.ttf") } catch (_: Exception) { Typeface.DEFAULT_BOLD }

    /** Pasiphae's own voice (the answer it gives you). */
    fun serif(ctx: Context): Typeface =
        try { Typeface.createFromAsset(ctx.assets, "flutter_assets/assets/fonts/SourceSerif4-Variable.ttf") } catch (_: Exception) { Typeface.SERIF }

    /** The mark: a crescent, two discs subtracted, the bite up and to the right (as in mark.dart, without the hand wobble). */
    fun crescent(box: RectF): Path {
        val r = minOf(box.width(), box.height()) * 0.46f
        val cx = box.centerX()
        val cy = box.centerY()
        val tilt = -0.42
        val bx = cx + (Math.cos(tilt) * r * 0.5).toFloat()
        val by = cy + (Math.sin(tilt) * r * 0.5).toFloat()
        val outer = Path().apply { addCircle(cx, cy, r, Path.Direction.CW) }
        val bite = Path().apply { addCircle(bx, by, r * 0.84f, Path.Direction.CW) }
        outer.op(bite, Path.Op.DIFFERENCE)
        return outer
    }
}
