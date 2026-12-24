package io.github.lumero.tokmori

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
