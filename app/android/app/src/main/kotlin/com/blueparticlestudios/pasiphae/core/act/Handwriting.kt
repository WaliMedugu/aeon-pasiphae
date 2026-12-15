package com.blueparticlestudios.pasiphae.core.act

import android.graphics.Path
import kotlin.math.tan
import kotlin.random.Random

/**
 * Pasiphae's own handwriting: a joined cursive, drawn as real pen strokes.
 *
 * Each letter is a few points the pen passes through (x right, y up; the
 * x-height is 1, capitals and tall letters reach ~1.8, tails dip to ~-0.9).
 * The points become smooth curves (Catmull-Rom), lowercase letters join into
 * one stroke per word like real cursive, i-dots and t-crosses go on after the
 * word, and every letter is a little different (slant, size, baseline, wobble),
 * so it reads as a hand, not a font.
 */
object Handwriting {

    private class Glyph(val width: Float, val strokes: List<List<Pair<Float, Float>>>, val joins: Boolean)

    private fun g(width: Float, vararg strokes: List<Pair<Float, Float>>, joins: Boolean = true) = Glyph(width, strokes.toList(), joins)
    private fun s(vararg xy: Float): List<Pair<Float, Float>> = xy.toList().chunked(2) { it[0] to it[1] }

    private val dotI = s(0.36f, 1.35f, 0.37f, 1.39f)

    /** Letters sit a touch apart, so joined words stay readable. */
    private const val SPACING = 1.14f

    private val GLYPHS: Map<Char, Glyph> = buildMap {
        // ── lowercase: joined ──
        put('a', g(1.0f, s(0.78f, 0.8f, 0.5f, 1.0f, 0.15f, 0.8f, 0.08f, 0.35f, 0.3f, 0.02f, 0.62f, 0.25f, 0.8f, 0.95f, 0.78f, 0.3f, 0.85f, 0.03f, 1.0f, 0.15f)))
        put('b', g(0.8f, s(0f, 0.1f, 0.3f, 0.9f, 0.45f, 1.6f, 0.35f, 1.9f, 0.2f, 1.6f, 0.15f, 0.8f, 0.15f, 0.05f, 0.45f, 0f, 0.65f, 0.4f, 0.55f, 0.85f, 0.3f, 0.8f, 0.45f, 0.6f, 0.8f, 0.62f)))
        put('c', g(0.8f, s(0.75f, 0.8f, 0.5f, 1.0f, 0.15f, 0.75f, 0.1f, 0.25f, 0.4f, 0f, 0.8f, 0.15f)))
        put('d', g(1.0f, s(0.75f, 0.8f, 0.45f, 1.0f, 0.12f, 0.75f, 0.08f, 0.3f, 0.3f, 0.02f, 0.62f, 0.25f, 0.78f, 1.0f, 0.85f, 1.9f, 0.8f, 1.0f, 0.78f, 0.3f, 0.85f, 0.03f, 1.0f, 0.15f)))
        put('e', g(0.75f, s(0f, 0.1f, 0.45f, 0.4f, 0.6f, 0.75f, 0.45f, 1.0f, 0.2f, 0.8f, 0.12f, 0.35f, 0.35f, 0f, 0.72f, 0.15f)))
        put('f', g(0.7f, s(0f, 0.1f, 0.35f, 0.9f, 0.55f, 1.6f, 0.45f, 1.9f, 0.3f, 1.6f, 0.28f, 0.5f, 0.25f, -0.5f, 0.15f, -0.85f, 0.05f, -0.5f, 0.25f, -0.1f, 0.55f, 0.12f, 0.72f, 0.15f)))
        put('g', g(0.9f, s(0.72f, 0.8f, 0.45f, 1.0f, 0.12f, 0.75f, 0.1f, 0.35f, 0.35f, 0.1f, 0.65f, 0.35f, 0.75f, 0.95f, 0.72f, 0.1f, 0.6f, -0.6f, 0.35f, -0.88f, 0.15f, -0.65f, 0.4f, -0.25f, 0.88f, 0.12f)))
        put('h', g(0.9f, s(0f, 0.1f, 0.3f, 0.9f, 0.45f, 1.6f, 0.35f, 1.9f, 0.2f, 1.6f, 0.15f, 0.8f, 0.12f, 0f, 0.25f, 0.6f, 0.5f, 0.95f, 0.65f, 0.7f, 0.62f, 0.25f, 0.7f, 0.02f, 0.9f, 0.15f)))
        put('i', g(0.6f, s(0f, 0.1f, 0.25f, 0.6f, 0.35f, 0.95f, 0.3f, 0.3f, 0.38f, 0.02f, 0.6f, 0.15f), dotI))
        put('j', g(0.6f, s(0f, 0.1f, 0.25f, 0.6f, 0.38f, 0.95f, 0.35f, 0.2f, 0.3f, -0.6f, 0.15f, -0.88f, 0.02f, -0.6f, 0.25f, -0.2f, 0.62f, 0.12f), s(0.4f, 1.35f, 0.41f, 1.39f)))
        put('k', g(0.9f, s(0f, 0.1f, 0.3f, 0.9f, 0.45f, 1.6f, 0.35f, 1.9f, 0.2f, 1.6f, 0.15f, 0.8f, 0.12f, 0f, 0.2f, 0.55f, 0.5f, 0.95f, 0.65f, 0.75f, 0.4f, 0.5f, 0.2f, 0.45f, 0.45f, 0.4f, 0.6f, 0.05f, 0.88f, 0.15f)))
        put('l', g(0.55f, s(0f, 0.1f, 0.3f, 0.9f, 0.45f, 1.6f, 0.35f, 1.9f, 0.2f, 1.6f, 0.17f, 0.8f, 0.2f, 0.1f, 0.35f, 0f, 0.58f, 0.15f)))
        put('m', g(1.15f, s(0f, 0.1f, 0.12f, 0.6f, 0.15f, 0.95f, 0.12f, 0f, 0.2f, 0.6f, 0.38f, 0.95f, 0.5f, 0.7f, 0.48f, 0f, 0.56f, 0.6f, 0.75f, 0.95f, 0.88f, 0.7f, 0.86f, 0.2f, 0.92f, 0.02f, 1.12f, 0.15f)))
        put('n', g(0.85f, s(0f, 0.1f, 0.12f, 0.6f, 0.15f, 0.95f, 0.12f, 0f, 0.22f, 0.6f, 0.45f, 0.95f, 0.6f, 0.7f, 0.58f, 0.2f, 0.65f, 0.02f, 0.85f, 0.15f)))
        put('o', g(0.9f, s(0.55f, 0.95f, 0.2f, 0.85f, 0.1f, 0.4f, 0.3f, 0.02f, 0.6f, 0.2f, 0.68f, 0.65f, 0.55f, 0.97f, 0.62f, 0.85f, 0.9f, 0.8f)))
        put('p', g(0.85f, s(0f, 0.1f, 0.15f, 0.6f, 0.2f, 0.95f, 0.18f, 0f, 0.15f, -0.9f, 0.17f, 0f, 0.25f, 0.6f, 0.5f, 0.95f, 0.68f, 0.6f, 0.5f, 0.05f, 0.25f, 0.1f, 0.5f, 0.05f, 0.82f, 0.15f)))
        put('q', g(0.95f, s(0.72f, 0.8f, 0.45f, 1.0f, 0.12f, 0.75f, 0.1f, 0.35f, 0.35f, 0.05f, 0.65f, 0.35f, 0.75f, 0.95f, 0.72f, 0.1f, 0.7f, -0.9f, 0.75f, -0.3f, 0.95f, 0.1f)))
        put('r', g(0.75f, s(0f, 0.1f, 0.2f, 0.75f, 0.25f, 1.0f, 0.4f, 0.85f, 0.55f, 0.9f, 0.5f, 0.4f, 0.55f, 0.03f, 0.75f, 0.15f)))
        put('s', g(0.7f, s(0f, 0.1f, 0.3f, 0.75f, 0.35f, 1.0f, 0.5f, 0.6f, 0.55f, 0.25f, 0.35f, 0f, 0.12f, 0.1f, 0.4f, 0.02f, 0.72f, 0.15f)))
        put('t', g(0.65f, s(0f, 0.1f, 0.25f, 0.8f, 0.35f, 1.5f, 0.28f, 0.6f, 0.3f, 0.1f, 0.45f, 0f, 0.65f, 0.15f), s(0.08f, 0.95f, 0.58f, 1.0f)))
        put('u', g(0.85f, s(0f, 0.1f, 0.12f, 0.6f, 0.15f, 0.95f, 0.12f, 0.3f, 0.25f, 0.02f, 0.5f, 0.2f, 0.62f, 0.95f, 0.6f, 0.3f, 0.66f, 0.02f, 0.85f, 0.15f)))
        put('v', g(0.85f, s(0f, 0.1f, 0.15f, 0.75f, 0.2f, 0.95f, 0.32f, 0.4f, 0.42f, 0f, 0.6f, 0.95f, 0.58f, 0.8f, 0.85f, 0.82f)))
        put('w', g(1.1f, s(0f, 0.1f, 0.12f, 0.6f, 0.15f, 0.95f, 0.15f, 0.3f, 0.28f, 0.02f, 0.45f, 0.3f, 0.5f, 0.8f, 0.52f, 0.3f, 0.65f, 0.02f, 0.8f, 0.4f, 0.85f, 0.95f, 0.85f, 0.75f, 1.1f, 0.8f)))
        put('x', g(0.8f, s(0f, 0.1f, 0.2f, 0.8f, 0.35f, 0.95f, 0.5f, 0.5f, 0.6f, 0.05f, 0.8f, 0.15f), s(0.7f, 0.95f, 0.15f, 0f)))
        put('y', g(0.85f, s(0f, 0.1f, 0.12f, 0.6f, 0.15f, 0.95f, 0.12f, 0.3f, 0.25f, 0.02f, 0.5f, 0.2f, 0.62f, 0.95f, 0.6f, 0f, 0.45f, -0.7f, 0.25f, -0.88f, 0.15f, -0.6f, 0.45f, -0.2f, 0.85f, 0.12f)))
        put('z', g(0.8f, s(0f, 0.1f, 0.2f, 0.85f, 0.55f, 1.0f, 0.6f, 0.85f, 0.25f, 0.4f, 0.5f, 0.25f, 0.5f, -0.4f, 0.35f, -0.85f, 0.2f, -0.55f, 0.5f, -0.1f, 0.8f, 0.12f)))

        // ── digits: written on their own ──
        put('0', g(0.75f, s(0.45f, 1.6f, 0.15f, 1.3f, 0.05f, 0.6f, 0.25f, 0f, 0.55f, 0.15f, 0.68f, 0.9f, 0.55f, 1.5f, 0.4f, 1.58f), joins = false))
        put('1', g(0.6f, s(0.15f, 1.3f, 0.45f, 1.6f, 0.4f, 0.8f, 0.35f, 0f), joins = false))
        put('2', g(0.8f, s(0.08f, 1.25f, 0.3f, 1.58f, 0.6f, 1.5f, 0.65f, 1.15f, 0.4f, 0.6f, 0.05f, 0f, 0.35f, 0.08f, 0.75f, 0.02f), joins = false))
        put('3', g(0.75f, s(0.1f, 1.4f, 0.4f, 1.6f, 0.62f, 1.4f, 0.55f, 1.0f, 0.3f, 0.85f, 0.6f, 0.7f, 0.65f, 0.3f, 0.4f, 0f, 0.08f, 0.15f), joins = false))
        put('4', g(0.8f, s(0.5f, 1.6f, 0.25f, 0.9f, 0.05f, 0.45f, 0.45f, 0.5f, 0.78f, 0.55f), s(0.55f, 1.1f, 0.5f, 0.4f, 0.48f, 0f), joins = false))
        put('5', g(0.75f, s(0.65f, 1.6f, 0.25f, 1.55f, 0.15f, 0.95f, 0.4f, 1.0f, 0.65f, 0.75f, 0.6f, 0.25f, 0.35f, 0f, 0.08f, 0.15f), joins = false))
        put('6', g(0.75f, s(0.6f, 1.55f, 0.3f, 1.3f, 0.1f, 0.7f, 0.15f, 0.15f, 0.4f, 0f, 0.65f, 0.3f, 0.55f, 0.7f, 0.3f, 0.75f, 0.12f, 0.45f), joins = false))
        put('7', g(0.75f, s(0.05f, 1.55f, 0.4f, 1.58f, 0.72f, 1.6f, 0.45f, 0.9f, 0.3f, 0f), joins = false))
        put('8', g(0.75f, s(0.55f, 1.45f, 0.35f, 1.6f, 0.12f, 1.4f, 0.2f, 1.0f, 0.5f, 0.75f, 0.65f, 0.35f, 0.4f, 0f, 0.1f, 0.3f, 0.3f, 0.75f, 0.55f, 1.05f, 0.6f, 1.4f, 0.4f, 1.6f), joins = false))
        put('9', g(0.75f, s(0.6f, 1.25f, 0.4f, 1.55f, 0.15f, 1.35f, 0.15f, 1.0f, 0.4f, 0.9f, 0.6f, 1.25f, 0.62f, 1.55f, 0.55f, 0.7f, 0.45f, 0f), joins = false))

        // ── capitals: start a word, don't join ──
        val oCap = s(0.5f, 1.8f, 0.15f, 1.5f, 0.05f, 0.7f, 0.35f, 0f, 0.75f, 0.25f, 0.9f, 1.0f, 0.7f, 1.7f, 0.45f, 1.78f)
        val pBowl = s(0.1f, 1.8f, 0.6f, 1.72f, 0.72f, 1.3f, 0.5f, 0.92f, 0.1f, 0.9f)
        val stem = s(0.1f, 0f, 0.12f, 1.8f)
        put('A', g(1.0f, s(0f, 0f, 0.35f, 1.0f, 0.5f, 1.8f, 0.65f, 1.0f, 0.95f, 0f), s(0.22f, 0.65f, 0.78f, 0.68f), joins = false))
        put('B', g(0.85f, stem, s(0.1f, 1.8f, 0.55f, 1.75f, 0.65f, 1.4f, 0.4f, 0.95f, 0.12f, 0.92f, 0.6f, 0.85f, 0.75f, 0.4f, 0.5f, 0.02f, 0.1f, 0f), joins = false))
        put('C', g(0.9f, s(0.8f, 1.5f, 0.55f, 1.8f, 0.2f, 1.5f, 0.05f, 0.8f, 0.25f, 0.1f, 0.55f, 0f, 0.85f, 0.25f), joins = false))
        put('D', g(0.95f, stem, s(0.1f, 1.8f, 0.6f, 1.6f, 0.85f, 0.9f, 0.6f, 0.15f, 0.1f, 0f), joins = false))
        put('E', g(0.8f, s(0.75f, 1.8f, 0.12f, 1.78f, 0.1f, 0.9f, 0.08f, 0f, 0.75f, 0.02f), s(0.1f, 0.92f, 0.6f, 0.95f), joins = false))
        put('F', g(0.75f, s(0.75f, 1.8f, 0.12f, 1.78f, 0.1f, 0.9f, 0.08f, 0f), s(0.1f, 0.92f, 0.6f, 0.95f), joins = false))
        put('G', g(0.95f, s(0.8f, 1.5f, 0.55f, 1.8f, 0.2f, 1.5f, 0.05f, 0.8f, 0.25f, 0.1f, 0.55f, 0f, 0.82f, 0.3f, 0.85f, 0.75f, 0.5f, 0.75f), joins = false))
        put('H', g(0.9f, s(0.1f, 1.8f, 0.08f, 0f), s(0.8f, 1.8f, 0.78f, 0f), s(0.09f, 0.9f, 0.79f, 0.92f), joins = false))
        put('I', g(0.6f, s(0.3f, 1.8f, 0.28f, 0f), s(0.05f, 1.8f, 0.55f, 1.8f), s(0.03f, 0f, 0.53f, 0f), joins = false))
        put('J', g(0.75f, s(0.65f, 1.8f, 0.6f, 0.5f, 0.45f, 0.02f, 0.2f, 0.05f, 0.05f, 0.35f), joins = false))
        put('K', g(0.85f, s(0.1f, 1.8f, 0.08f, 0f), s(0.75f, 1.8f, 0.1f, 0.85f, 0.8f, 0f), joins = false))
        put('L', g(0.8f, s(0.12f, 1.8f, 0.1f, 0f, 0.75f, 0.02f), joins = false))
        put('M', g(1.05f, s(0.05f, 0f, 0.12f, 1.8f, 0.5f, 0.6f, 0.88f, 1.8f, 0.95f, 0f), joins = false))
        put('N', g(0.9f, s(0.08f, 0f, 0.1f, 1.8f, 0.8f, 0f, 0.82f, 1.8f), joins = false))
        put('O', g(1.0f, oCap, joins = false))
        put('P', g(0.8f, stem, pBowl, joins = false))
        put('Q', g(1.0f, oCap, s(0.55f, 0.35f, 0.95f, -0.1f), joins = false))
        put('R', g(0.85f, stem, pBowl, s(0.4f, 0.9f, 0.8f, 0f), joins = false))
        put('S', g(0.8f, s(0.75f, 1.55f, 0.45f, 1.8f, 0.12f, 1.5f, 0.3f, 1.05f, 0.65f, 0.75f, 0.7f, 0.3f, 0.4f, 0f, 0.05f, 0.2f), joins = false))
        put('T', g(0.85f, s(0f, 1.8f, 0.85f, 1.82f), s(0.43f, 1.8f, 0.4f, 0f), joins = false))
        put('U', g(0.9f, s(0.08f, 1.8f, 0.1f, 0.5f, 0.4f, 0f, 0.72f, 0.4f, 0.8f, 1.8f), joins = false))
        put('V', g(0.9f, s(0.02f, 1.8f, 0.42f, 0f, 0.85f, 1.8f), joins = false))
        put('W', g(1.15f, s(0f, 1.8f, 0.25f, 0f, 0.55f, 1.2f, 0.82f, 0f, 1.1f, 1.8f), joins = false))
        put('X', g(0.9f, s(0.05f, 1.8f, 0.82f, 0f), s(0.8f, 1.8f, 0.08f, 0f), joins = false))
        put('Y', g(0.9f, s(0.05f, 1.8f, 0.42f, 0.9f, 0.82f, 1.8f), s(0.43f, 0.9f, 0.4f, 0f), joins = false))
        put('Z', g(0.9f, s(0.05f, 1.78f, 0.8f, 1.8f, 0.05f, 0f, 0.85f, 0.02f), joins = false))

        // ── punctuation ──
        put('.', g(0.3f, s(0.1f, 0.02f, 0.12f, 0.06f), joins = false))
        put(',', g(0.3f, s(0.15f, 0.08f, 0.1f, -0.25f), joins = false))
        put('!', g(0.4f, s(0.2f, 1.8f, 0.17f, 0.5f), s(0.15f, 0.04f, 0.16f, 0.08f), joins = false))
        put('?', g(0.7f, s(0.05f, 1.45f, 0.3f, 1.8f, 0.6f, 1.5f, 0.35f, 1.0f, 0.32f, 0.55f), s(0.3f, 0.04f, 0.31f, 0.08f), joins = false))
        put('\'', g(0.3f, s(0.15f, 1.8f, 0.12f, 1.4f), joins = false))
        put('-', g(0.6f, s(0.1f, 0.6f, 0.5f, 0.62f), joins = false))
        put(':', g(0.3f, s(0.12f, 0.9f, 0.13f, 0.94f), s(0.1f, 0.04f, 0.11f, 0.08f), joins = false))
        put('+', g(0.8f, s(0.1f, 0.75f, 0.7f, 0.77f), s(0.4f, 1.1f, 0.38f, 0.4f), joins = false))
        put('=', g(0.8f, s(0.1f, 0.95f, 0.7f, 0.97f), s(0.1f, 0.55f, 0.7f, 0.57f), joins = false))
    }

    /** Letters it can write; anything else is written as a gap. */
    fun knows(c: Char) = c in GLYPHS || c == ' ' || c == '\n'

    /**
     * Lays [text] out in screen pixels, top-left of the writing at ([left], [top]),
     * letters [xHeight] px tall, wrapping before [right]. Returns the pen strokes,
     * in the order a person would write them.
     */
    fun strokes(text: String, left: Float, top: Float, xHeight: Float, right: Float, seed: Int = text.hashCode()): List<Path> {
        val rnd = Random(seed)
        val slant = tan(Math.toRadians(11.0)).toFloat()
        val lineGap = xHeight * 3.4f
        var baseline = top + xHeight * 1.9f // room for capitals above the first line
        var x = left
        val out = ArrayList<Path>()

        for (word in splitKeepingNewlines(text)) {
            if (word == "\n") { x = left; baseline += lineGap; continue }
            if (word.isEmpty()) { x += xHeight * 0.5f; continue }
            val wordWidth = word.sumOf { ((GLYPHS[it]?.width ?: 0.5f) * xHeight * SPACING).toDouble() }.toFloat()
            if (x > left && x + wordWidth > right) { x = left; baseline += lineGap }

            var joined: MutableList<Pair<Float, Float>>? = null // the running cursive stroke
            val after = ArrayList<List<Pair<Float, Float>>>() // dots and crosses, for after the word
            var prevJoins = false
            var prevHigh = false
            for (ch in word) {
                val glyph = GLYPHS[ch]
                if (glyph == null) { x += xHeight * 0.5f; flush(joined, out); joined = null; prevJoins = false; continue }
                // This letter's own hand: a little bigger or smaller, a little up or down.
                val size = xHeight * (1f + (rnd.nextFloat() - 0.5f) * 0.08f)
                val lift = (rnd.nextFloat() - 0.5f) * xHeight * 0.06f
                fun place(p: Pair<Float, Float>): Pair<Float, Float> {
                    // Tiny per-point wobble: enough to feel drawn, not enough to make bumps.
                    val wob = { (rnd.nextFloat() - 0.5f) * 0.012f }
                    val gx = p.first + wob()
                    val gy = p.second + wob()
                    return (x + gx * size + gy * size * slant) to (baseline - lift - gy * size)
                }
                glyph.strokes.forEachIndexed { i, stroke ->
                    val joining = i == 0 && glyph.joins && prevJoins && joined != null
                    // After a letter that ends up high (o, v, w, b), the join runs across,
                    // not down to the baseline and back up (that would read as an extra hump).
                    val own = if (joining && prevHigh && stroke.size > 2 && stroke[0].second < 0.3f) stroke.drop(1) else stroke
                    val pts = own.map(::place)
                    if (joining) {
                        joined!!.addAll(pts) // the pen never lifts between joined letters
                    } else if (i == 0) {
                        flush(joined, out)
                        joined = pts.toMutableList()
                    } else {
                        after += pts
                    }
                }
                if (!glyph.joins) { flush(joined, out); joined = null }
                prevJoins = glyph.joins
                prevHigh = glyph.strokes[0].last().second > 0.5f
                x += glyph.width * size * SPACING * (1f + (rnd.nextFloat() - 0.5f) * 0.06f)
            }
            flush(joined, out)
            after.forEach { out += smooth(it) }
            x += xHeight * (0.55f + rnd.nextFloat() * 0.15f)
        }
        return out
    }

    private fun splitKeepingNewlines(text: String): List<String> {
        val out = ArrayList<String>()
        text.split('\n').forEachIndexed { i, line ->
            if (i > 0) out += "\n"
            out += line.split(' ')
        }
        return out
    }

    private fun flush(stroke: List<Pair<Float, Float>>?, out: MutableList<Path>) {
        if (stroke != null && stroke.isNotEmpty()) out += smooth(stroke)
    }

    /** A smooth curve through every point (Catmull-Rom, as cubic Béziers). */
    fun smooth(points: List<Pair<Float, Float>>): Path {
        val p = Path()
        if (points.isEmpty()) return p
        p.moveTo(points[0].first, points[0].second)
        if (points.size == 1) { p.lineTo(points[0].first + 0.5f, points[0].second + 0.5f); return p }
        for (i in 0 until points.size - 1) {
            val p0 = points[maxOf(i - 1, 0)]
            val p1 = points[i]
            val p2 = points[i + 1]
            val p3 = points[minOf(i + 2, points.size - 1)]
            p.cubicTo(
                p1.first + (p2.first - p0.first) / 6f, p1.second + (p2.second - p0.second) / 6f,
                p2.first - (p3.first - p1.first) / 6f, p2.second - (p3.second - p1.second) / 6f,
                p2.first, p2.second,
            )
        }
        return p
    }
}
