package com.blueparticlestudios.pasiphae.core.act

import android.graphics.CornerPathEffect
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PathMeasure

/**
 * What Pasiphae's pointer looks like for what it's doing: the arrowhead for
 * touching, a pencil while it writes or draws, a microphone while it listens.
 *
 * Every shape is the same number of points around its outline, starting at the
 * same place (the hotspot) and going the same way round, so one can melt into
 * another point by point: a real morph, not a cross-fade.
 */
enum class PointerKind { POINTER, PEN, MIC }

object PointerShapes {
    const val POINTS = 64

    /** Outline points (x0,y0,x1,y1,…) relative to the hotspot, in pixels. */
    fun outline(kind: PointerKind, density: Float): FloatArray {
        val s = density * 1.1f
        val raw = Path()
        when (kind) {
            // A soft arrowhead: no tail, an inset notch, tip on the hotspot.
            PointerKind.POINTER -> raw.apply {
                moveTo(0f, 0f)
                lineTo(4.4f * s, 20.5f * s)
                lineTo(9.3f * s, 13.4f * s)
                lineTo(20.6f * s, 8.8f * s)
                close()
            }
            // A pencil held like a hand holds it: nib on the hotspot, body up and right.
            PointerKind.PEN -> {
                raw.apply {
                    moveTo(0f, 0f)
                    lineTo(6.5f * s, 3.1f * s)
                    lineTo(25f * s, 3.1f * s)
                    lineTo(28f * s, 1.6f * s)
                    lineTo(28f * s, -1.6f * s)
                    lineTo(25f * s, -3.1f * s)
                    lineTo(6.5f * s, -3.1f * s)
                    close()
                }
                raw.transform(Matrix().apply { setRotate(-50f) })
            }
            // A microphone capsule, just right of and below the hotspot.
            PointerKind.MIC -> raw.apply {
                val cx = 9f * s
                val top = 1f * s
                val w = 9.5f * s
                val h = 16f * s
                addRoundRect(cx - w / 2, top, cx + w / 2, top + h, w / 2, w / 2, Path.Direction.CW)
            }
        }
        // Soften the corners, then walk the outline at even steps.
        val rounded = Path()
        Paint().apply { style = Paint.Style.FILL; pathEffect = CornerPathEffect(3.2f * density) }.getFillPath(raw, rounded)
        val m = PathMeasure(rounded, true)
        val len = m.length
        val pts = FloatArray(POINTS * 2)
        val pos = FloatArray(2)
        // Start each outline at the point nearest the hotspot, so they line up.
        var start = 0f
        var best = Float.MAX_VALUE
        val probe = 200
        for (i in 0 until probe) {
            m.getPosTan(len * i / probe, pos, null)
            val dist = pos[0] * pos[0] + pos[1] * pos[1]
            if (dist < best) { best = dist; start = len * i / probe }
        }
        for (i in 0 until POINTS) {
            m.getPosTan((start + len * i / POINTS) % len, pos, null)
            pts[i * 2] = pos[0]
            pts[i * 2 + 1] = pos[1]
        }
        // Same direction round for every shape (clockwise on screen).
        var area = 0f
        for (i in 0 until POINTS) {
            val j = (i + 1) % POINTS
            area += pts[i * 2] * pts[j * 2 + 1] - pts[j * 2] * pts[i * 2 + 1]
        }
        if (area < 0) {
            val r = FloatArray(POINTS * 2)
            for (i in 0 until POINTS) {
                val k = (POINTS - i) % POINTS
                r[i * 2] = pts[k * 2]; r[i * 2 + 1] = pts[k * 2 + 1]
            }
            return r
        }
        return pts
    }
}
