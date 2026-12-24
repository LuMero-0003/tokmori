package io.github.lumero.tokmori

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
     * [texts] in them; [names] below them only if all are whole.
     */
    fun look(width: Float, height: Float, texts: List<String>, names: List<String>?, measure: Measure): Look {
        val place = (width - 2 * paddingX(texts.size)) / texts.size.coerceAtLeast(1)
        val name = names?.let {
            generateSequence(NAME_MAX_DP) { s -> s - 0.5f }.takeWhile { s -> s >= WidgetText.MIN }
                .firstOrNull { s -> it.all { n -> measure(n, s) <= place } }
        } ?: 0f
        val ring = minOf(place - if (texts.size > 1) GAP_DP else 0f, height - 2 * PADDING_DP - name * LINE)
        val stroke = ring * 0.1f
        // The number's corners come nearer to the ring than its middle.
        val room = (ring - 2 * stroke) * 0.92f
        val text = generateSequence(ring * 0.32f) { it - 0.25f }.takeWhile { it > WidgetText.MIN }
            .firstOrNull { s -> texts.all { measure(it, s) <= room } } ?: WidgetText.MIN
        return Look(place, ring, stroke, text, name)
    }

    /** The pill's ends are round. */
    fun paddingX(count: Int) = if (count > 1) 6f else PADDING_DP

    const val LINE = 1.2f
    const val PADDING_DP = 3f

    /** Of the dark edge around the rings and Mori. */
    const val EDGE_DP = 1f

    /** The same of the letters, by their size: a wider one would fill them where it is tinted. */
    const val TEXT_EDGE = 0.038f
    private const val GAP_DP = 4f
    private const val NAME_MAX_DP = 10f
}
