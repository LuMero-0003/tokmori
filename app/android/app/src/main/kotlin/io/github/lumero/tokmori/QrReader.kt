package io.github.lumero.tokmori

import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.ReaderException
import com.google.zxing.common.GlobalHistogramBinarizer
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeReader

/** Finds a QR code in the brightness of a camera picture. */
class QrReader {
    private val reader = QRCodeReader()
    private val hints = mapOf(DecodeHintType.TRY_HARDER to true)

    /** [rowStride]: bytes from one row to the next, at least [width]. */
    fun read(brightness: ByteArray, rowStride: Int, width: Int, height: Int): String? {
        val source = PlanarYUVLuminanceSource(
            brightness, rowStride, height, 0, 0, width, height, false,
        )
        // The first copes with uneven light, the second with noise.
        for (binarizer in listOf(HybridBinarizer(source), GlobalHistogramBinarizer(source))) {
            try {
                return reader.decode(BinaryBitmap(binarizer), hints).text
            } catch (_: ReaderException) {
                // ZXing's way to say that there is no code it can read.
                continue
            }
        }
        return null
    }
}
