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
                if (look.name > 0) for (n in names!!.take(count)) assertTrue(at, measure(n, look.name) <= look.place)
            }
        }
        // The usual pill has the names; a longer one leaves them all out.
        assertTrue(LockRules.look(124f, 56f, texts, listOf("Claude", "Codex", "Gemini"), measure).name >= 8)
        assertEquals(0f, LockRules.look(124f, 56f, texts, listOf("Claude", "Codex", "Antigravity"), measure).name)
    }

    /** As asked after 0.4.2, where the ring had 33.3 dp and "42%" 10.6 of three, "100%" of one 15.3. */
    @Test
    fun aQuarterLargerAsFarAsTheCellGoes() {
        val names = listOf("Claude", "Codex", "Gemini")
        val three = LockRules.look(124f, 56f, listOf("42%", "87%", "20%"), names, measure)
        assertTrue("$three", three.ring >= 39 && three.text >= 1.25f * 10.6f && three.name >= 8)
        val full = LockRules.look(124f, 56f, listOf("42%", "100%", "20%"), names, measure)
        assertTrue("$full", full.text >= 1.2f * 10.2f)
        // The names take nothing of three rings.
        assertEquals(three.copy(name = 0f), LockRules.look(124f, 56f, listOf("42%", "87%", "20%"), null, measure))
        val one = LockRules.look(56f, 56f, listOf("87%"), null, measure)
        assertTrue("$one", one.ring >= 52 && one.text >= 1.25f * 16)
    }

    /** The plate's corners cut no ring, wherever the names push it. */
    @Test
    fun theRingsStayOnThePlate() {
        for (width in 100..200 step 4) for (height in 48..80 step 4) for (count in 1..3) {
            val look = LockRules.look(
                width.toFloat(), height.toFloat(), List(count) { "42%" }, List(count) { "Codex" }, measure,
            )
            val corner = LockRules.corner(width.toFloat(), height.toFloat())
            val x = LockRules.padding(count) + look.place / 2
            val y = (height - look.ring - look.name * LockRules.LINE) / 2 + look.ring / 2
            val out = Math.hypot(maxOf(corner - x, 0f).toDouble(), maxOf(corner - y, 0f).toDouble()) + look.ring / 2
            assertTrue("$width x $height, $count: $look", out <= corner || (x >= corner && y >= corner))
            // Nor the outer names, at their feet.
            if (look.name == 0f) continue
            val foot = y + look.ring / 2 + look.name
            val side = x - measure("Codex", look.name) / 2
            val cut = Math.hypot(maxOf(corner - side, 0f).toDouble(), maxOf(foot - (height - corner), 0f).toDouble())
            assertTrue("$width x $height, $count: $look", cut <= corner || side >= corner)
        }
        // One cell: a circle.
        assertEquals(28f, LockRules.corner(56f, 56f))
    }
}
