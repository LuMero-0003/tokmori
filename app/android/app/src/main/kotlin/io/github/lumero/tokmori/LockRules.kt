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

    /** [name]: the size of the names below the rings, 0 where they have no room. */
    data class Look(val place: Float, val ring: Float, val stroke: Float, val text: Float, val name: Float)

    /**
     * Rings side by side in [width] x [height], as large as fits, with
     * [texts] in them; [names] below them only if all are whole. The names
     * take what the rings leave, or little.
     */
    fun look(width: Float, height: Float, texts: List<String>, names: List<String>?, measure: Measure): Look {
        val place = (width - 2 * padding(texts.size)) / texts.size.coerceAtLeast(1)
        val across = place - if (texts.size > 1) GAP_DP else 0f
        val down = height - 2 * padding(texts.size)
        val name = names?.let {
            generateSequence(NAME_MAX_DP) { s -> s - 0.5f }.takeWhile { s -> s >= WidgetText.MIN }
                .filter { s -> s <= NAME_LITTLE_DP || s * LINE <= down - across }
                .firstOrNull { s ->
                    val foot = (down - minOf(across, down - s * LINE) - s * LINE) / 2 + padding(texts.size) + s * (LINE - 1)
                    val room = place - 2 * maxOf(cut(corner(width, height), foot) - padding(texts.size), 0f)
                    it.all { n -> measure(n, s) <= room }
                }
        } ?: 0f
        val ring = minOf(across, down - name * LINE)
        val stroke = ring * 0.08f
        // The number's corners come nearer to the ring than its middle.
        val room = (ring - 2 * stroke) * 0.92f
        val text = generateSequence(ring * if (texts.size > 1) 0.36f else 0.4f) { it - 0.25f }.takeWhile { it > WidgetText.MIN }
            .firstOrNull { s -> texts.all { measure(it, s) <= room } } ?: WidgetText.MIN
        return Look(place, ring, stroke, text, name)
    }

    /** How far in a plate's side is, [up] from its bottom. */
    private fun cut(corner: Float, up: Float): Float {
        val down = (corner - up).coerceIn(0f, corner)
        return corner - sqrt(corner * corner - down * down)
    }

    /** Of the plate behind it all: a circle for one cell; rounder ends of the pill would cut the outer names. */
    fun corner(width: Float, height: Float) = if (width < height * 1.2f) minOf(width, height) / 2 else height * 0.28f

    /** To the plate's edge; alone, the ring needs some of it around. */
    fun padding(count: Int) = if (count > 1) 1f else 2f

    const val LINE = 1.2f
    private const val GAP_DP = 1.5f
    private const val NAME_MAX_DP = 12f
    private const val NAME_LITTLE_DP = 9f
}
