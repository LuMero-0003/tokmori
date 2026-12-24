package io.github.lumero.tokmori

/** Which limits a widget shows; [key] as `WidgetPeriod.name` in the app. */
enum class Period(val key: String) {
    FIVE_HOUR("fiveHour"),
    WEEKLY("weekly");

    val other get() = if (this == WEEKLY) FIVE_HOUR else WEEKLY

    companion object {
        fun of(key: Any?): Period? = entries.find { it.key == key }
    }
}

/**
 * What the app or its background job left for the widget
 * (lib/mobile/phone_widget.dart), checked before anything is drawn from it:
 * a damaged file must not crash the launcher's widget.
 */
sealed interface WidgetContent {
    /** Not linked, or the model is of another link than the present one. */
    data object Unlinked : WidgetContent

    /** There is a model, but not one that can be shown. */
    data object Unavailable : WidgetContent

    /** On the lock screen, where the app's setting hides the values. */
    data object Hidden : WidgetContent

    /** What of it a widget on the lock screen shows, where the user [hides] the values. */
    fun onLockScreen(hides: Boolean): WidgetContent = if (hides && this is Values) Hidden else this

    data class Message(val title: String, val detail: String) : WidgetContent

    /**
     * [text], [used] and [level] are null without a value; [share] is what
     * is drawn; [short]: its name where [name] has no room.
     */
    data class Ring(
        val name: String,
        val short: String,
        val text: String?,
        val share: Double,
        val used: Double?,
        val level: String?,
        val resetAt: Long?,
    )

    /** One period's values; [label]: "5시간" or "주간". */
    class View(
        val label: String,
        val rings: List<Ring>,
        val resets: List<WidgetRules.Reset>,
        val limits: List<WidgetRules.Limit>,
    ) {
        /** The [count] services with the most used, in their own order. */
        fun fullest(count: Int): List<Ring> {
            val kept = rings.sortedByDescending { it.used ?: -1.0 }.take(count)
            return rings.filter { it in kept }
        }
    }

    /** [first]: the app's setting, for a widget without a choice of its own. */
    class Values(
        val uploadedAt: Long,
        val first: Period,
        private val views: Map<Period, View>,
    ) : WidgetContent {
        fun view(chosen: Period?): View = views.getValue(chosen ?: first)
    }

    companion object {
        /**
         * [link]: the app's saved link (`phone.link`), [model]: the saved
         * model, both as the preferences hold them, of any type. The link
         * decides: without it, or with a model of an earlier one, nothing of
         * the model is shown. [parse] gives a JSON object's content as maps
         * and lists, null for anything else.
         */
        fun of(link: Any?, model: Any?, parse: (String) -> Map<*, *>?): WidgetContent {
            val generation = read(link, parse)?.get("generation").whole() ?: return Unlinked
            if (model == null) return Unlinked
            val json = read(model, parse) ?: return Unavailable
            if (json["generation"].whole() != generation) return Unlinked
            return message(json) ?: values(json) ?: Unavailable
        }

        /**
         * Whether the user hides the values on the lock screen, by the
         * app's saved [settings] (`phone.settings`) as they are now: a model
         * may be older than them. Without settings that is off; settings that
         * cannot be read hide.
         */
        fun hides(settings: Any?, parse: (String) -> Map<*, *>?): Boolean {
            if (settings == null) return false
            val json = read(settings, parse) ?: return true
            return "hideOnLockScreen" in json && json["hideOnLockScreen"] != false
        }

        private fun read(saved: Any?, parse: (String) -> Map<*, *>?): Map<*, *>? =
            (saved as? String)?.takeIf(::bounded)?.let(parse)

        /**
         * Not too long or too deeply nested to be parsed. Brackets within a
         * text do not count; what only Android's parser takes for JSON (other
         * quotes, comments) is refused, as texts would be told wrongly then.
         */
        fun bounded(json: String): Boolean {
            if (json.length > MAX_CHARS) return false
            var depth = 0
            var text = false
            var escaped = false
            for (c in json) {
                if (text) {
                    if (escaped) escaped = false
                    else if (c == '\\') escaped = true
                    else if (c == '"') text = false
                    continue
                }
                when (c) {
                    '"' -> text = true
                    '{', '[' -> if (++depth > MAX_DEPTH) return false
                    '}', ']' -> if (--depth < 0) return false
                    ':', ',', '+', '-', '.', ' ', '\t', '\r', '\n' -> {}
                    else -> if (c !in '0'..'9' && c !in 'a'..'z' && c !in 'A'..'Z') return false
                }
            }
            return !text && depth == 0
        }

        private fun message(json: Map<*, *>): Message? {
            val m = json["message"] as? Map<*, *> ?: return null
            return Message(m["title"].text() ?: return null, m["detail"].text() ?: return null)
        }

        private fun values(json: Map<*, *>): Values? {
            val periods = json["periods"] as? Map<*, *> ?: return null
            return Values(
                uploadedAt = json["uploadedAt"].time() ?: return null,
                first = Period.of(json["first"]) ?: return null,
                views = Period.entries.associateWith {
                    (periods[it.key] as? Map<*, *>)?.let(::view) ?: return null
                },
            )
        }

        private fun view(json: Map<*, *>): View? = View(
            label = json["period"].text() ?: return null,
            rings = json["rings"].each(MAX_RINGS, ::ring) ?: return null,
            resets = json["resets"].each(MAX_LIMITS) {
                WidgetRules.Reset(
                    it["name"].text() ?: return@each null,
                    it["at"].time() ?: return@each null,
                    it["used"].percent() ?: return@each null,
                )
            } ?: return null,
            limits = json["mood"].each(MAX_LIMITS) {
                val used = it["used"].percent() ?: return@each null
                val resetAt = it["resetAt"].time()
                if (resetAt == null && "resetAt" in it) return@each null
                WidgetRules.Limit(used, resetAt)
            } ?: return null,
        )

        private fun ring(json: Map<*, *>): Ring? {
            val name = json["name"].text() ?: return null
            // A model of before 0.4.2 has none.
            val short = if ("short" in json) json["short"].text() ?: return null else name
            if ("text" !in json) return Ring(name, short, null, 0.0, null, null, null)
            val resetAt = json["resetAt"].time()
            if (resetAt == null && "resetAt" in json) return null
            return Ring(
                name,
                short,
                json["text"].text() ?: return null,
                json["share"].percent() ?: return null,
                json["used"].percent() ?: return null,
                json["level"].text() ?: return null,
                resetAt,
            )
        }

        private fun <T> Any?.each(max: Int, read: (Map<*, *>) -> T?): List<T>? {
            val list = (this as? List<*>)?.takeIf { it.size <= max } ?: return null
            return list.map { (it as? Map<*, *>)?.let(read) ?: return null }
        }

        private fun Any?.text(): String? = (this as? String)?.takeIf { it.length <= MAX_TEXT }

        private fun Any?.whole(): Long? = when (this) {
            is Int -> toLong()
            is Long -> this
            else -> null
        }

        private fun Any?.time(): Long? = whole()?.takeIf { it in 0..MAX_TIME }

        private fun Any?.percent(): Double? =
            (this as? Number)?.toDouble()?.takeIf { it in 0.0..100.0 }

        private const val MAX_CHARS = 32 * 1024
        private const val MAX_DEPTH = 5
        private const val MAX_TEXT = 200
        private const val MAX_RINGS = 8

        /** As many as the sync payload may hold (16 for each service). */
        private const val MAX_LIMITS = MAX_RINGS * 16

        /** The year 2100. */
        private const val MAX_TIME = 4_102_444_800_000L
    }
}
