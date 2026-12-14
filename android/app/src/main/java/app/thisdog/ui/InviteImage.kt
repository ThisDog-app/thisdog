package app.thisdog.ui

import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.BitmapShader
import android.graphics.Canvas
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Shader
import android.graphics.Typeface
import androidx.core.content.FileProvider
import app.thisdog.R
import app.thisdog.data.Graph
import app.thisdog.i18n.L
import app.thisdog.model.Avatar
import java.io.File
import java.util.Base64

/**
 * Das persönliche Bild zu einer Einladung (Rudel, Hundefreunde), 1200 × 630 im Stil von website/src/og-einladung.html.
 * Messenger holen die Vorschau des Links selbst vom Server – der kennt den Hund nicht (Ende-zu-Ende-verschlüsselt) und
 * zeigt nur das allgemeine Bild. Den eigenen Hund zeigt deshalb das Bild, das die App beim Teilen selbst mitgibt; es
 * entsteht auf dem Telefon und geht nicht an den ThisDog-Server.
 *
 * Hier steht nur, WAS auf dem Bild steht und WO (ohne Android, damit es in Unit-Tests prüfbar ist); gezeichnet wird in
 * [InviteImageRenderer].
 */
object InviteImage {
    enum class Kind { PACK, FRIEND }

    const val WIDTH = 1200
    const val HEIGHT = 630
    /** Linker Rand für Zeichen, Überschrift und Untertitel – wie `left: 72px` in der Vorlage. */
    const val LEFT = 72f
    const val TITLE_MAX = 84f
    /** Darunter wirkt die Überschrift neben Foto und Zeichen verloren; lieber eine Zeile mehr. */
    const val TITLE_MIN = 44f
    const val TITLE_LINE = 1.06f
    const val TEXT_SIZE = 28f
    const val TEXT_LINE = 1.4f
    /** Oberkante der Überschrift wie in der Vorlage; bei langen Namen rückt sie hoch, aber nicht ans Zeichen. */
    const val TITLE_TOP = 170f
    const val TITLE_TOP_MIN = 136f
    const val GAP = 24f
    /** Bis hier darf der Untertitel reichen: Darunter beginnt die Leine (Punkt bei y = 500). */
    const val TEXT_BOTTOM = 476f

    /**
     * Der Genitiv vor „Rudel“: Stella → Stellas, auf s, ß, x, z (also auch tz) nur ein Apostroph: Max’, Fritz’. Nur für
     * Deutsch – andere Sprachen bilden ihn selbst in der Übersetzung (en: „%1$s's pack“) und bekommen den Namen pur.
     */
    fun genitive(name: String): String {
        val n = name.trim()
        if (n.isEmpty() || !L.isGerman) return n
        return if (n.lowercase().last() in "sßxz") "$n’" else "${n}s"
    }

    fun title(kind: Kind, name: String): String {
        val n = name.trim()
        return when (kind) {
            Kind.PACK -> if (n.isEmpty()) L.t("Komm in unser Rudel.") else L.t("Komm in %1\$s Rudel.", genitive(n))
            Kind.FRIEND -> if (n.isEmpty()) L.t("Unsere Hunde als Freunde?") else L.t("%1\$s möchte mit deinem Hund befreundet sein.", n)
        }
    }

    fun subtitle(kind: Kind): String = when (kind) {
        Kind.PACK -> L.t("Termine, Gassirunden und Gesundheit – gemeinsam in ThisDog.")
        Kind.FRIEND -> L.t("Befreundete Hunde sehen sich in ThisDog auf der Karte, solange beide Gassi gehen.")
    }

    /**
     * Etwas breiter als in den Vorlagen (600/620 bzw. 500/540): „Komm in Stellas“ passt so noch in 84 px auf eine Zeile
     * und der Untertitel auf zwei; bis zum gedrehten Foto (siehe [PHOTO]) bleiben gut 30 px Luft, meist deutlich mehr.
     */
    const val TITLE_WIDTH = 640f
    const val TEXT_WIDTH = 540f

    /**
     * Das Hundebild als Quadrat (links, oben, Seite) – genau der Ausschnitt, den man beim Hochladen gewählt hat; hochkant
     * schnitte es ihn noch einmal zu. Rechts mit 44 px Rand, senkrecht in der Mitte; gedreht ragt es links um gut 10 px.
     */
    val PHOTO = floatArrayOf(756f, 115f, 400f)

    /** Wo die Texte stehen: Zeilen, Schriftgröße der Überschrift und die Oberkanten. */
    data class Layout(val titleSize: Float, val title: List<String>, val titleTop: Float, val text: List<String>, val textTop: Float) {
        val bottom get() = textTop + text.size * TEXT_SIZE * TEXT_LINE
    }

    /**
     * Sucht die größte Überschrift, bei der kein Wort zerrissen wird und der Untertitel noch über der Leine endet. Lange
     * Namen („Bella-Marie von Wolkenstein“) bekommen so eine kleinere Schrift statt abgeschnittener Zeilen.
     * `measure(text, size, title)` misst die Breite in Pixeln (Überschrift Medium mit enger Laufweite, Untertitel Normal).
     */
    fun layout(title: String, subtitle: String, measure: (String, Float, Boolean) -> Float): Layout {
        val text = wrap(subtitle, TEXT_WIDTH) { measure(it, TEXT_SIZE, false) }
        val textHeight = text.size * TEXT_SIZE * TEXT_LINE
        var size = TITLE_MAX
        while (true) {
            val s = size
            val lines = wrap(title, TITLE_WIDTH) { measure(it, s, true) }
            val titleHeight = lines.size * s * TITLE_LINE
            val top = minOf(TITLE_TOP, TEXT_BOTTOM - textHeight - GAP - titleHeight).coerceAtLeast(TITLE_TOP_MIN)
            val fits = !broken(title, lines) && top + titleHeight + GAP + textHeight <= TEXT_BOTTOM
            if (fits || s <= TITLE_MIN) return Layout(s, lines, top, text, top + titleHeight + GAP)
            size -= 2f
        }
    }

    /** Ob ein Wort über zwei Zeilen verteilt werden musste (nur als letzter Ausweg, siehe [wrap]). */
    private fun broken(text: String, lines: List<String>): Boolean {
        val words = text.split(' ').filter { it.isNotEmpty() }.toSet()
        return lines.any { line -> line.split(' ').any { it !in words } }
    }

    /**
     * Zeilen höchstens `width` breit, umbrochen an Leerzeichen. Ein Wort, das allein zu breit ist, wird nach einem
     * Bindestrich und notfalls zwischen Buchstaben geteilt – abschneiden darf das Bild nichts.
     */
    fun wrap(text: String, width: Float, measure: (String) -> Float): List<String> {
        val lines = mutableListOf<String>()
        var line = ""
        for (word in text.split(' ').filter { it.isNotEmpty() }) {
            val candidate = if (line.isEmpty()) word else "$line $word"
            if (measure(candidate) <= width) { line = candidate; continue }
            if (line.isNotEmpty()) lines += line
            line = ""
            var rest = word
            while (measure(rest) > width) {
                val hyphen = rest.indices.filter { rest[it] == '-' && measure(rest.substring(0, it + 1)) <= width }.lastOrNull()
                val cut = hyphen?.plus(1) ?: (1..rest.length).last { it == 1 || measure(rest.substring(0, it)) <= width }
                lines += rest.substring(0, cut); rest = rest.substring(cut)
            }
            line = rest
        }
        if (line.isNotEmpty()) lines += line
        return lines
    }

    /**
     * Teilt eine Einladung mit dem persönlichen Bild: `ACTION_SEND` als JPEG über den FileProvider, der bisherige Text
     * mit Link als `EXTRA_TEXT` (WhatsApp & Co. zeigen beides). Klappt das Bild nicht, bleibt es beim Text wie bisher.
     */
    fun share(context: Context, kind: Kind, text: String, subject: String) {
        val store = Graph.store
        val photo = store.avatars.firstOrNull { it.id == Avatar.DOG }?.jpeg
        val file = runCatching { InviteImageRenderer.writeJpeg(context, kind, store.profile.name, photo) }.getOrNull()
            ?: return share(context, text, subject)
        val uri = FileProvider.getUriForFile(context, "app.thisdog.fotos", file)
        val send = Intent(Intent.ACTION_SEND).setType("image/jpeg")
            .putExtra(Intent.EXTRA_STREAM, uri).putExtra(Intent.EXTRA_TEXT, text)
            .putExtra(Intent.EXTRA_SUBJECT, subject).putExtra(Intent.EXTRA_TITLE, subject)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        // ClipData: Erst damit gilt die Leseerlaubnis über den Chooser hinweg auch für die gewählte App.
        send.clipData = ClipData.newRawUri(subject, uri)
        context.startActivity(Intent.createChooser(send, null))
    }
}

/** Zeichnet [InviteImage] mit android.graphics – ohne Oberfläche, also auch aus einem Hintergrund-Aufruf. */
object InviteImageRenderer {
    private const val INK = 0xFF241E2B.toInt()
    private const val INK2 = 0xFF6B6478.toInt()
    private const val ORANGE = 0xFFEE6A24.toInt()
    private const val TILE = 0xFF1A1710.toInt()
    private const val CREAM = 0xFFF8F0E4.toInt()
    /** Der Schatten der Vorlage: drop-shadow(0 22px 36px rgba(36,30,43,.20)). */
    private const val SHADOW = 0x33241E2B

    /** Das Bild als JPEG im Cache. Ältere Teilen-Bilder fliegen dabei raus: Aufbewahrt wird nichts, nur das gerade geteilte. */
    fun writeJpeg(context: Context, kind: InviteImage.Kind, name: String, photoJpeg: String?): File {
        val dir = File(context.cacheDir, "fotos").apply { mkdirs() }
        dir.listFiles { f -> f.name.startsWith("teilen-") }?.forEach { it.delete() }
        // Neuer Name je Teilen: Manche Apps merken sich ein Bild unter seiner Adresse und zeigten sonst das alte.
        val file = File(dir, "teilen-${System.currentTimeMillis()}.jpg")
        val bitmap = render(context, kind, name, photoJpeg)
        file.outputStream().use { bitmap.compress(Bitmap.CompressFormat.JPEG, 85, it) }
        bitmap.recycle()
        return file
    }

    fun render(context: Context, kind: InviteImage.Kind, name: String, photoJpeg: String?): Bitmap {
        val photo = photoJpeg?.let { runCatching { Base64.getDecoder().decode(it) }.getOrNull() }
            ?.let { BitmapFactory.decodeByteArray(it, 0, it.size) }
        val bitmap = Bitmap.createBitmap(InviteImage.WIDTH, InviteImage.HEIGHT, Bitmap.Config.ARGB_8888)
        val c = Canvas(bitmap)
        c.drawColor(android.graphics.Color.WHITE)
        val font = runCatching { context.resources.getFont(R.font.bricolage) }.getOrDefault(Typeface.DEFAULT)
        fun paint(size: Float, color: Int, weight: Int, spacing: Float = 0f) = Paint(Paint.ANTI_ALIAS_FLAG or Paint.SUBPIXEL_TEXT_FLAG).apply {
            typeface = font; textSize = size; this.color = color; letterSpacing = spacing
            // Bricolage ist eine variable Schrift: Die Stärke kommt über die Achse, nicht über eine eigene Datei.
            fontVariationSettings = "'wght' $weight"
        }

        // Die Leine zuerst: Sie endet unter dem Foto bzw. der Kachel, als hinge der Hund daran.
        drawLeash(c, photo != null)

        // Oben links Zeichen und Name wie auf der Website.
        drawMark(context, c, R.drawable.stella_mark, ORANGE, RectF(InviteImage.LEFT, 60f, InviteImage.LEFT + 44f, 104f))
        val brand = paint(32f, INK, 500)
        drawLine(c, "ThisDog", InviteImage.LEFT + 58f, 60f, 44f, brand)

        val title = paint(InviteImage.TITLE_MAX, INK, 500, -0.012f)
        val text = paint(InviteImage.TEXT_SIZE, INK2, 400)
        val layout = InviteImage.layout(InviteImage.title(kind, name), InviteImage.subtitle(kind)) { s, size, isTitle ->
            val p = if (isTitle) title else text
            p.textSize = size; p.measureText(s)
        }
        title.textSize = layout.titleSize
        layout.title.forEachIndexed { i, line ->
            val lh = layout.titleSize * InviteImage.TITLE_LINE
            drawLine(c, line, InviteImage.LEFT, layout.titleTop + i * lh, lh, title)
        }
        text.textSize = InviteImage.TEXT_SIZE
        layout.text.forEachIndexed { i, line ->
            val lh = InviteImage.TEXT_SIZE * InviteImage.TEXT_LINE
            drawLine(c, line, InviteImage.LEFT, layout.textTop + i * lh, lh, text)
        }

        if (photo != null) drawPhoto(c, photo) else drawTile(context, c)
        photo?.recycle()
        return bitmap
    }

    /** Eine Textzeile in einer Zeilenhöhe wie in CSS: Die Schrift steht in der Mitte des Zeilenkastens. */
    private fun drawLine(c: Canvas, s: String, x: Float, top: Float, lineHeight: Float, p: Paint) {
        val m = p.fontMetrics
        c.drawText(s, x, top + (lineHeight - (m.descent - m.ascent)) / 2 - m.ascent, p)
    }

    private fun drawMark(context: Context, c: Canvas, res: Int, color: Int, r: RectF) {
        val d = context.getDrawable(res)?.mutate() ?: return
        d.setTint(color)
        // Mittig im Seitenverhältnis des Zeichens (1717 × 1703), nicht auf das Quadrat gezerrt.
        val scale = minOf(r.width() / d.intrinsicWidth, r.height() / d.intrinsicHeight)
        val w = d.intrinsicWidth * scale; val h = d.intrinsicHeight * scale
        d.setBounds((r.centerX() - w / 2).toInt(), (r.centerY() - h / 2).toInt(), (r.centerX() + w / 2).toInt(), (r.centerY() + h / 2).toInt())
        d.draw(c)
    }

    /** Die Leine aus og-einladung.html (gleiche Kurve), das Ende unter dem Foto bzw. der Kachel. */
    private fun drawLeash(c: Canvas, photo: Boolean) {
        val path = Path().apply {
            moveTo(76f, 500f)
            cubicTo(150f, 610f, 250f, 470f, 330f, 520f)
            cubicTo(372f, 548f, 392f, 590f, 362f, 596f)
            cubicTo(332f, 600f, 338f, 546f, 392f, 532f)
            if (photo) cubicTo(470f, 512f, 640f, 556f, 830f, 470f) else cubicTo(470f, 512f, 640f, 560f, 840f, 420f)
        }
        c.drawPath(path, Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE; strokeWidth = 3f; color = ORANGE; strokeCap = Paint.Cap.ROUND
        })
        c.drawCircle(76f, 500f, 7f, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = ORANGE })
    }

    /** Leicht gedreht mit weichem Schatten, wie ein hingelegtes Foto. */
    private fun rotated(c: Canvas, r: RectF, color: Int, draw: (Paint) -> Unit) {
        c.save()
        c.rotate(-3f, r.centerX(), r.centerY())
        // Software-Canvas: Hier zeichnet setShadowLayer auch unter beliebigen Formen weich.
        c.drawRoundRect(r, 26f, 26f, Paint(Paint.ANTI_ALIAS_FLAG).apply { this.color = color; setShadowLayer(18f, 0f, 22f, SHADOW) })
        draw(Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG))
        c.restore()
    }

    /** Das Hundefoto als Quadrat (siehe [InviteImage.PHOTO]) – der ganze Avatar, nichts weiter abgeschnitten. */
    private fun drawPhoto(c: Canvas, photo: Bitmap) {
        val (x, y, side) = InviteImage.PHOTO
        val r = RectF(x, y, x + side, y + side)
        rotated(c, r, android.graphics.Color.WHITE) { p ->
            // Über einen Shader statt clipPath: So werden auch die runden Ecken geglättet.
            val scale = maxOf(r.width() / photo.width, r.height() / photo.height)
            val m = Matrix().apply {
                setScale(scale, scale)
                postTranslate(r.left + (r.width() - photo.width * scale) / 2, r.top + (r.height() - photo.height * scale) / 2)
            }
            p.shader = BitmapShader(photo, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP).apply { setLocalMatrix(m) }
            c.drawRoundRect(r, 26f, 26f, p)
        }
    }

    /** Ohne Foto die dunkle App-Icon-Kachel mit der fetten Fassung des Zeichens, wie das allgemeine Bild. */
    private fun drawTile(context: Context, c: Canvas) {
        val r = RectF(806f, 150f, 1106f, 450f)
        rotated(c, r, TILE) {
            val inset = r.width() * 0.15f
            drawMark(context, c, R.drawable.qr_mark, CREAM, RectF(r.left + inset, r.top + inset, r.right - inset, r.bottom - inset))
        }
    }
}
