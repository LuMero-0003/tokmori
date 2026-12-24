package io.github.lumero.tokmori

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class LockRulesTest {
    private val now = 1_000_000_000L
    private val measure: Measure = { text, size ->
        size * text.sumOf { if (it > '\u1100') 0.92 else 0.6 }.toFloat()
    }

    private fun ring(name: String, used: Double?, resetAt: Long? = now + 1) =
        WidgetContent.Ring(name, name.take(6), used?.let { "${it.toInt()}%" }, used ?: 0.0, used, "low", resetAt)

    private fun shown(count: Int, vararg rings: WidgetContent.Ring) =
        LockRules.shown(WidgetContent.View("5시간", rings.toList(), listOf(), listOf()), count, now)
            .map { it.ring.name to it.text }

    @Test
    fun thePillShowsTheFullestThreeInTheirOrder() {
        assertEquals(
            listOf("Claude Code" to "42%", "Codex" to "100%", "OpenCode" to "50%"),
            shown(3, ring("Claude Code", 42.0), ring("Codex", 100.0), ring("Gemini", 20.0), ring("OpenCode", 50.0)),
        )
        assertEquals(listOf("Codex" to "7%"), shown(3, ring("Codex", 7.0)))
        assertEquals(listOf<Any>(), shown(3))
    }

    @Test
    fun theCircleShowsTheFullest() {
        assertEquals(listOf("Codex" to "87%"), shown(1, ring("Claude Code", 42.0), ring("Codex", 87.0)))
        // One without a value only when there is nothing else.
        assertEquals(listOf("Codex" to "0%"), shown(1, ring("Claude Code", null), ring("Codex", 0.0)))
        assertEquals(listOf("Codex" to "—"), shown(1, ring("Codex", null)))
    }

    /** As in the 2x2 widget: the number is of before the reset. */
    @Test
    fun aPassedResetWaits() {
        assertEquals(listOf("Codex" to "대기"), shown(1, ring("Codex", 87.0, resetAt = now)))
    }

    @Test
    fun allOfItFits() {
        val texts = listOf("100%", "100%", "대기")
        for (width in 100..200 step 4) for (height in 48..80 step 4) for (count in 1..3) {
            for (names in listOf(listOf("Claude", "Codex", "Gemini"), listOf("Claude", "Codex", "OpenCode"), null)) {
                val look = LockRules.look(
                    width.toFloat(), height.toFloat(), texts.take(count), names?.take(count), measure,
                )
                val at = "$width x $height, $count of $names: $look"
                assertTrue(at, look.ring * count <= width && look.ring >= 24)
                assertTrue(at, look.ring + look.name * LockRules.LINE <= height)
                for (t in texts.take(count)) assertTrue(at, measure(t, look.text) <= look.ring - 2 * look.stroke)
                assertTrue(at, look.text >= 8)
                // The dark edges stay in the picture and off the next ring.
                assertTrue(at, look.ring + 2 * LockRules.EDGE_DP <= minOf(look.place, height.toFloat()))
                assertTrue(at, LockRules.paddingX(count) >= LockRules.EDGE_DP)
                if (look.name > 0) for (n in names!!.take(count)) assertTrue(at, measure(n, look.name) <= look.place)
            }
        }
        // The usual pill has the names; a longer one leaves them all out.
        assertTrue(LockRules.look(124f, 56f, texts, listOf("Claude", "Codex", "Gemini"), measure).name >= 8)
        assertEquals(0f, LockRules.look(124f, 56f, texts, listOf("Claude", "Codex", "Antigravity"), measure).name)
    }
}
