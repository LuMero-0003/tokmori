package io.github.lumero.tokmori

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** Holds WidgetRules to what the Dart rules said (test/phone_widget_test.dart). */
class WidgetRulesTest {
    @Test
    fun sameAsTheApp() {
        val lines = javaClass.getResource("/widget_rules.tsv")!!.readText().trim().lines()
        val kinds = mutableMapOf<String, Int>()
        for (line in lines) {
            val f = line.trimEnd('\r').split('\t')
            kinds.merge(f[0], 1, Int::plus)
            when (f[0]) {
                "updated" -> {
                    assertEquals(line, f[3], WidgetRules.updated(f[1].toLong(), f[2].toLong()))
                    assertEquals(line, f[4] == "old", WidgetRules.isOld(f[1].toLong(), f[2].toLong()))
                }
                "countdown" ->
                    assertEquals(line, f[3], WidgetRules.countdown(f[1].toLong(), f[2].toLong()))
                "next" -> {
                    val resets = f[2].split(' ').filter { it.isNotEmpty() }.map {
                        val (name, at, used) = it.split(',')
                        WidgetRules.Reset(name, at.toLong(), used.toDouble())
                    }
                    assertEquals(line, f[3], WidgetRules.nextText(resets, f[1].toLong()))
                }
                "mood" -> {
                    val limits = f[3].split(' ').filter { it.isNotEmpty() }.map {
                        val (used, at) = it.split(',')
                        WidgetRules.Limit(used.toDouble(), at.toLongOrNull())
                    }
                    val mood = WidgetRules.mood(limits, f[1].toLong(), f[2].toLong())
                    assertEquals(line, f[4].uppercase(), mood.name)
                }
                else -> throw AssertionError(line)
            }
        }
        assertTrue("$kinds", kinds.size == 4 && kinds.values.all { it >= 8 })
    }

    @Test
    fun thePeriodsTouchTargetIsAroundItsLabel() {
        assertEquals(0f, WidgetRules.periodTouchTop(0f))
        assertEquals(0f, WidgetRules.periodTouchTop(24f))
        assertEquals(10.5f, WidgetRules.periodTouchTop(49f))
    }

    @Test
    fun theUpdateTimeIsNeverCutShort() {
        assertEquals("53분 전 갱신", WidgetRules.updatedFor(361, "53분 전 갱신"))
        assertEquals("53분 전", WidgetRules.updatedFor(320, "53분 전 갱신"))
        assertEquals("방금", WidgetRules.updatedFor(320, "방금 갱신"))
        assertEquals("", WidgetRules.updatedFor(250, "53분 전 갱신"))
    }

    @Test
    fun moriTakesOnlyTheRoomTheRingsLeave() {
        // A Pixel's 4x2: large; the smallest 4x2: 24 dp; whole pixels.
        assertEquals(4, WidgetRules.moriScale(361, 225, 3, 2.625f))
        assertEquals(2, WidgetRules.moriScale(250, 110, 3, 2.625f))
        assertEquals(2, WidgetRules.moriScale(250, 110, 3, 3f))
        assertEquals(1, WidgetRules.moriScale(180, 90, 4, 1f))
        // 320 dpi: 32 dp where the rings can spare 9 dp, else 16 dp.
        assertEquals(2, WidgetRules.moriScale(320, 148, 3, 2f))
        assertEquals(1, WidgetRules.moriScale(250, 110, 3, 2f))
        assertEquals(4, WidgetRules.messageMoriScale(225, 2.625f))
        assertEquals(2, WidgetRules.messageMoriScale(110, 2.625f))
        assertEquals(0, WidgetRules.messageMoriScale(90, 2.625f))
    }
}
