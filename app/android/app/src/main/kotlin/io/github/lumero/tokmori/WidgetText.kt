package io.github.lumero.tokmori

import kotlin.math.ceil

/** How wide a text is at a size, both in dp. */
typealias Measure = (text: String, size: Float) -> Float

/**
 * The sizes of the widgets' texts in dp. "wanted" is the size with the
 * phone's font scale; it shrinks to the room there is, as nothing in a widget
 * can grow or scroll.
 */
object WidgetText {
    /** The height of a line of size 1. */
    private const val LINE = 1.2f
    const val MIN = 8f
    private const val STEP = 0.5f

    /** Paddings, arrows and their gap in the period's label. */
    private const val PILL_DP = 28f
    private const val PILL_PADDING_Y_DP = 6f
    private const val GAP_DP = 6f

    /** The mini ring before a name, and the gap before a number. */
    private const val MINI_RING_DP = 31f
    private const val VALUE_GAP_DP = 4f

    /** Below this a row rather leaves its ring out. */
    private const val ROW_MIN = 10f

    private fun sizes(from: Float, to: Float) =
        generateSequence(maxOf(from, to)) { it - STEP }.takeWhile { it >= to }

    /** One line in [width] x [height]. */
    fun line(text: String, width: Float, height: Float, wanted: Float, measure: Measure): Float =
        sizes(minOf(wanted, height / LINE), MIN).firstOrNull { measure(text, it) <= width } ?: MIN

    /** The label of the period beside a Mori of [mori] dp, in a header of [height] dp. */
    fun period(text: String, width: Float, mori: Float, height: Float, wanted: Float, measure: Measure): Float =
        line(text, width - mori - GAP_DP - PILL_DP, height - PILL_PADDING_Y_DP, wanted, measure)

    /** [ring]: whether the mini rings have room before the names. */
    data class Rows(val size: Float, val ring: Boolean)

    /** The 2x2 widget's rows, each [width] x [height]; one size for all. */
    fun rows(
        width: Float,
        height: Float,
        wanted: Float,
        names: List<String>,
        values: List<String>,
        measure: Measure,
    ): Rows {
        fun fits(size: Float, before: Float) = before + VALUE_GAP_DP +
            (names.maxOfOrNull { measure(it, size) } ?: 0f) +
            (values.maxOfOrNull { measure(it, size) } ?: 0f) <= width
        val most = minOf(wanted, height / LINE)
        sizes(most, minOf(ROW_MIN, most)).firstOrNull { fits(it, MINI_RING_DP) }?.let { return Rows(it, true) }
        return Rows(sizes(most, MIN).firstOrNull { fits(it, 0f) } ?: MIN, false)
    }

    data class Header(val size: Float, val updated: String)

    /**
     * The 4x2 widget's header beside a Mori of [mori] dp: the period and the
     * reset, and between them the update time as far as there is room. For
     * that the texts give up what the font scale adds, but no more.
     */
    fun header(
        width: Float,
        mori: Float,
        height: Float,
        wanted: Float,
        usual: Float,
        period: String,
        reset: String,
        updated: String,
        measure: Measure,
    ): Header {
        val short = updated.removeSuffix(" 갱신")
        fun fits(size: Float, between: String): Boolean {
            val texts = measure(period, size) + measure(between, size) + measure(reset, size)
            // The gap around the time is there without it, too.
            return mori + PILL_DP + 3 * GAP_DP + texts <= width
        }
        val most = minOf(wanted, (height - PILL_PADDING_Y_DP) / LINE)
        val size = sizes(most, minOf(usual, most)).firstOrNull { fits(it, short) }
            ?: sizes(minOf(usual, most), MIN).firstOrNull { fits(it, "") }
            ?: MIN
        return Header(size, listOf(updated, short, "").first { it.isEmpty() || fits(size, it) })
    }

    /** What is left of a message's [title] and [detail] sizes (1: all) in [width] x [height]. */
    fun message(
        width: Float,
        height: Float,
        title: Pair<String, Float>,
        detail: Pair<String, Float>,
        measure: Measure,
    ): Float {
        // A line breaks between words: it is seldom full.
        fun lines(text: String, size: Float) = ceil(measure(text, size) / (width * 0.85f))
        return generateSequence(1f) { it - 0.05f }.takeWhile { it > 0.3f }.firstOrNull { part ->
            val (t, d) = title.second * part to detail.second * part
            lines(title.first, t) <= 2 && lines(detail.first, d) <= 3 &&
                (lines(title.first, t) * t + lines(detail.first, d) * d) * LINE + 4 <= height
        } ?: 0.3f
    }
}
