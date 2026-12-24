package io.github.lumero.tokmori

import android.content.SharedPreferences
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class WidgetPeriodsTest {
    /** Applies an edit as Android does: what was said last about a key. */
    private class Prefs(val values: MutableMap<String, Any?> = mutableMapOf()) : SharedPreferences {
        var edits = 0
        override fun getAll() = values.toMutableMap()
        override fun edit() = object : SharedPreferences.Editor {
            private val changes = mutableMapOf<String, Any?>()
            override fun putString(key: String, value: String?) = apply { changes[key] = value }
            override fun remove(key: String) = apply { changes[key] = null }
            override fun apply() {
                edits++
                for ((k, v) in changes) if (v == null) values.remove(k) else values[k] = v
            }
            override fun commit() = error("")
            override fun clear() = error("")
            override fun putStringSet(key: String, value: MutableSet<String>?) = error("")
            override fun putInt(key: String, value: Int) = error("")
            override fun putLong(key: String, value: Long) = error("")
            override fun putFloat(key: String, value: Float) = error("")
            override fun putBoolean(key: String, value: Boolean) = error("")
        }
        override fun getString(key: String, default: String?) = error("")
        override fun getStringSet(key: String, default: MutableSet<String>?) = error("")
        override fun getInt(key: String, default: Int) = error("")
        override fun getLong(key: String, default: Long) = error("")
        override fun getFloat(key: String, default: Float) = error("")
        override fun getBoolean(key: String, default: Boolean) = error("")
        override fun contains(key: String) = error("")
        override fun registerOnSharedPreferenceChangeListener(l: SharedPreferences.OnSharedPreferenceChangeListener) = error("")
        override fun unregisterOnSharedPreferenceChangeListener(l: SharedPreferences.OnSharedPreferenceChangeListener) = error("")
    }

    @Test
    fun eachWidgetHasItsOwn() {
        val prefs = Prefs(mutableMapOf("9" to 5))
        val periods = WidgetPeriods(prefs)
        periods.choose(1, Period.WEEKLY)
        periods.choose(2, Period.FIVE_HOUR)
        assertEquals(Period.WEEKLY, periods.of(1))
        assertEquals(Period.FIVE_HOUR, periods.of(2))
        assertNull(periods.of(3))
        assertNull(periods.of(9))
        periods.forget(intArrayOf(1, 3))
        assertNull(periods.of(1))
        assertEquals(Period.FIVE_HOUR, periods.of(2))
    }

    /** Review 0.4.1 #7. */
    @Test
    fun restoredUnderOtherIds() {
        val prefs = Prefs(mutableMapOf("1" to "weekly", "2" to "fiveHour", "5" to "weekly", "8" to "weekly"))
        // 1 -> 2, 2 -> 3, 4 (never tapped) -> 5; 8 stays.
        WidgetPeriods(prefs).move(intArrayOf(1, 2, 4), intArrayOf(2, 3, 5))
        assertEquals(mapOf("2" to "weekly", "3" to "fiveHour", "8" to "weekly"), prefs.values.toMap())
        assertEquals(1, prefs.edits)
        WidgetPeriods(prefs).move(intArrayOf(2, 3), intArrayOf(3, 2))
        assertEquals(mapOf("3" to "weekly", "2" to "fiveHour", "8" to "weekly"), prefs.values.toMap())
    }
}
