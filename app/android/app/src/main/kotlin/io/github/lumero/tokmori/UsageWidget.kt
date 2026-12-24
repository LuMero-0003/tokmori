package io.github.lumero.tokmori

import android.app.AlarmManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.DashPathEffect
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Typeface
import android.os.Bundle
import android.os.SystemClock
import android.util.Log
import android.util.Size
import android.view.View
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetLaunchIntent
import es.antonborri.home_widget.HomeWidgetProvider
import org.json.JSONException
import org.json.JSONObject

/**
 * The 4x2 widget. Shows the model that the app or its background job left
 * (lib/mobile/phone_widget.dart) as it is to be read now; starts no Flutter
 * engine and asks the network nothing.
 */
class UsageWidget : HomeWidgetProvider() {
    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
        widgetData: SharedPreferences,
    ) {
        if (appWidgetIds.isEmpty()) return
        val now = System.currentTimeMillis()
        val saved = widgetData.getString("model", null)
        for (id in appWidgetIds) {
            val options = appWidgetManager.getAppWidgetOptions(id)
            val views = try {
                build(context, saved?.let(::JSONObject), now, options)
            } catch (e: JSONException) {
                Log.w("tokenmori", "widget: unreadable model")
                build(context, null, now, options)
            }
            appWidgetManager.updateAppWidget(id, views)
        }
        drawAgainLater(context)
    }

    /** Resized: another size of Mori may fit. */
    override fun onAppWidgetOptionsChanged(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetId: Int,
        newOptions: Bundle,
    ) {
        super.onAppWidgetOptionsChanged(context, appWidgetManager, appWidgetId, newOptions)
        onUpdate(context, appWidgetManager, intArrayOf(appWidgetId))
    }

    override fun onDisabled(context: Context) {
        super.onDisabled(context)
        context.getSystemService(AlarmManager::class.java).cancel(redraw(context))
    }

    /**
     * "3분 전" goes stale by itself. Not exact and never wakes the phone:
     * nobody looks at a dark screen.
     */
    private fun drawAgainLater(context: Context) {
        context.getSystemService(AlarmManager::class.java).set(
            AlarmManager.ELAPSED_REALTIME,
            SystemClock.elapsedRealtime() + REDRAW_MS,
            redraw(context),
        )
    }

    private fun redraw(context: Context): PendingIntent {
        val ids = AppWidgetManager.getInstance(context)
            .getAppWidgetIds(ComponentName(context, UsageWidget::class.java))
        val intent = Intent(context, UsageWidget::class.java)
            .setAction(AppWidgetManager.ACTION_APPWIDGET_UPDATE)
            .putExtra(AppWidgetManager.EXTRA_APPWIDGET_IDS, ids)
        return PendingIntent.getBroadcast(
            context,
            0,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    /** One for the phone held either way, as the widget's size differs. */
    private fun build(
        context: Context,
        model: JSONObject?,
        now: Long,
        options: Bundle,
    ): RemoteViews {
        fun size(width: String, height: String) = Size(
            options.getInt(width).takeIf { it > 0 } ?: SMALLEST.width,
            options.getInt(height).takeIf { it > 0 } ?: SMALLEST.height,
        )
        val landscape = size(
            AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH,
            AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT,
        )
        val portrait = size(
            AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH,
            AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT,
        )
        return RemoteViews(
            build(context, model, now, landscape),
            build(context, model, now, portrait),
        )
    }

    private fun build(context: Context, model: JSONObject?, now: Long, size: Size): RemoteViews {
        val density = context.resources.displayMetrics.density
        val views = RemoteViews(context.packageName, R.layout.usage_widget)
        views.setOnClickPendingIntent(
            R.id.widget,
            HomeWidgetLaunchIntent.getActivity(context, MainActivity::class.java),
        )
        val message = model?.optJSONObject("message")
        if (model == null || message != null) {
            views.setViewVisibility(R.id.values, View.GONE)
            views.setViewVisibility(R.id.message, View.VISIBLE)
            views.setTextViewText(
                R.id.message_title,
                message?.getString("title") ?: context.getString(R.string.widget_not_linked),
            )
            views.setTextViewText(
                R.id.message_detail,
                message?.getString("detail") ?: context.getString(R.string.widget_not_linked_detail),
            )
            val scale = WidgetRules.messageMoriScale(size.height, density)
            views.setViewVisibility(R.id.message_mori, if (scale > 0) View.VISIBLE else View.GONE)
            if (scale > 0) {
                val mori = mori(context, WidgetRules.Mood.CALM, scale, old = false)
                views.setImageViewBitmap(R.id.message_mori, mori)
            }
            return views
        }

        views.setViewVisibility(R.id.values, View.VISIBLE)
        views.setViewVisibility(R.id.message, View.GONE)
        val uploadedAt = model.getLong("uploadedAt")
        val old = WidgetRules.isOld(uploadedAt, now)
        views.setTextViewText(R.id.period, model.getString("period"))
        views.setTextViewText(R.id.updated, WidgetRules.updated(uploadedAt, now))
        val resets = model.getJSONArray("resets").let { a ->
            List(a.length()) {
                val r = a.getJSONObject(it)
                WidgetRules.Reset(r.getString("name"), r.getLong("at"), r.getDouble("used"))
            }
        }
        views.setTextViewText(R.id.reset, WidgetRules.nextText(resets, now))

        val rings = model.getJSONArray("rings")
        val limits = model.getJSONArray("mood").let { a ->
            List(a.length()) {
                val l = a.getJSONObject(it)
                WidgetRules.Limit(
                    l.getDouble("used"),
                    if (l.has("resetAt")) l.getLong("resetAt") else null,
                )
            }
        }
        val scale = WidgetRules.moriScale(size.width, size.height, rings.length(), density)
        val mood = WidgetRules.mood(limits, uploadedAt, now)
        views.setImageViewBitmap(R.id.mori, mori(context, mood, scale, old))
        for ((i, slot) in SLOTS.withIndex()) {
            if (i >= rings.length()) {
                views.setViewVisibility(slot.root, View.GONE)
                continue
            }
            val ring = rings.getJSONObject(i)
            val passed = ring.has("resetAt") && WidgetRules.passed(ring.getLong("resetAt"), now)
            val waits = if (passed) " · ${WidgetRules.RESET_PASSED}" else ""
            views.setViewVisibility(slot.root, View.VISIBLE)
            views.setTextViewText(slot.label, ring.getString("initial") + waits)
            views.setContentDescription(
                slot.root,
                "${ring.getString("name")} ${ring.optString("text", "값 없음")}$waits",
            )
            views.setImageViewBitmap(slot.day, draw(context, ring, DAY, old))
            views.setImageViewBitmap(slot.night, draw(context, ring, NIGHT, old))
        }
        return views
    }

    /**
     * The app's own sprite, [scale] pixels per art pixel: the files hold
     * each art pixel 8 x 8 times, and both steps take whole pixels only.
     */
    private fun mori(context: Context, mood: WidgetRules.Mood, scale: Int, old: Boolean): Bitmap {
        val art = context.assets.open("flutter_assets/assets/mori/${mood.file}").use {
            val eighth = BitmapFactory.Options().apply { inSampleSize = 8 }
            checkNotNull(BitmapFactory.decodeStream(it, null, eighth))
        }
        val size = WidgetRules.MORI_ART * scale
        val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        val paint = Paint().apply {
            isFilterBitmap = false
            if (old) alpha = OLD_ALPHA
        }
        Canvas(bitmap).drawBitmap(art, null, Rect(0, 0, size, size), paint)
        return bitmap
    }

    private class Slot(val root: Int, val day: Int, val night: Int, val label: Int)

    private class Colors(val text: Int, val muted: Int, val track: Int)

    private fun draw(context: Context, ring: JSONObject, colors: Colors, old: Boolean): Bitmap {
        val size = (RING_DP * context.resources.displayMetrics.density).toInt()
        val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        if (old) canvas.saveLayerAlpha(null, OLD_ALPHA)
        val stroke = size * 0.1f
        val box = RectF(stroke / 2, stroke / 2, size - stroke / 2, size - stroke / 2)
        val arc = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeWidth = stroke
            strokeCap = Paint.Cap.ROUND
        }
        val text = ring.optString("text", "")
        if (text.isEmpty()) {
            // No value: dashes, never an empty 0 % ring.
            val step = (Math.PI * box.width() / 12).toFloat()
            arc.color = colors.muted
            arc.strokeWidth = stroke / 3
            arc.pathEffect = DashPathEffect(floatArrayOf(step * 0.5f, step * 0.5f), 0f)
            canvas.drawOval(box, arc)
        } else {
            arc.color = colors.track
            canvas.drawOval(box, arc)
            val share = ring.getDouble("share")
            if (share > 0) {
                arc.color = when (ring.getString("level")) {
                    "low" -> GREEN
                    "mid" -> YELLOW
                    "high" -> RED
                    else -> STALE
                }
                canvas.drawArc(box, -90f, (share * 3.6).toFloat(), false, arc)
            }
        }
        val number = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = if (text.isEmpty() || ring.optString("level") == "stale") colors.muted else colors.text
            typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
            textAlign = Paint.Align.CENTER
            textSize = size * 0.25f
        }
        val middle = (size - number.ascent() - number.descent()) / 2
        canvas.drawText(text.ifEmpty { "—" }, size / 2f, middle, number)
        if (old) canvas.restore()
        return bitmap
    }

    private companion object {
        const val REDRAW_MS = 5 * 60_000L
        const val RING_DP = 72

        /** res/xml/usage_widget_info.xml; until the launcher tells more. */
        val SMALLEST = Size(250, 110)
        const val OLD_ALPHA = 153 // 0.6, as the cards in the app

        // lib/shared/theme.dart
        const val GREEN = 0xFF5BB974.toInt()
        const val YELLOW = 0xFFF2C94C.toInt()
        const val RED = 0xFFEB5757.toInt()
        const val STALE = 0xFFB8B0A8.toInt()
        val DAY = Colors(0xFF4A3728.toInt(), 0xFF776353.toInt(), 0xFFF2ECE5.toInt())
        val NIGHT = Colors(0xFFF5E9DC.toInt(), 0xFFCDBBAA.toInt(), 0xFF57483E.toInt())

        val SLOTS = listOf(
            Slot(R.id.ring1, R.id.ring1_day, R.id.ring1_night, R.id.ring1_label),
            Slot(R.id.ring2, R.id.ring2_day, R.id.ring2_night, R.id.ring2_label),
            Slot(R.id.ring3, R.id.ring3_day, R.id.ring3_night, R.id.ring3_label),
            Slot(R.id.ring4, R.id.ring4_day, R.id.ring4_night, R.id.ring4_label),
        )
    }
}
