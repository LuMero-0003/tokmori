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
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

/**
 * The 4x2 widget. Shows the model that the app or its background job left
 * (lib/mobile/phone_widget.dart) as it is to be read now, as long as it is
 * of the present link; starts no Flutter engine and asks the network nothing.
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
        // Not getString: it throws for a value of another type.
        val app = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        val content = WidgetContent.of(app.all[LINK_KEY], widgetData.all["model"], ::parse)
        if (content == WidgetContent.Unavailable) Log.w("tokenmori", "widget: unreadable model")
        val chosen = chosen(context).all
        for (id in appWidgetIds) {
            val widget = Widget(id, Period.of(chosen["$id"]), appWidgetManager.getAppWidgetOptions(id))
            appWidgetManager.updateAppWidget(id, build(context, content, now, widget))
        }
        drawAgainLater(context)
    }

    private fun parse(json: String): Map<*, *>? = try {
        plain(JSONObject(json)) as Map<*, *>
    } catch (_: JSONException) {
        null
    }

    private fun plain(json: Any?): Any? = when (json) {
        is JSONObject -> json.keys().asSequence().associateWith { plain(json.get(it)) }
        is JSONArray -> List(json.length()) { plain(json.get(it)) }
        else -> json
    }

    /** Its label was tapped: the other period, for this widget alone. */
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != ACTION_OTHER_PERIOD) return super.onReceive(context, intent)
        val period = Period.of(intent.getStringExtra(EXTRA_PERIOD)) ?: return
        val id = intent.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, 0)
        val manager = AppWidgetManager.getInstance(context)
        // Not one taken off the home screen meanwhile.
        if (id !in manager.getAppWidgetIds(ComponentName(context, javaClass))) return
        chosen(context).edit().putString("$id", period.key).apply()
        onUpdate(context, manager, intArrayOf(id))
    }

    override fun onDeleted(context: Context, appWidgetIds: IntArray) {
        super.onDeleted(context, appWidgetIds)
        val edit = chosen(context).edit()
        for (id in appWidgetIds) edit.remove("$id")
        edit.apply()
    }

    /** The period each widget was set to by its label, by the widget's id. */
    private fun chosen(context: Context) =
        context.getSharedPreferences("widget_periods", Context.MODE_PRIVATE)

    private fun otherPeriod(context: Context, id: Int, period: Period): PendingIntent {
        val intent = Intent(context, javaClass)
            .setAction(ACTION_OTHER_PERIOD)
            .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)
            .putExtra(EXTRA_PERIOD, period.key)
        return PendingIntent.getBroadcast(
            context,
            id,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    /** [chosen]: null until its label is tapped. */
    private class Widget(val id: Int, val chosen: Period?, val options: Bundle)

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
        content: WidgetContent,
        now: Long,
        widget: Widget,
    ): RemoteViews {
        val options = widget.options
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
            build(context, content, now, widget, landscape),
            build(context, content, now, widget, portrait),
        )
    }

    private fun build(
        context: Context,
        content: WidgetContent,
        now: Long,
        widget: Widget,
        size: Size,
    ): RemoteViews {
        val density = context.resources.displayMetrics.density
        val views = RemoteViews(context.packageName, R.layout.usage_widget)
        views.setOnClickPendingIntent(
            R.id.widget,
            HomeWidgetLaunchIntent.getActivity(context, MainActivity::class.java),
        )
        if (content !is WidgetContent.Values) {
            val message = when (content) {
                is WidgetContent.Message -> content
                WidgetContent.Unavailable -> WidgetContent.Message(
                    context.getString(R.string.widget_unavailable),
                    context.getString(R.string.widget_unavailable_detail),
                )
                else -> WidgetContent.Message(
                    context.getString(R.string.widget_not_linked),
                    context.getString(R.string.widget_not_linked_detail),
                )
            }
            views.setViewVisibility(R.id.values, View.GONE)
            views.setViewVisibility(R.id.period_row, View.GONE)
            views.setViewVisibility(R.id.message, View.VISIBLE)
            views.setTextViewText(R.id.message_title, message.title)
            views.setTextViewText(R.id.message_detail, message.detail)
            val scale = WidgetRules.messageMoriScale(size.height, density)
            views.setViewVisibility(R.id.message_mori, if (scale > 0) View.VISIBLE else View.GONE)
            if (scale > 0) {
                val mori = mori(context, WidgetRules.Mood.CALM, scale, old = false)
                views.setImageViewBitmap(R.id.message_mori, mori)
            }
            return views
        }

        val period = widget.chosen ?: content.first
        val view = content.view(period)
        views.setViewVisibility(R.id.values, View.VISIBLE)
        views.setViewVisibility(R.id.period_row, View.VISIBLE)
        views.setViewVisibility(R.id.message, View.GONE)
        val uploadedAt = content.uploadedAt
        val old = WidgetRules.isOld(uploadedAt, now)
        views.setTextViewText(R.id.period, view.label)
        val updated = WidgetRules.updated(uploadedAt, now)
        views.setTextViewText(R.id.updated, WidgetRules.updatedFor(size.width, updated))
        views.setTextViewText(R.id.reset, WidgetRules.nextText(view.resets, now))

        val rings = view.rings
        val scale = WidgetRules.moriScale(size.width, size.height, rings.size, density)
        val mood = WidgetRules.mood(view.limits, uploadedAt, now)
        views.setImageViewBitmap(R.id.mori, mori(context, mood, scale, old))
        val moriDp = WidgetRules.MORI_ART * scale / density
        views.setViewPadding(
            R.id.period_row,
            ((WidgetRules.PADDING_X_DP + moriDp) * density).toInt(),
            (WidgetRules.periodTouchTop(moriDp) * density).toInt(),
            0,
            0,
        )
        views.setTextViewText(R.id.period_touch, view.label)
        views.setContentDescription(
            R.id.period_touch,
            "${view.label}, 누르면 ${content.view(period.other).label} 보기",
        )
        views.setOnClickPendingIntent(R.id.period_touch, otherPeriod(context, widget.id, period.other))
        for ((i, slot) in SLOTS.withIndex()) {
            if (i >= rings.size) {
                views.setViewVisibility(slot.root, View.GONE)
                continue
            }
            val ring = rings[i]
            val passed = ring.resetAt != null && WidgetRules.passed(ring.resetAt, now)
            val waits = if (passed) " · ${WidgetRules.RESET_PASSED}" else ""
            views.setViewVisibility(slot.root, View.VISIBLE)
            views.setTextViewText(slot.label, ring.name)
            views.setContentDescription(
                slot.root,
                "${ring.name} ${ring.text ?: "값 없음"}$waits",
            )
            views.setImageViewBitmap(slot.day, draw(context, ring, DAY, old, passed))
            views.setImageViewBitmap(slot.night, draw(context, ring, NIGHT, old, passed))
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

    /**
     * Dim when [old] or when its reset has passed ([waits]), which it also
     * says below the number: beside the name there is no room for it.
     */
    private fun draw(
        context: Context,
        ring: WidgetContent.Ring,
        colors: Colors,
        old: Boolean,
        waits: Boolean,
    ): Bitmap {
        val size = (RING_DP * context.resources.displayMetrics.density).toInt()
        val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        if (old || waits) canvas.saveLayerAlpha(null, OLD_ALPHA)
        val stroke = size * RING_SHARE * 0.1f
        val edge = (size * (1 - RING_SHARE) + stroke) / 2
        val box = RectF(edge, edge, size - edge, size - edge)
        val arc = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeWidth = stroke
            strokeCap = Paint.Cap.ROUND
        }
        if (ring.text == null) {
            // No value: dashes, never an empty 0 % ring.
            val step = (Math.PI * box.width() / 12).toFloat()
            arc.color = colors.muted
            arc.strokeWidth = stroke / 3
            arc.pathEffect = DashPathEffect(floatArrayOf(step * 0.5f, step * 0.5f), 0f)
            canvas.drawOval(box, arc)
        } else {
            arc.color = colors.track
            canvas.drawOval(box, arc)
            if (ring.share > 0) {
                arc.color = when (ring.level) {
                    "low" -> GREEN
                    "mid" -> YELLOW
                    "high" -> RED
                    else -> STALE
                }
                canvas.drawArc(box, -90f, (ring.share * 3.6).toFloat(), false, arc)
            }
        }
        val number = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = if (ring.text == null || ring.level == "stale") colors.muted else colors.text
            typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
            textAlign = Paint.Align.CENTER
            textSize = size * 0.25f
        }
        val middle = (size - number.ascent() - number.descent()) / 2
        val up = if (waits) size * 0.05f else 0f
        canvas.drawText(ring.text ?: "—", size / 2f, middle - up, number)
        if (waits) {
            number.color = colors.muted
            number.textSize = size * 0.14f
            canvas.drawText(WidgetRules.RESET_PASSED_SHORT, size / 2f, size * 0.7f, number)
        }
        if (old || waits) canvas.restore()
        return bitmap
    }

    private companion object {
        /** `phoneLinkKey` in phone_sync.dart, as shared_preferences names it. */
        const val LINK_KEY = "flutter.phone.link"
        const val ACTION_OTHER_PERIOD = "io.github.lumero.tokmori.OTHER_PERIOD"
        const val EXTRA_PERIOD = "period"
        const val REDRAW_MS = 5 * 60_000L
        const val RING_DP = 72

        /** How much of its place a ring takes. */
        const val RING_SHARE = 0.9f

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
