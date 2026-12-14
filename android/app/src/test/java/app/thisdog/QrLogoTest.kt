package app.thisdog

import app.thisdog.ui.QR_LOGO_SHARE
import com.google.zxing.BarcodeFormat
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.EncodeHintType
import com.google.zxing.RGBLuminanceSource
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeReader
import com.google.zxing.qrcode.QRCodeWriter
import com.google.zxing.qrcode.decoder.ErrorCorrectionLevel
import org.junit.Assert.assertEquals
import org.junit.Test

/** Der QR-Code mit dem Zeichen in der Mitte bleibt lesbar: Die Mitte wird so groß weiß, wie BrandedQr sie abdeckt. */
class QrLogoTest {
    private fun readWithHole(text: String, size: Int): String {
        val m = QRCodeWriter().encode(text, BarcodeFormat.QR_CODE, size, size,
            mapOf(EncodeHintType.MARGIN to 1, EncodeHintType.ERROR_CORRECTION to ErrorCorrectionLevel.Q))
        val hole = (size * QR_LOGO_SHARE).toInt(); val from = (size - hole) / 2
        val px = IntArray(size * size) { i ->
            val x = i % size; val y = i / size
            val inHole = x in from until from + hole && y in from until from + hole
            if (!inHole && m[x, y]) 0xFF000000.toInt() else 0xFFFFFFFF.toInt()
        }
        val bitmap = BinaryBitmap(HybridBinarizer(RGBLuminanceSource(size, size, px)))
        return QRCodeReader().decode(bitmap, mapOf(DecodeHintType.TRY_HARDER to true)).text
    }

    @Test fun shortLinkReadableWithLogo() {
        val link = "https://thisdog.app/rudel/#AAECAwQFBgcICQoLDA0ODw"
        assertEquals(link, readWithHole(link, 720))
        assertEquals(link, readWithHole(link, 240))
    }

    @Test fun longOldLinkReadableWithLogo() {
        val link = "https://thisdog.app/freund/abc123abc123abc123abc123#k=9xT2mQ8vLp3KcR7nYw0bZ4eH6jF1gS5dA2qW8rT3yU0"
        assertEquals(link, readWithHole(link, 720))
    }
}
