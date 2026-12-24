package io.github.lumero.tokmori

import com.google.zxing.BarcodeFormat
import com.google.zxing.EncodeHintType
import com.google.zxing.MultiFormatWriter
import com.google.zxing.qrcode.decoder.ErrorCorrectionLevel
import java.util.Random
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.sin
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** The camera's picture is made here: a code on a grey desk. */
class QrReaderTest {
    private val link = "tokenmori://link?g=0123456789abcdef0123456789abcdef"
    private val width = 1280
    private val height = 720

    /**
     * [size]: the code's side in pixels; [slant]: the phone held to its side,
     * three sides away, in degrees; [stride]: bytes of a row.
     */
    private fun frame(
        text: String = link,
        size: Double = 300.0,
        degrees: Double = 0.0,
        slant: Double = 0.0,
        stride: Int = width,
        dark: Int = 40,
        light: Int = 220,
        noise: Int = 0,
        slope: Int = 0,
        format: BarcodeFormat = BarcodeFormat.QR_CODE,
    ): ByteArray {
        val hints = if (format == BarcodeFormat.QR_CODE) {
            mapOf(EncodeHintType.ERROR_CORRECTION to ErrorCorrectionLevel.L, EncodeHintType.MARGIN to 4)
        } else {
            emptyMap()
        }
        val code = MultiFormatWriter().encode(text, format, 0, 0, hints)
        val random = Random(1)
        val a = Math.toRadians(degrees)
        val pixels = ByteArray(stride * height) { 0x55 }
        for (y in 0 until height) for (x in 0 until width) {
            val away = 3 * size
            val s = Math.toRadians(slant)
            val px = x - width / 2.0
            val dx = px * away / (away * cos(s) - px * sin(s))
            val dy = (y - height / 2.0) * (away + dx * sin(s)) / away
            val u = floor(((dx * cos(a) + dy * sin(a)) / size + 0.5) * code.width).toInt()
            val v = floor(((-dx * sin(a) + dy * cos(a)) / size + 0.5) * code.height).toInt()
            val inside = u in 0 until code.width && v in 0 until code.height
            var p = if (!inside) 128 else if (code[u, v]) dark else light
            p += slope * x / width
            if (noise > 0) p += random.nextInt(2 * noise + 1) - noise
            pixels[y * stride + x] = p.coerceIn(0, 255).toByte()
        }
        return pixels
    }

    private fun read(pixels: ByteArray, stride: Int = width) =
        QrReader().read(pixels, stride, width, height)

    @Test
    fun `reads the PC's code`() = assertEquals(link, read(frame()))

    @Test
    fun `turned any way`() {
        for (degrees in listOf(15.0, 45.0, 90.0, 180.0, 270.0, 333.0)) {
            assertEquals("$degrees", link, read(frame(degrees = degrees)))
        }
    }

    @Test
    fun `held at a slant`() {
        for (slant in listOf(20.0, 40.0)) {
            assertEquals("$slant", link, read(frame(slant = slant)))
        }
    }

    @Test
    fun `small, large, noisy, pale or lit from one side`() {
        assertEquals("small", link, read(frame(size = 130.0)))
        assertEquals("large", link, read(frame(size = 700.0)))
        assertEquals("noisy", link, read(frame(noise = 40)))
        assertEquals("pale", link, read(frame(dark = 110, light = 160)))
        assertEquals("lit from one side", link, read(frame(dark = 20, light = 130, slope = 120)))
    }

    @Test
    fun `rows longer than the picture`() =
        assertEquals(link, read(frame(stride = 1344), 1344))

    @Test
    fun `a last row that ends with the picture`() {
        val stride = 1344
        val short = frame(stride = stride).copyOf(stride * (height - 1) + width)
        assertEquals(link, read(short, stride))
    }

    @Test
    fun `no code, or another kind of code`() {
        assertNull(read(ByteArray(width * height) { 0x55 }))
        assertNull(read(frame("0123456789", format = BarcodeFormat.CODE_128)))
    }

    @Test
    fun `one after the other`() {
        val reader = QrReader()
        assertEquals("a", reader.read(frame("a"), width, width, height))
        assertNull(reader.read(ByteArray(width * height), width, width, height))
        assertEquals("b", reader.read(frame("b"), width, width, height))
    }
}
