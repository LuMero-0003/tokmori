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
                else -> throw AssertionError(line)
            }
        }
        assertTrue("$kinds", kinds.size == 3 && kinds.values.all { it >= 8 })
    }
}
