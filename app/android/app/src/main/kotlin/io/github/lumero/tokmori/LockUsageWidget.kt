package io.github.lumero.tokmori

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Typeface
import android.text.Layout
import android.text.StaticLayout
import android.text.TextPaint
import android.util.Size
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetLaunchIntent
import kotlin.math.ceil

/**
 * The pill under the clock of One UI's lock screen: a ring for each service,
 * up to three. Only for hosts that know Samsung's attributes
 * (res/values/samsung_widget_attrs.xml). One picture: white on a dark plate of
 * its own, for bright wallpapers. Should the lock screen tint it, the plate is
 * a faint wash of the same colour.
 */
open class LockUsageWidget : UsageWidget() {
    override val lockOnly = true
    override val smallest get() = Size(124, 56)

    /** How many services there is room for. */
    protected open val count = 3

    /** Open to other apps (the manifest): no period is taken from a broadcast. */
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == ACTION_OTHER_PERIOD) return
        super.onReceive(context, intent)
    }

    override fun build(
        context: Context,
        content: WidgetContent,
        now: Long,
        widget: Widget,
        size: Size,
    ): RemoteViews {
        val views = RemoteViews(context.packageName, R.layout.lock_widget)
        views.setOnClickPendingIntent(
            R.id.widget,
            HomeWidgetLaunchIntent.getActivity(context, MainActivity::class.java),
        )
        // The lock screen asks for one colour; it says so if not.
        val colors = if (widget.options.getInt("semWidgetStyle") == COLORFUL) NIGHT else WHITE
        val density = context.resources.displayMetrics.density
        // Pictures go through a limited pipe, whatever the host says.
        val width = size.width.coerceIn(40, 400)
        val height = size.height.coerceIn(40, 200)
        val picture = Bitmap.createBitmap(
            (width * density).toInt(),
            (height * density).toInt(),
            Bitmap.Config.ARGB_8888,
        )
        val canvas = Canvas(picture)
        canvas.scale(density, density)
        val corner = LockRules.corner(width.toFloat(), height.toFloat())
        canvas.drawRoundRect(
            RectF(0f, 0f, width.toFloat(), height.toFloat()), corner, corner,
            Paint(Paint.ANTI_ALIAS_FLAG).apply { color = PLATE },
        )
        val view = (content as? WidgetContent.Values)?.view(null)
        val shown = view?.let { LockRules.shown(it, count, now) }.orEmpty()
        val said = if (view == null || shown.isEmpty()) {
            message(context, canvas, content, width.toFloat(), height.toFloat(), colors)
        } else {
            val old = WidgetRules.isOld(content.uploadedAt, now)
            rings(canvas, shown, old, width.toFloat(), height.toFloat(), colors)
            "${view.label}, " + shown.joinToString { spoken(it.ring, it.waits) }
        }
        views.setImageViewBitmap(R.id.picture, picture)
        views.setContentDescription(R.id.widget, said)
        return views
    }

    private fun rings(
        canvas: Canvas,
        shown: List<LockRules.Shown>,
        old: Boolean,
        width: Float,
        height: Float,
        colors: Colors,
    ) {
        val names = shown.map { it.ring.short }.takeIf { count > 1 }
        val look = LockRules.look(width, height, shown.map { it.text }, names, measure)
        val text = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            typeface = Typeface.DEFAULT_BOLD
            textAlign = Paint.Align.CENTER
        }
        val top = (height - look.ring - look.name * LockRules.LINE) / 2
        for ((i, one) in shown.withIndex()) {
            val middle = LockRules.padding(shown.size) + look.place * (i + 0.5f)
            if (old || one.waits) canvas.saveLayerAlpha(null, DIMMED)
            val half = (look.ring - look.stroke) / 2
            val center = top + look.ring / 2
            arcs(canvas, RectF(middle - half, center - half, middle + half, center + half), look.stroke, one.ring, colors)
            text.color = if (one.ring.text == null || one.ring.level == "stale") colors.muted else colors.text
            text.textSize = look.text
            canvas.drawText(one.text, middle, center - (text.ascent() + text.descent()) / 2, text)
            if (look.name > 0) {
                text.color = colors.text
                text.textSize = look.name
                canvas.drawText(one.ring.short, middle, top + look.ring - text.ascent() + 1, text)
            }
            if (old || one.waits) canvas.restore()
        }
    }

    /** Mori alone where the values are hidden or there is no room, else beside what is wrong. */
    private fun message(
        context: Context,
        canvas: Canvas,
        content: WidgetContent,
        width: Float,
        height: Float,
        colors: Colors,
    ): String {
        val said = when (content) {
            is WidgetContent.Message -> content.title
            WidgetContent.Unlinked -> context.getString(R.string.widget_not_linked)
            WidgetContent.Hidden -> context.getString(R.string.widget_hidden)
            else -> context.getString(R.string.widget_unavailable)
        }
        val alone = count == 1 || content == WidgetContent.Hidden
        val density = context.resources.displayMetrics.density
        val scale = ((if (alone) height * 0.8f else 37f) * density / WidgetRules.MORI_ART).toInt().coerceAtLeast(1)
        val art = mori(context, WidgetRules.Mood.CALM, scale, old = false)
        val mori = if (colors.one == null) art else light(art)
        val moriDp = mori.width / density
        val left = if (alone) (width - moriDp) / 2 else EDGE
        // Whole pixels only: this is pixel art.
        canvas.save()
        canvas.scale(1 / density, 1 / density)
        canvas.drawBitmap(
            mori,
            ceil(left * density),
            ceil((height - moriDp) / 2 * density),
            null,
        )
        canvas.restore()
        if (alone) return said
        val start = left + moriDp + 4
        val room = width - start - EDGE
        val part = WidgetText.message(room, height - 2 * EDGE, said to 16f, "" to 1f, measure)
        val paint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
            color = colors.text
            typeface = Typeface.DEFAULT_BOLD
            textSize = 16f * part
        }
        val lines = StaticLayout.Builder.obtain(said, 0, said.length, paint, room.toInt())
            .setAlignment(Layout.Alignment.ALIGN_NORMAL)
            .setIncludePad(false)
            .build()
        canvas.save()
        canvas.translate(start, (height - lines.height) / 2)
        lines.draw(canvas)
        canvas.restore()
        return said
    }

    /** In white, the lighter the denser: a tint leaves the face to be seen. */
    private fun light(art: Bitmap): Bitmap {
        val pixels = IntArray(art.width * art.height)
        art.getPixels(pixels, 0, art.width, 0, 0, art.width, art.height)
        for ((i, c) in pixels.withIndex()) {
            val luma = (0.3f * Color.red(c) + 0.59f * Color.green(c) + 0.11f * Color.blue(c)) / 255
            pixels[i] = Color.argb((Color.alpha(c) * luma * luma).toInt(), 255, 255, 255)
        }
        return Bitmap.createBitmap(pixels, art.width, art.height, Bitmap.Config.ARGB_8888)
    }

    private companion object {
        /** `widgetStyle` in samsung_widget_attrs.xml. */
        const val COLORFUL = 1

        /** Less than on the home screen: the plate lets a bright wallpaper through. */
        const val DIMMED = 0xC0

        /** Of a message to the plate's edge, in dp. */
        const val EDGE = 5f
        val PLATE = 0x80000000.toInt()
        val WHITE = Colors(Color.WHITE, 0xCCFFFFFF.toInt(), 0x38FFFFFF, one = Color.WHITE)
    }
}

/** The circle of one cell: the fullest service. */
class LockRingWidget : LockUsageWidget() {
    override val smallest get() = Size(56, 56)
    override val count = 1
}
