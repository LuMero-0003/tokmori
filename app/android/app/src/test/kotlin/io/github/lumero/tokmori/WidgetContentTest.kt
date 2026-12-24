package io.github.lumero.tokmori

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The parser is Android's; here the "parsed" JSON is given. */
class WidgetContentTest {
    private val now = 1_800_000_000_000L
    private val link = mapOf("id" to "a", "generation" to 4_000_000_000L)
    private val ring = mapOf(
        "name" to "Claude Code", "text" to "42%",
        "share" to 42, "used" to 42, "level" to "low", "resetAt" to now,
    )
    private val five = mapOf(
        "period" to "5시간",
        "rings" to listOf(ring, mapOf("name" to "Codex")),
        "resets" to listOf(mapOf("name" to "Claude", "at" to now, "used" to 42.5)),
        "mood" to listOf(mapOf("used" to 42.5, "resetAt" to now), mapOf("used" to 0)),
    )
    private val week = five + mapOf("period" to "주간", "resets" to emptyList<Any>())
    private val model = mapOf(
        "generation" to 4_000_000_000L,
        "uploadedAt" to now,
        "first" to "fiveHour",
        "periods" to mapOf("fiveHour" to five, "weekly" to week),
    )

    private fun of(link: Map<*, *>?, model: Map<*, *>?) = WidgetContent.of("{l}", "{m}") {
        if (it == "{l}") link else model
    }

    @Test
    fun whatTheAppWrites() {
        val v = (of(link, model) as WidgetContent.Values).view(null)
        assertEquals("5시간", v.label)
        assertEquals(listOf("42%", null), v.rings.map { it.text })
        assertEquals(listOf(now, null), v.limits.map { it.resetAt })
        assertEquals(42.5, v.resets.single().used, 0.0)
        val said = mapOf("generation" to 4_000_000_000L, "message" to mapOf("title" to "a", "detail" to "b"))
        assertEquals(WidgetContent.Message("a", "b"), of(link, said))
    }

    @Test
    fun theAppsPeriodUntilTheWidgetHasItsOwn() {
        fun shown(first: String, chosen: Period?) =
            (of(link, model + ("first" to first)) as WidgetContent.Values).view(chosen).label
        assertEquals("5시간", shown("fiveHour", null))
        assertEquals("주간", shown("weekly", null))
        assertEquals("주간", shown("fiveHour", Period.WEEKLY))
        assertEquals("5시간", shown("weekly", Period.FIVE_HOUR))
        assertEquals(Period.WEEKLY, Period.FIVE_HOUR.other)
        assertEquals(Period.FIVE_HOUR, Period.WEEKLY.other)
        for (p in Period.entries) assertEquals(p, Period.of(p.key))
        for (odd in listOf(null, 5, "", "monthly")) assertEquals(null, Period.of(odd))
    }

    @Test
    fun nothingOfTheValuesOnTheLockScreenWhenHidden() {
        val shown = of(link, model)
        assertEquals(shown, shown.onLockScreen(hides = false))
        assertEquals(WidgetContent.Hidden, shown.onLockScreen(hides = true))
        // What is no usage stays.
        for (c in listOf(WidgetContent.Unlinked, WidgetContent.Unavailable, WidgetContent.Message("a", "b"))) {
            assertEquals(c, c.onLockScreen(hides = true))
        }
    }

    /** Review 0.4.1 #4: a background job may leave a model of before the switch. */
    @Test
    fun theSavedSettingDecidesNotTheModel() {
        fun hides(settings: Any?, json: Map<*, *>? = null) = WidgetContent.hides(settings) { json }
        val stale = of(link, model + ("hideOnLockScreen" to false))
        assertEquals(
            WidgetContent.Hidden,
            stale.onLockScreen(hides("{s}", mapOf("hideOnLockScreen" to true))),
        )
        assertFalse(hides("{s}", mapOf("hideOnLockScreen" to false)))
        // Never set.
        assertFalse(hides(null))
        assertFalse(hides("{s}", mapOf("themeMode" to "dark")))
        // Not to be read.
        assertTrue(hides("{{{"))
        assertTrue(hides(5))
        assertTrue(hides("[".repeat(6), mapOf("hideOnLockScreen" to false)))
        for (odd in listOf(null, 0, "false")) assertTrue(hides("{s}", mapOf("hideOnLockScreen" to odd)))
    }

    @Test
    fun theFullestWhenThereIsNoRoomForAll() {
        fun ring(name: String, used: Double?) =
            WidgetContent.Ring(name, used?.let { "$it" }, 0.0, used, null, null)
        val view = WidgetContent.View(
            "",
            listOf(ring("a", 10.0), ring("b", null), ring("c", 90.0), ring("d", 10.0), ring("e", 0.0)),
            emptyList(),
            emptyList(),
        )
        fun shown(count: Int) = view.fullest(count).joinToString("") { it.name }
        assertEquals("abcde", shown(5))
        assertEquals("acde", shown(4))
        assertEquals("acd", shown(3))
        // Of two as full the first; always in the app's order.
        assertEquals("ac", shown(2))
        assertEquals("c", shown(1))
    }

    @Test
    fun onlyOfThePresentLink() {
        assertEquals(WidgetContent.Unlinked, of(null, model))
        assertEquals(WidgetContent.Unlinked, of(link + ("generation" to 1), model))
        assertEquals(WidgetContent.Unlinked, of(link, model - "generation"))
        assertEquals(WidgetContent.Unlinked, of(link + ("generation" to "x"), model))
        val parse = { _: String -> model }
        assertEquals(WidgetContent.Unlinked, WidgetContent.of(null, "{m}", parse))
        assertEquals(WidgetContent.Unlinked, WidgetContent.of(5, "{m}", parse))
        assertEquals(WidgetContent.Unlinked, WidgetContent.of("{l}", null, parse))
    }

    @Test
    fun aPreferenceOfAnotherType() {
        for (odd in listOf(5, true, 1.5f, setOf("a"))) {
            assertEquals(WidgetContent.Unavailable, WidgetContent.of("{l}", odd) { link })
        }
    }

    @Test
    fun damage() {
        assertEquals(WidgetContent.Unavailable, of(link, null))
        fun ringWith(key: String, value: Any?) = "rings" to listOf(ring + (key to value))
        for (bad in listOf(
            "uploadedAt" to "1",
            "uploadedAt" to -1,
            "uploadedAt" to Long.MAX_VALUE,
            "uploadedAt" to 1.5,
            "first" to "monthly",
            "first" to null,
            "periods" to null,
            "periods" to mapOf("fiveHour" to five),
            "periods" to mapOf("fiveHour" to five, "weekly" to 5),
        )) {
            assertEquals("$bad", WidgetContent.Unavailable, of(link, model + bad))
        }
        for (bad in listOf(
            "period" to 5,
            "period" to "x".repeat(201),
            "rings" to null,
            "rings" to mapOf<String, Any>(),
            "rings" to listOf(5),
            "rings" to List(9) { ring },
            ringWith("share", 101),
            ringWith("share", -1),
            ringWith("share", Double.NaN),
            ringWith("share", "42"),
            ringWith("used", 101),
            ringWith("text", 42),
            ringWith("level", null),
            ringWith("resetAt", "soon"),
            "resets" to List(129) { mapOf("name" to "a", "at" to now, "used" to 1) },
            "resets" to listOf(mapOf("name" to "a", "at" to now)),
            "mood" to listOf(mapOf("used" to Double.POSITIVE_INFINITY)),
            "mood" to listOf(mapOf("used" to 1, "resetAt" to "x")),
        )) {
            val periods = mapOf("fiveHour" to five, "weekly" to week + bad)
            assertEquals("$bad", WidgetContent.Unavailable, of(link, model + ("periods" to periods)))
        }
        val said = mapOf("generation" to 4_000_000_000L, "message" to mapOf("title" to 5, "detail" to "b"))
        assertEquals(WidgetContent.Unavailable, of(link, said))
    }

    @Test
    fun tooLongOrTooDeepIsNotEvenParsed() {
        assertTrue(WidgetContent.bounded("""{"a":{"b":{"c":[{}]}}}"""))
        assertFalse(WidgetContent.bounded("[".repeat(6)))
        assertFalse(WidgetContent.bounded("x".repeat(32 * 1024 + 1)))
        val r = WidgetContent.of("{l}", "[".repeat(30_000)) {
            check(it == "{l}") { "parsed" }
            link
        }
        assertEquals(WidgetContent.Unavailable, r)
    }
}
