package io.github.lumero.tokmori

import android.app.AlarmManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProviderInfo
import android.content.BroadcastReceiver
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
import android.util.TypedValue
import android.view.View
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetLaunchIntent
import es.antonborri.home_widget.HomeWidgetProvider
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

/**
 * The 4x2 widget, and most of the small one. Shows the model that the app or its background job left
 * (lib/mobile/phone_widget.dart) as it is to be read now, as long as it is
 * of the present link; starts no Flutter engine and asks the network nothing.
 */
open class UsageWidget : HomeWidgetProvider() {
    /** Rows instead of rings. */
    protected open val small = false

    /** Offered for the lock screen alone, whatever its host says. */
    protected open val lockOnly = false

    /** res/xml/usage_widget_info.xml; until the launcher tells more. */
    protected open val smallest get() = SMALLEST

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
        val hides = WidgetContent.hides(app.all[SETTINGS_KEY], ::parse)
        val periods = periods(context)
        for (id in appWidgetIds) {
            val widget = Widget(id, periods.of(id), appWidgetManager.getAppWidgetOptions(id), lockOnly)
            val shown = if (widget.lock) content.onLockScreen(hides) else content
            appWidgetManager.updateAppWidget(id, build(context, shown, now, widget))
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
        switchPeriod(context, intent)
    }

    /** By [otherPeriod]'s intent, if it is for a widget of this kind. */
    internal fun switchPeriod(context: Context, intent: Intent) {
        if (intent.action != ACTION_OTHER_PERIOD) return
        val period = Period.of(intent.getStringExtra(EXTRA_PERIOD)) ?: return
        val id = intent.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, 0)
        val manager = AppWidgetManager.getInstance(context)
        // Not one taken off the home screen meanwhile.
        if (id !in manager.getAppWidgetIds(ComponentName(context, javaClass))) return
        periods(context).choose(id, period)
        onUpdate(context, manager, intArrayOf(id))
    }

    override fun onDeleted(context: Context, appWidgetIds: IntArray) {
        super.onDeleted(context, appWidgetIds)
        periods(context).forget(appWidgetIds)
    }

    /** From a backup, under other ids; they are drawn next (onUpdate). */
    override fun onRestored(context: Context, oldWidgetIds: IntArray, newWidgetIds: IntArray) {
        super.onRestored(context, oldWidgetIds, newWidgetIds)
        periods(context).move(oldWidgetIds, newWidgetIds)
    }

    private fun periods(context: Context) =
        WidgetPeriods(context.getSharedPreferences("widget_periods", Context.MODE_PRIVATE))

    protected fun otherPeriod(
        context: Context,
        id: Int,
        period: Period,
        receiver: Class<out BroadcastReceiver> = javaClass,
    ): PendingIntent {
        val intent = Intent(context, receiver)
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
    protected class Widget(val id: Int, val chosen: Period?, val options: Bundle, lockOnly: Boolean) {
        /** On the lock screen, as far as its host tells. */
        val lock = lockOnly || options.getInt(AppWidgetManager.OPTION_APPWIDGET_HOST_CATEGORY) ==
            AppWidgetProviderInfo.WIDGET_CATEGORY_KEYGUARD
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
            .getAppWidgetIds(ComponentName(context, javaClass))
        val intent = Intent(context, javaClass)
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
            options.getInt(width).takeIf { it > 0 } ?: smallest.width,
            options.getInt(height).takeIf { it > 0 } ?: smallest.height,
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

    protected open fun build(
        context: Context,
        content: WidgetContent,
        now: Long,
        widget: Widget,
        size: Size,
    ): RemoteViews {
        val density = context.resources.displayMetrics.density
        val views = RemoteViews(
            context.packageName,
            when {
                widget.lock && small -> R.layout.usage_widget_small_lock
                widget.lock -> R.layout.usage_widget_lock
                small -> R.layout.usage_widget_small
                else -> R.layout.usage_widget
            },
        )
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
                WidgetContent.Hidden -> WidgetContent.Message(
                    context.getString(R.string.widget_hidden),
                    "",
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
            val (paddingX, paddingY) = padding()
            val title = message.title to sp(context, if (small) 14f else 16f)
            val detail = message.detail to sp(context, if (small) 12f else 13f)
            val left = WidgetText.message(
                size.width - 2f * paddingX,
                size.height - 2f * paddingY,
                title,
                detail,
                measure,
            )
            size(views, R.id.message_title, title.second * left)
            size(views, R.id.message_detail, detail.second * left)
            views.setViewVisibility(
                R.id.message_detail,
                if (message.detail.isEmpty()) View.GONE else View.VISIBLE,
            )
            // The room it needs is that of the usual font.
            val larger = context.resources.configuration.fontScale > 1.1f
            val scale = if (larger) 0 else WidgetRules.messageMoriScale(size.height, density, small)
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
        val scale = if (small) {
            rows(context, views, view, uploadedAt, now, size)
        } else {
            rings(context, views, view, uploadedAt, now, size)
        }
        val mood = WidgetRules.mood(view.limits, uploadedAt, now)
        views.setImageViewBitmap(R.id.mori, mori(context, mood, scale, old))
        val (paddingX, paddingY) = padding()
        val moriDp = WidgetRules.MORI_ART * scale / density
        views.setViewPadding(
            R.id.period_row,
            ((paddingX + moriDp) * density).toInt(),
            (WidgetRules.periodTouchTop(moriDp, paddingY) * density).toInt(),
            0,
            0,
        )
        views.setTextViewText(R.id.period_touch, view.label)
        views.setContentDescription(
            R.id.period_touch,
            "${view.label}, 누르면 ${content.view(period.other).label} 보기",
        )
        views.setOnClickPendingIntent(R.id.period_touch, otherPeriod(context, widget.id, period.other))
        return views
    }

    /** The 4x2 widget's rings and texts. Returns Mori's scale. */
    private fun rings(
        context: Context,
        views: RemoteViews,
        view: WidgetContent.View,
        uploadedAt: Long,
        now: Long,
        size: Size,
    ): Int {
        val old = WidgetRules.isOld(uploadedAt, now)
        val rings = view.rings
        val density = context.resources.displayMetrics.density
        val scale = WidgetRules.moriScale(size.width, size.height, rings.size, density)
        val mori = WidgetRules.MORI_ART * scale / density
        val reset = WidgetRules.nextText(view.resets, now)
        val header = WidgetText.header(
            size.width - 2f * WidgetRules.PADDING_X_DP,
            mori,
            maxOf(mori, WidgetRules.HEADER_MIN_DP),
            sp(context, 12f),
            12f,
            view.label,
            reset,
            WidgetRules.updated(uploadedAt, now),
            measure,
        )
        views.setTextViewText(R.id.updated, header.updated)
        views.setTextViewText(R.id.reset, reset)
        for (id in listOf(R.id.period, R.id.period_touch, R.id.updated, R.id.reset)) size(views, id, header.size)
        val place = (size.width - 2f * WidgetRules.PADDING_X_DP) / rings.size.coerceIn(1, SLOTS.size) -
            WidgetRules.RING_GAP_DP
        for ((i, slot) in SLOTS.withIndex()) {
            if (i >= rings.size) {
                views.setViewVisibility(slot.root, View.GONE)
                continue
            }
            val ring = rings[i]
            val passed = ring.resetAt != null && WidgetRules.passed(ring.resetAt, now)
            views.setViewVisibility(slot.root, View.VISIBLE)
            views.setTextViewText(slot.label, ring.name)
            size(
                views,
                slot.label,
                WidgetText.line(ring.name, place, WidgetRules.LABEL_DP - 2f, sp(context, 12f), measure),
            )
            views.setContentDescription(slot.root, spoken(ring, passed))
            views.setImageViewBitmap(slot.day, draw(context, ring, DAY, old, passed))
            views.setImageViewBitmap(slot.night, draw(context, ring, NIGHT, old, passed))
        }
        return scale
    }

    /** The 2x2 widget's rows and the lines below them. Returns Mori's scale. */
    private fun rows(
        context: Context,
        views: RemoteViews,
        view: WidgetContent.View,
        uploadedAt: Long,
        now: Long,
        size: Size,
    ): Int {
        val old = WidgetRules.isOld(uploadedAt, now)
        val density = context.resources.displayMetrics.density
        val fits = WidgetRules.small(size.width, size.height, view.rings.size, density)
        val rings = view.fullest(fits.rows)
        val waits = rings.map { it.resetAt != null && WidgetRules.passed(it.resetAt, now) }
        // The number is of before the reset: what counts is that it waits.
        val values = rings.mapIndexed { i, r -> if (waits[i]) WidgetRules.RESET_PASSED_SHORT else r.text ?: "—" }
        val width = size.width - 2f * WidgetRules.SMALL_PADDING_X_DP
        val mori = WidgetRules.MORI_ART * fits.moriScale / density
        val header = maxOf(mori, WidgetRules.HEADER_MIN_DP)
        val label = WidgetText.period(view.label, width, mori, header, sp(context, 12f), measure)
        size(views, R.id.period, label)
        size(views, R.id.period_touch, label)
        val look = WidgetText.rows(width, fits.rowDp - 2, sp(context, 13f), rings.map { it.name }, values, measure)
        for ((i, row) in ROWS.withIndex()) {
            if (i >= rings.size) {
                views.setViewVisibility(row.root, View.GONE)
                continue
            }
            val ring = rings[i]
            val passed = waits[i]
            views.setViewVisibility(row.root, View.VISIBLE)
            views.setViewVisibility(row.ring, if (look.ring) View.VISIBLE else View.GONE)
            for (id in listOf(row.name, row.value, row.mutedValue)) size(views, id, look.size)
            views.setContentDescription(row.root, spoken(ring, passed))
            views.setTextViewText(row.name, ring.name)
            val value = values[i]
            val muted = old || passed || ring.text == null || ring.level == "stale"
            views.setTextViewText(row.value, value)
            views.setTextViewText(row.mutedValue, value)
            views.setViewVisibility(row.value, if (muted) View.GONE else View.VISIBLE)
            views.setViewVisibility(row.mutedValue, if (muted) View.VISIBLE else View.GONE)
            views.setImageViewBitmap(row.day, draw(context, ring, DAY, old, passed, mini = true))
            views.setImageViewBitmap(row.night, draw(context, ring, NIGHT, old, passed, mini = true))
        }
        val updated = WidgetRules.updated(uploadedAt, now)
        val reset = WidgetRules.nextText(view.resets, now)
        val both = fits.lines == 2 && reset.isNotEmpty()
        // Room for one: that the values are old says more than their reset.
        val showReset = reset.isNotEmpty() && (both || !old)
        views.setTextViewText(R.id.reset, reset)
        views.setTextViewText(R.id.updated, updated)
        for ((id, text) in listOf(R.id.reset to reset, R.id.updated to updated)) {
            size(views, id, WidgetText.line(text, width, WidgetRules.LINE_DP.toFloat(), sp(context, 11f), measure))
        }
        views.setViewVisibility(R.id.reset, if (showReset) View.VISIBLE else View.GONE)
        views.setViewVisibility(R.id.updated, if (both || !showReset) View.VISIBLE else View.GONE)
        return fits.moriScale
    }

    private fun padding() = if (small) {
        WidgetRules.SMALL_PADDING_X_DP to WidgetRules.SMALL_PADDING_Y_DP
    } else {
        WidgetRules.PADDING_X_DP to WidgetRules.PADDING_Y_DP
    }

    /** [size] as the phone's font scale has it, in dp. */
    private fun sp(context: Context, size: Float): Float {
        val metrics = context.resources.displayMetrics
        return TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, size, metrics) / metrics.density
    }

    private fun size(views: RemoteViews, id: Int, dp: Float) =
        views.setTextViewTextSize(id, TypedValue.COMPLEX_UNIT_DIP, dp)

    /** With a little to spare: the launcher rounds. */
    protected val measure: Measure = { text, size ->
        val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            typeface = Typeface.DEFAULT_BOLD
            textSize = 100f
        }
        paint.measureText(text) / 100 * size * 1.03f
    }

    protected fun spoken(ring: WidgetContent.Ring, passed: Boolean) =
        "${ring.name} ${ring.text ?: "값 없음"}" + if (passed) " · ${WidgetRules.RESET_PASSED}" else ""

    /**
     * The app's own sprite, [scale] pixels per art pixel: the files hold
     * each art pixel 8 x 8 times, and both steps take whole pixels only.
     */
    protected fun mori(context: Context, mood: WidgetRules.Mood, scale: Int, old: Boolean): Bitmap {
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

    private class Row(
        val root: Int,
        val ring: Int,
        val day: Int,
        val night: Int,
        val name: Int,
        val value: Int,
        val mutedValue: Int,
    )

    /** [one]: for all of it, whatever the level. */
    protected class Colors(val text: Int, val muted: Int, val track: Int, val one: Int? = null)

    /**
     * Dim when [old] or when its reset has passed ([waits]), which it also
     * says below the number: beside the name there is no room for it.
     * [mini]: for a row, without any text.
     */
    private fun draw(
        context: Context,
        ring: WidgetContent.Ring,
        colors: Colors,
        old: Boolean,
        waits: Boolean,
        mini: Boolean = false,
    ): Bitmap {
        val size = ((if (mini) MINI_RING_DP else RING_DP) * context.resources.displayMetrics.density).toInt()
        val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        if (old || waits) canvas.saveLayerAlpha(null, OLD_ALPHA)
        val outer = if (mini) size.toFloat() else size * RING_SHARE
        val stroke = outer * if (mini) 0.17f else 0.1f
        val edge = (size - outer + stroke) / 2
        arcs(canvas, RectF(edge, edge, size - edge, size - edge), stroke, ring, colors)
        if (!mini) number(canvas, ring, colors, size, waits)
        if (old || waits) canvas.restore()
        return bitmap
    }

    protected fun arcs(canvas: Canvas, box: RectF, stroke: Float, ring: WidgetContent.Ring, colors: Colors) {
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
                arc.color = colors.one ?: when (ring.level) {
                    "low" -> GREEN
                    "mid" -> YELLOW
                    "high" -> RED
                    else -> STALE
                }
                canvas.drawArc(box, -90f, (ring.share * 3.6).toFloat(), false, arc)
            }
        }
    }

    private fun number(
        canvas: Canvas,
        ring: WidgetContent.Ring,
        colors: Colors,
        size: Int,
        waits: Boolean,
    ) {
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
    }

    protected companion object {
        /** `phoneLinkKey` in phone_sync.dart, as shared_preferences names it. */
        const val LINK_KEY = "flutter.phone.link"

        /** `phoneSettingsKey` in phone_state.dart. */
        const val SETTINGS_KEY = "flutter.phone.settings"
        const val ACTION_OTHER_PERIOD = "io.github.lumero.tokmori.OTHER_PERIOD"
        const val EXTRA_PERIOD = "period"
        const val REDRAW_MS = 5 * 60_000L
        const val RING_DP = 72

        const val MINI_RING_DP = 28

        /** How much of its place a ring takes. */
        const val RING_SHARE = 0.9f

        val SMALLEST = Size(250, 110)
        const val OLD_ALPHA = 153 // 0.6, as the cards in the app

        // lib/shared/theme.dart
        const val GREEN = 0xFF5BB974.toInt()
        const val YELLOW = 0xFFF2C94C.toInt()
        const val RED = 0xFFEB5757.toInt()
        const val STALE = 0xFFB8B0A8.toInt()
        val DAY = Colors(0xFF4A3728.toInt(), 0xFF776353.toInt(), 0xFFF2ECE5.toInt())
        val NIGHT = Colors(0xFFF5E9DC.toInt(), 0xFFCDBBAA.toInt(), 0xFF57483E.toInt())

        private val SLOTS = listOf(
            Slot(R.id.ring1, R.id.ring1_day, R.id.ring1_night, R.id.ring1_label),
            Slot(R.id.ring2, R.id.ring2_day, R.id.ring2_night, R.id.ring2_label),
            Slot(R.id.ring3, R.id.ring3_day, R.id.ring3_night, R.id.ring3_label),
            Slot(R.id.ring4, R.id.ring4_day, R.id.ring4_night, R.id.ring4_label),
        )
        private val ROWS = listOf(
            Row(R.id.row1, R.id.row1_ring, R.id.row1_day, R.id.row1_night, R.id.row1_name, R.id.row1_value, R.id.row1_muted),
            Row(R.id.row2, R.id.row2_ring, R.id.row2_day, R.id.row2_night, R.id.row2_name, R.id.row2_value, R.id.row2_muted),
            Row(R.id.row3, R.id.row3_ring, R.id.row3_day, R.id.row3_night, R.id.row3_name, R.id.row3_value, R.id.row3_muted),
        )
    }
}

/** The 2x2 widget: a row for each service, up to three. */
class SmallUsageWidget : UsageWidget() {
    override val small = true
    override val smallest get() = Size(110, 110)
}
