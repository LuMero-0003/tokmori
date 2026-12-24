package io.github.lumero.tokmori

import android.content.SharedPreferences

/** The period each widget was set to by its label, by the widget's id. */
class WidgetPeriods(private val saved: SharedPreferences) {
    /** Null until its label is tapped. */
    fun of(id: Int): Period? = Period.of(saved.all["$id"])

    fun choose(id: Int, period: Period) = saved.edit().putString("$id", period.key).apply()

    fun forget(ids: IntArray) {
        val edit = saved.edit()
        for (id in ids) edit.remove("$id")
        edit.apply()
    }

    /**
     * The widgets [old] are [new] now, each in its place. An id may be in
     * both: all is read before anything is written, and written at once.
     */
    fun move(old: IntArray, new: IntArray) {
        val moved = old.zip(new).map { (from, to) -> to to of(from) }
        val edit = saved.edit()
        for (id in old + new) edit.remove("$id")
        for ((id, period) in moved) if (period != null) edit.putString("$id", period.key)
        edit.apply()
    }
}
