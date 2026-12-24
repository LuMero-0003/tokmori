package io.github.lumero.tokmori

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** With widths about those of Roboto bold. */
class WidgetTextTest {
    private val measure: Measure = { text, size ->
        size * text.sumOf { if (it > '\u1100') 0.92 else if (it == ' ') 0.25 else 0.58 }.toFloat()
    }
    private val names = listOf("Claude Code", "Codex", "Gemini")
    private val values = listOf("100%", "87%", "대기")

    private fun rowWidth(rows: WidgetText.Rows) =
        measure("Claude Code", rows.size) + measure("100%", rows.size) + 4 + if (rows.ring) 31 else 0

    @Test
    fun rowsFitAtEveryFontScale() {
        for (scale in listOf(0.85f, 1f, 1.3f, 2f)) {
            for (width in 110..220 step 10) for (height in listOf(18f, 24f, 40f)) {
                val room = width - 24f
                val rows = WidgetText.rows(room, height, 13 * scale, names, values, measure)
                val at = "$width x $height at $scale: $rows"
                assertTrue(at, rowWidth(rows) <= room)
                assertTrue(at, rows.size * 1.2f <= height)
                assertTrue(at, rows.size in 8f..13 * scale)
            }
        }
        // The narrowest: names and numbers whole, without the rings.
        assertFalse(WidgetText.rows(86f, 18f, 13f, names, values, measure).ring)
        // A Pixel's: all of it, and larger with a larger font.
        val usual = WidgetText.rows(151f, 40f, 13f, names, values, measure)
        assertEquals(WidgetText.Rows(13f, true), usual)
        assertTrue(WidgetText.rows(200f, 40f, 26f, names, values, measure).size > 13)
    }

    @Test
    fun theHeaderFitsAtEveryFontScale() {
        val reset = "Claude 리셋 3일 23시간"
        fun header(width: Int, scale: Float, height: Float = 22f, mori: Float = 24f) = WidgetText.header(
            width - 28f, mori, height, 12 * scale, 12f, "5시간", reset, "53분 전 갱신", measure,
        )
        for (scale in listOf(0.85f, 1f, 1.3f, 2f)) for (width in 250..420 step 10) {
            val h = header(width, scale)
            val texts = measure("5시간", h.size) + measure(reset, h.size) + measure(h.updated, h.size)
            assertTrue("$width at $scale: $h", 24 + 6 + 28 + 6 + 6 + texts <= width - 28)
            assertTrue(h.size * 1.2f + 6 <= 22)
        }
        assertEquals("53분 전 갱신", header(361, 1f).updated)
        assertEquals("53분 전", header(315, 1f).updated)
        assertEquals("", header(250, 1f).updated)
        // The time goes before a larger font.
        assertEquals("53분 전", header(361, 2f, height = 49f, mori = 49f).updated)
    }

    @Test
    fun theLabelAndTheLinesStayInTheirPlace() {
        for (scale in listOf(1f, 1.3f, 2f)) {
            val label = WidgetText.period("5시간", 86f, 12f, 22f, 12 * scale, measure)
            assertTrue(12 + 6 + 28 + measure("5시간", label) <= 86)
            assertTrue(label * 1.2f + 6 <= 22)
            val line = WidgetText.line("Gemini 리셋 3일 4시간", 126f, 14f, 11 * scale, measure)
            assertTrue(measure("Gemini 리셋 3일 4시간", line) <= 126 && line * 1.2f <= 14)
        }
        assertEquals(8f, WidgetText.line("x".repeat(99), 86f, 14f, 11f, measure))
    }

    @Test
    fun aMessageFits() {
        fun part(width: Float, height: Float, scale: Float) = WidgetText.message(
            width, height, "사용량을 표시할 수 없어요" to 14 * scale, "눌러서 앱을 열어 주세요" to 12 * scale, measure,
        )
        assertEquals(1f, part(151f, 200f, 1f))
        for (scale in listOf(1f, 1.3f, 2f)) {
            val size = 14 * scale * part(86f, 94f, scale)
            assertTrue("$size", size in 7f..14f)
        }
        assertTrue(part(151f, 200f, 1.3f) > 0.9f)
    }
}
