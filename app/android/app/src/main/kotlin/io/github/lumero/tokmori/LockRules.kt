package io.github.lumero.tokmori

import kotlin.math.sqrt

/** What the lock-screen widgets (LockUsageWidget) show and how large, in dp. */
object LockRules {
    /** [text]: in the ring; the number, unless its reset has passed ([waits]). */
    class Shown(val ring: WidgetContent.Ring, val text: String, val waits: Boolean)

    /** The [count] fullest services, by the rule of the 2x2 widget. */
    fun shown(view: WidgetContent.View, count: Int, now: Long): List<Shown> = view.fullest(count).map {
        val waits = it.resetAt != null && WidgetRules.passed(it.resetAt, now)
        Shown(it, if (waits) WidgetRules.RESET_PASSED_SHORT else it.text ?: "—", waits)
    }

    /** Where the period stands, by its middle. */
    data class Mark(val x: Float, val y: Float, val size: Float)

    /** [name]: the size of the names below the rings, 0 where they have no room. [top]: of the rings. */
    data class Look(
        val place: Float,
        val ring: Float,
        val stroke: Float,
        val text: Float,
        val name: Float,
        val top: Float,
        val period: Mark,
    )

    /**
     * Rings side by side in [width] x [height], as large as fits, with
     * [texts] in them; [names] below them only if all are whole. The period,
     * one of [periods], stands above them or between their tops, and takes of
     * the rings only where neither has room; without [names], in the one ring.
     */
    fun look(
        width: Float,
        height: Float,
        texts: List<String>,
        names: List<String>?,
        periods: List<String>,
        measure: Measure,
    ): Look {
        val place = (width - 2 * paddingX(texts.size)) / texts.size.coerceAtLeast(1)
        val name = names?.let {
            generateSequence(NAME_MAX_DP) { s -> s - 0.5f }.takeWhile { s -> s >= WidgetText.MIN }
                .firstOrNull { s -> it.all { n -> measure(n, s) <= place } }
        } ?: 0f
        val below = name * LINE
        val largest = minOf(place - if (texts.size > 1) GAP_DP else 0f, height - 2 * PADDING_DP - below)
        val wide = { size: Float -> periods.maxOf { measure(it, size) } }
        val beside = if (names == null) null else beside(width, height, texts.size, place, largest, below, wide)
        val above = names != null && beside == null
        val ring = if (above) minOf(largest, height - below - WidgetText.MIN * LINE - 1) else largest
        val left = height - ring - below
        val period = when {
            names == null -> Mark(width / 2, height / 2 + ring * 0.25f, ring * 0.16f)
            beside != null -> beside
            else -> {
                val size = minOf(NAME_MAX_DP, (left - 1) / LINE)
                // What is over goes above it, below it and below the names.
                Mark(width / 2, 1 + size * GLYPH / 2 + (left - 1 - size * LINE) / 3, size)
            }
        }
        val stroke = ring * 0.1f
        // The number's corners come nearer to the ring than its middle.
        val room = (ring - 2 * stroke) * 0.92f
        val text = generateSequence(ring * 0.32f) { it - 0.25f }.takeWhile { it > WidgetText.MIN }
            .firstOrNull { s -> texts.all { measure(it, s) <= room } } ?: WidgetText.MIN
        val top = if (above) left - (left - 1 - period.size * LINE) / 3 else left / 2
        return Look(place, ring, stroke, text, name, top, period)
    }

    /** Between the tops of the first two rings, or right of the only one; null without room or need. */
    private fun beside(
        width: Float,
        height: Float,
        count: Int,
        place: Float,
        ring: Float,
        below: Float,
        wide: (Float) -> Float,
    ): Mark? {
        val left = height - ring - below
        if (left >= WidgetText.MIN * LINE + 1) return null
        val size = generateSequence(NAME_MAX_DP) { it - 0.5f }.takeWhile { it >= WidgetText.MIN }.firstOrNull {
            // How far in the rings come at the mark's foot.
            val r = ring / 2 + EDGE_DP
            val down = (1 + it * LINE - (left / 2 - EDGE_DP)).coerceIn(0f, r)
            val chord = sqrt(r * r - (r - down) * (r - down))
            val room = if (count > 1) place - 2 * chord else (width - ring) / 2 - EDGE_DP - PADDING_DP
            wide(it) + 2 <= room
        } ?: return null
        val x = if (count > 1) paddingX(count) + place else (width + ring) / 2 + EDGE_DP + 1 + wide(size) / 2
        return Mark(x, 1 + size * LINE / 2, size)
    }

    /** The pill's ends are round. */
    fun paddingX(count: Int) = if (count > 1) 6f else PADDING_DP

    const val LINE = 1.2f

    /** How much of a text's size its letters are high, Korean ones too. */
    private const val GLYPH = 0.86f
    const val PADDING_DP = 3f

    /** Of the dark edge around the rings and Mori. */
    const val EDGE_DP = 1f

    /** The same of the letters, by their size: a wider one would fill them where it is tinted. */
    const val TEXT_EDGE = 0.038f
    private const val GAP_DP = 4f
    private const val NAME_MAX_DP = 10f
}
