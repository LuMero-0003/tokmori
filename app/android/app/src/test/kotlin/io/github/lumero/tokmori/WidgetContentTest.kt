package io.github.lumero.tokmori

import com.google.gson.JsonElement
import com.google.gson.JsonParser
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The parser is Android's; here the "parsed" JSON is given, or Gson's. */
class WidgetContentTest {
    /** As `UsageWidget.parse` does with Android's. */
    private fun parse(json: String): Map<*, *>? = plain(JsonParser.parseString(json)) as? Map<*, *>

    private fun plain(json: JsonElement): Any? = when {
        json.isJsonObject -> json.asJsonObject.entrySet().associate { it.key to plain(it.value) }
        json.isJsonArray -> json.asJsonArray.map(::plain)
        json.isJsonNull -> null
        json.asJsonPrimitive.isBoolean -> json.asBoolean
        json.asJsonPrimitive.isString -> json.asString
        else -> json.asString.toLongOrNull() ?: json.asDouble
    }

    /** widget_models.tsv is what the app writes (test/phone_widget_test.dart). */
    @Test
    fun theTextTheAppWrites() {
        val said = javaClass.getResource("/widget_models.tsv")!!.readText().trim().lines().associate {
            val (what, link, model) = it.trimEnd('\r').split('\t')
            what to WidgetContent.of(link, model, ::parse)
        }
        val v = said["values"] as WidgetContent.Values
        assertEquals(Period.WEEKLY, v.first)
        val five = v.view(Period.FIVE_HOUR)
        assertEquals("5시간", five.label)
        assertEquals(listOf("Claude Code", "Codex", "Gemini", "OpenCode"), five.rings.map { it.name })
        assertEquals(listOf("Claude", "Codex", "Gemini", "OpenCode"), five.rings.map { it.short })
        assertEquals("42%", five.rings[0].text)
        assertEquals(42.0, five.rings[0].used!!, 0.0)
        assertEquals("low", five.rings[0].level)
        assertTrue(five.resets.isNotEmpty() && five.limits.isNotEmpty())
        assertEquals("주간", v.view(Period.WEEKLY).label)
        assertEquals("아직 받은 값이 없어요", (said["nothing yet"] as WidgetContent.Message).title)
        assertEquals("연결이 끊어졌어요", (said["gone"] as WidgetContent.Message).title)
        assertEquals(WidgetContent.Unlinked, said["another link"])
        assertEquals(4, said.size)
    }

    /** Review 0.4.1 #8. */
    @Test
    fun bracketsInATextAreNoDepth() {
        // Closing ones do not make room for more opening ones.
        val deep = """{"a":"]]]]]]]]","b":[[[[[[1]]]]]]}"""
        assertFalse(WidgetContent.bounded(deep))
        assertEquals(WidgetContent.Unavailable, WidgetContent.of("{}", deep) { if (it == "{}") link else parse(it) })
        assertFalse(WidgetContent.bounded("""{"a":"\\\"]]]]]]","b":[[[[[[1]]]]]]}"""))
        assertFalse(WidgetContent.bounded("""]]]]]][[[[[[[[[["""))
        // Opening ones within a text are only that.
        val odd = """{"generation":4000000000,"message":{"title":"[[[[[[ \"{{{{ \\","detail":"]}'"}}"""
        assertTrue(WidgetContent.bounded(odd))
        assertEquals(
            WidgetContent.Message("[[[[[[ \"{{{{ \\", "]}'"),
            WidgetContent.of("{}", odd) { if (it == "{}") link else parse(it) },
        )
        // Android's parser takes more than JSON; that is not read as a text here.
        for (lenient in listOf("""{'"':[[[[[[1]]]]]]}""", """{"a":1/*"*/}""", "{\"a\":1#\"\n}", """{"a"=1}""")) {
            assertFalse(lenient, WidgetContent.bounded(lenient))
        }
        assertFalse(WidgetContent.bounded("""{"a":"b"""))
    }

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
    fun theShortNameOrTheWholeInAnOlderModel() {
        fun read(ring: Map<*, *>) =
            of(link, model + ("periods" to mapOf("fiveHour" to (five + ("rings" to listOf(ring))), "weekly" to week)))
        fun short(ring: Map<*, *>) = (read(ring) as WidgetContent.Values).view(null).rings.single().short
        assertEquals("Claude", short(ring + ("short" to "Claude")))
        assertEquals("Claude Code", short(ring))
        for (odd in listOf(null, 5)) assertEquals(WidgetContent.Unavailable, read(ring + ("short" to odd)))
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
            WidgetContent.Ring(name, name, used?.let { "$it" }, 0.0, used, null, null)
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
