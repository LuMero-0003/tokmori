package io.github.lumero.tokmori

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.PorterDuff
import android.graphics.PorterDuffXfermode
import android.graphics.RectF
import android.graphics.Typeface
import android.text.Layout
import android.text.StaticLayout
import android.text.TextPaint
import android.util.Size
import android.widget.RemoteViews
import kotlin.math.ceil

/**
 * The pill under the clock of One UI's lock screen: a ring for each service,
 * up to three. Only for hosts that know Samsung's attributes
 * (res/values/samsung_widget_attrs.xml). One picture on nothing, white
 * with a dark edge, to be read on any wallpaper. Its view asks One UI to keep
 * its colours (`keepColor` in the layout); should it be tinted as the clock all
 * the same, the edge only makes the strokes a little bolder.
 */
open class LockUsageWidget : UsageWidget() {
    override val lockOnly = true
    override val smallest get() = Size(124, 56)

    /** How many services there is room for. */
    protected open val count = 3

    /** Open to other apps (the manifest): the period is only taken by [LockTapReceiver]. */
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
        val values = content as? WidgetContent.Values
        val period = widget.chosen ?: values?.first
        val view = values?.view(period)
        val shown = view?.let { LockRules.shown(it, count, now) }.orEmpty()
        if (values == null || view == null || period == null || shown.isEmpty()) {
            views.setContentDescription(
                R.id.widget,
                message(context, canvas, content, width.toFloat(), height.toFloat()),
            )
            // Nothing to switch between; the host may still have the tap of before.
            views.setOnClickPendingIntent(R.id.widget, null)
        } else {
            val old = WidgetRules.isOld(values.uploadedAt, now)
            val labels = Period.entries.map { values.view(it).label }
            rings(canvas, shown, old, width.toFloat(), height.toFloat(), view.label, labels)
            views.setContentDescription(
                R.id.widget,
                "${view.label}, " + shown.joinToString { spoken(it.ring, it.waits) } +
                    ", 누르면 ${values.view(period.other).label} 보기",
            )
            views.setOnClickPendingIntent(
                R.id.widget,
                otherPeriod(context, widget.id, period.other, LockTapReceiver::class.java),
            )
        }
        views.setImageViewBitmap(R.id.picture, picture)
        return views
    }

    private fun rings(
        canvas: Canvas,
        shown: List<LockRules.Shown>,
        old: Boolean,
        width: Float,
        height: Float,
        period: String,
        periods: List<String>,
    ) {
        val names = shown.map { it.ring.short }.takeIf { count > 1 }
        val look = LockRules.look(width, height, shown.map { it.text }, names, periods, measure)
        val text = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            typeface = Typeface.DEFAULT_BOLD
            textAlign = Paint.Align.CENTER
        }
        val top = look.top
        for ((i, one) in shown.withIndex()) {
            val middle = LockRules.paddingX(shown.size) + look.place * (i + 0.5f)
            if (old || one.waits) canvas.saveLayerAlpha(null, OLD_ALPHA)
            val half = (look.ring - look.stroke) / 2
            val center = top + look.ring / 2
            ring(canvas, RectF(middle - half, center - half, middle + half, center + half), look.stroke, one.ring)
            text.color = if (one.ring.text == null || one.ring.level == "stale") WHITE.muted else WHITE.text
            text.textSize = look.text
            val base = center - (text.ascent() + text.descent()) / 2
            edged(text) { canvas.drawText(one.text, middle, base, text) }
            if (look.name > 0) {
                text.color = WHITE.text
                text.textSize = look.name
                val foot = top + look.ring - text.ascent()
                edged(text) { canvas.drawText(one.ring.short, middle, foot, text) }
            }
            if (old || one.waits) canvas.restore()
        }
        text.color = WHITE.text
        text.textSize = look.period.size
        val base = look.period.y - (text.ascent() + text.descent()) / 2
        edged(text) { canvas.drawText(period, look.period.x, base, text) }
    }

    /** The track, then the arc with its edge, so that its end is seen on the track. */
    private fun ring(canvas: Canvas, box: RectF, stroke: Float, ring: WidgetContent.Ring) {
        if (ring.text == null) {
            // Its dashes are a third as wide (arcs).
            arcs(canvas, box, stroke + 6 * LockRules.EDGE_DP, ring, DARK)
        } else {
            arcs(canvas, box, stroke, ring.copy(share = 0.0), TRACK)
            arcs(canvas, box, stroke + 2 * LockRules.EDGE_DP, ring, DARK)
        }
        arcs(canvas, box, stroke, ring, WHITE)
    }

    /** [draw] with [paint], over the same as an outline. */
    private fun edged(paint: Paint, draw: () -> Unit) {
        val color = paint.color
        paint.style = Paint.Style.STROKE
        paint.strokeWidth = 2 * LockRules.TEXT_EDGE * paint.textSize
        paint.strokeJoin = Paint.Join.ROUND
        paint.color = EDGE
        draw()
        paint.style = Paint.Style.FILL
        paint.color = color
        draw()
    }

    /** Mori alone where the values are hidden or there is no room, else beside what is wrong. */
    private fun message(
        context: Context,
        canvas: Canvas,
        content: WidgetContent,
        width: Float,
        height: Float,
    ): String {
        val said = when (content) {
            is WidgetContent.Message -> content.title
            WidgetContent.Unlinked -> context.getString(R.string.widget_not_linked)
            WidgetContent.Hidden -> context.getString(R.string.widget_hidden)
            else -> context.getString(R.string.widget_unavailable)
        }
        val alone = count == 1 || content == WidgetContent.Hidden
        val density = context.resources.displayMetrics.density
        val scale = ((if (alone) height * 0.8f else 30f) * density / WidgetRules.MORI_ART).toInt().coerceAtLeast(1)
        val art = mori(context, WidgetRules.Mood.CALM, scale, old = false)
        val edge = ceil(LockRules.EDGE_DP * density).toInt()
        val moriDp = art.width / density
        val left = if (alone) (width - moriDp) / 2 else LockRules.paddingX(count)
        // Whole pixels only: this is pixel art.
        canvas.save()
        canvas.scale(1 / density, 1 / density)
        canvas.drawBitmap(
            edged(light(art), edge),
            ceil(left * density) - edge,
            ceil((height - moriDp) / 2 * density) - edge,
            null,
        )
        canvas.restore()
        if (alone) return said
        val start = left + moriDp + 6
        val room = width - start - LockRules.PADDING_DP
        val part = WidgetText.message(room, height - 2 * LockRules.PADDING_DP, said to 13f, "" to 1f, measure)
        val paint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
            color = WHITE.text
            typeface = Typeface.DEFAULT_BOLD
            textSize = 13f * part
        }
        val lines = StaticLayout.Builder.obtain(said, 0, said.length, paint, room.toInt())
            .setAlignment(Layout.Alignment.ALIGN_NORMAL)
            .setIncludePad(false)
            .build()
        canvas.save()
        canvas.translate(start, (height - lines.height) / 2)
        edged(paint) { lines.draw(canvas) }
        canvas.restore()
        return said
    }

    /** [art] with a dark edge of [edge] pixels around it. */
    private fun edged(art: Bitmap, edge: Int): Bitmap {
        val all = Bitmap.createBitmap(art.width + 2 * edge, art.height + 2 * edge, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(all)
        val shape = art.extractAlpha()
        canvas.saveLayerAlpha(null, Color.alpha(EDGE))
        val dark = Paint().apply { color = Color.BLACK }
        for (x in 0..2 * edge) for (y in 0..2 * edge) canvas.drawBitmap(shape, x.toFloat(), y.toFloat(), dark)
        dark.xfermode = PorterDuffXfermode(PorterDuff.Mode.DST_OUT)
        canvas.drawBitmap(shape, edge.toFloat(), edge.toFloat(), dark)
        canvas.restore()
        canvas.drawBitmap(art, edge.toFloat(), edge.toFloat(), null)
        return all
    }

    /** In greys, the lighter the denser: a tint leaves the face to be seen. */
    private fun light(art: Bitmap): Bitmap {
        val pixels = IntArray(art.width * art.height)
        art.getPixels(pixels, 0, art.width, 0, 0, art.width, art.height)
        for ((i, c) in pixels.withIndex()) {
            val luma = (0.3f * Color.red(c) + 0.59f * Color.green(c) + 0.11f * Color.blue(c)) / 255
            val white = luma * luma
            val dense = white + (1 - white) * FACE
            val grey = (255 * white / dense).toInt()
            pixels[i] = Color.argb((Color.alpha(c) * dense).toInt(), grey, grey, grey)
        }
        return Bitmap.createBitmap(pixels, art.width, art.height, Bitmap.Config.ARGB_8888)
    }

    private companion object {
        const val EDGE = 0xB3000000.toInt()

        /** How dense the darkest of Mori is. */
        const val FACE = 0.45f
        val WHITE = Colors(Color.WHITE, 0xCCFFFFFF.toInt(), Color.TRANSPARENT, one = Color.WHITE)
        val DARK = Colors(EDGE, EDGE, Color.TRANSPARENT, one = EDGE)

        /** Grey: a white one is not seen on white, nor a black one on black. */
        val TRACK = Colors(0, 0, 0x73606060)
    }
}

/** The circle of one cell: the fullest service. */
class LockRingWidget : LockUsageWidget() {
    override val smallest get() = Size(56, 56)
    override val count = 1
}

/**
 * A tap on one of the two: the other period, for that widget alone. Closed to
 * other apps, unlike the widgets themselves.
 */
class LockTapReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        for (widget in listOf(LockUsageWidget(), LockRingWidget())) widget.switchPeriod(context, intent)
    }
}
