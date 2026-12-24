package io.github.lumero.tokmori

import kotlin.math.ceil

/**
 * What the widget says that depends on the time, in milliseconds since the
 * epoch. The same rules as the app's (display_rules.dart, widget_reset.dart,
 * phone_copy.dart): widget_rules.tsv, written from those, is the test of
 * both.
 */
object WidgetRules {
    private const val MINUTE = 60_000L
    private const val HOUR = 60 * MINUTE
    private const val DAY = 24 * HOUR
    private const val CLOCK_TOLERANCE = 5 * MINUTE
    private const val OLD_AFTER = 30 * MINUTE

    const val RESET_PASSED = "PC 갱신 대기"

    /** The same where there is no room for it. */
    const val RESET_PASSED_SHORT = "대기"

    /** Mori's face (`MoriStage`) and its still sprite in assets/mori. */
    enum class Mood(val file: String) {
        CALM("calm_idle_0.png"),
        PUFFED("puffed_idle_0.png"),
        BURSTING("bursting_idle_0.png"),
        ASLEEP("asleep_sleep_0.png"),
    }

    class Limit(val used: Double, val resetAt: Long?)

    /**
     * `phoneMoriStage`: by the fullest limit whose reset is still ahead;
     * calm when none is, or the values are old.
     */
    fun mood(limits: List<Limit>, uploadedAt: Long, now: Long): Mood {
        if (isOld(uploadedAt, now)) return Mood.CALM
        val max = limits
            .filter { it.resetAt == null || !passed(it.resetAt, now) }
            .maxOfOrNull { it.used } ?: 0.0
        return when {
            max < 50 -> Mood.CALM
            max < 80 -> Mood.PUFFED
            max < 100 -> Mood.BURSTING
            else -> Mood.ASLEEP
        }
    }

    /**
     * Pixels per art pixel of a Mori above [rings] rings in a widget of
     * [width] x [height] dp: as large as fits without making the rings
     * smaller, up to [MORI_MAX_DP]; but at least [MORI_CLEAR_DP], to be made
     * out, while the rings keep [RING_MIN_DP]. Always whole, so the pixel art
     * stays sharp.
     */
    fun moriScale(width: Int, height: Int, rings: Int, density: Float): Int {
        val ring = (width - 2 * PADDING_X_DP) / rings.coerceAtLeast(1) - RING_GAP_DP
        val both = height - 2 * PADDING_Y_DP - LABEL_DP
        val fits = scaleFor((both - ring).coerceIn(HEADER_DP, MORI_MAX_DP), density)
        val clear = ceil(MORI_CLEAR_DP * density / MORI_ART).toInt()
        val roomForClear = both - clear * MORI_ART / density >= RING_MIN_DP
        return maxOf(fits, if (roomForClear) clear else 1)
    }

    /** What there is room for in a small widget; see [small]. */
    class Small(val rows: Int, val moriScale: Int, val lines: Int)

    /**
     * The 2x2 widget at [width] x [height] dp: a row for each of [rings] up
     * to three, and below them one line or two (reset, update). A Mori to
     * make out if that costs no row, larger where there is room to spare.
     */
    fun small(width: Int, height: Int, rings: Int, density: Float): Small {
        val body = height - 2 * SMALL_PADDING_Y_DP
        fun header(scale: Int) = maxOf(scale * MORI_ART / density, HEADER_MIN_DP)
        fun rows(scale: Int) = ((body - header(scale) - LINE_DP) / ROW_DP).toInt()
            .coerceIn(1, rings.coerceIn(1, SMALL_ROWS))
        val rows = rows(1)
        val clear = ceil(MORI_CLEAR_DP * density / MORI_ART).toInt()
        val room = minOf(
            body - rows * EASY_ROW_DP - 2 * LINE_DP,
            width - 2 * SMALL_PADDING_X_DP - PERIOD_DP,
            MORI_MAX_DP,
        )
        val scale = maxOf(scaleFor(room, density), if (rows(clear) == rows) clear else 1)
        val left = body - header(scale) - rows * (ROW_DP + 2)
        return Small(rows, scale, if (left >= 2 * LINE_DP) 2 else 1)
    }

    /** The same above a message; 0 when there is no room for a Mori to make out. */
    fun messageMoriScale(height: Int, density: Float, small: Boolean = false): Int {
        val spare = height - 2 * PADDING_Y_DP - if (small) SMALL_MESSAGE_DP else MESSAGE_DP
        val scale = scaleFor(spare.coerceIn(0, MORI_MAX_DP), density)
        return if (scale * MORI_ART / density < MESSAGE_MORI_MIN_DP) 0 else scale
    }

    /**
     * How far down the widget the touch target of the period's label starts,
     * in dp: around the middle of the header, which [mori] (its height) fills,
     * [paddingY] from the top.
     */
    fun periodTouchTop(mori: Float, paddingY: Int): Float =
        (paddingY + maxOf(mori, HEADER_MIN_DP) / 2 - TOUCH_DP / 2).coerceAtLeast(0f)

    private fun scaleFor(dp: Int, density: Float) = (dp * density / MORI_ART).toInt()

    /** Mori is drawn on 32x32 art pixels. */
    const val MORI_ART = 32
    private const val MORI_CLEAR_DP = 20
    private const val RING_MIN_DP = 48
    private const val HEADER_DP = 25
    private const val MORI_MAX_DP = 49

    // usage_widget.xml
    const val PADDING_X_DP = 14
    const val PADDING_Y_DP = 10
    private const val RING_GAP_DP = 10
    private const val HEADER_MIN_DP = 22f
    private const val TOUCH_DP = 48f
    private const val LABEL_DP = 18
    private const val MESSAGE_DP = 62
    private const val MESSAGE_MORI_MIN_DP = 16

    // usage_widget_small.xml
    const val SMALL_PADDING_X_DP = 12
    const val SMALL_PADDING_Y_DP = 8
    const val SMALL_ROWS = 3
    private const val ROW_DP = 18
    private const val EASY_ROW_DP = 24
    private const val LINE_DP = 14

    /** The label with its arrows and the gap before it. */
    private const val PERIOD_DP = 64
    private const val SMALL_MESSAGE_DP = 88

    class Reset(val name: String, val at: Long, val used: Double)

    /** "3분 전 갱신". */
    fun updated(uploadedAt: Long, now: Long): String {
        val ago = now - uploadedAt
        return when {
            ago < -CLOCK_TOLERANCE -> "갱신 시각을 알 수 없어요"
            ago < MINUTE -> "방금 갱신"
            ago < HOUR -> "${ago / MINUTE}분 전 갱신"
            ago < DAY -> "${ago / HOUR}시간 전 갱신"
            else -> "${ago / DAY}일 전 갱신"
        }
    }

    /** [updated] as it fits beside the period and the reset, [width] dp wide. */
    fun updatedFor(width: Int, updated: String): String = when {
        width >= 345 -> updated
        width >= 300 -> updated.removeSuffix(" 갱신")
        else -> ""
    }

    fun isOld(uploadedAt: Long, now: Long): Boolean {
        val ago = now - uploadedAt
        return ago > OLD_AFTER || ago < -CLOCK_TOLERANCE
    }

    fun passed(resetAt: Long, now: Long): Boolean = resetAt <= now

    /** "2시간 10분", "35분", "3일 4시간". */
    fun countdown(resetAt: Long, now: Long): String {
        if (passed(resetAt, now)) return RESET_PASSED
        val left = resetAt - now
        if (left < MINUTE) return "곧 갱신"
        val days = left / DAY
        val hours = left / HOUR % 24
        val minutes = left / MINUTE % 60
        return when {
            days > 0 -> if (hours > 0) "${days}일 ${hours}시간" else "${days}일"
            hours > 0 -> if (minutes > 0) "${hours}시간 ${minutes}분" else "${hours}시간"
            else -> "${minutes}분"
        }
    }

    /**
     * Among resets still ahead the soonest of limits at 50 % or more, else
     * the soonest; when all have passed, the first of those.
     */
    fun next(resets: List<Reset>, now: Long): Reset? {
        val ahead = resets.filter { !passed(it.at, now) }
        return ahead.filter { it.used >= 50 }.minByOrNull { it.at }
            ?: ahead.minByOrNull { it.at }
            ?: resets.minByOrNull { it.at }
    }

    /** "Codex 리셋 35분"; empty without a reset. */
    fun nextText(resets: List<Reset>, now: Long): String {
        val reset = next(resets, now) ?: return ""
        val text = countdown(reset.at, now)
        val counts = !passed(reset.at, now) && reset.at - now >= MINUTE
        return if (counts) "${reset.name} 리셋 $text" else "${reset.name} $text"
    }
}
