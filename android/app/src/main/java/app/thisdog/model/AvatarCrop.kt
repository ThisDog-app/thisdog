package app.thisdog.model

import kotlin.math.min

/**
 * Der Ausschnitt eines Hunde- oder Rudelbilds, wie ihn das Zuschneiden-Blatt zeigt – ohne Android, damit es sich prüfen
 * lässt. Das Foto füllt bei Zoom 1 gerade den quadratischen Rahmen (kürzere Seite = Rahmen), höchstens 4×. Die
 * Verschiebung zählt in Rahmenseiten vom Mittelpunkt aus: So hängt der Ausschnitt nicht davon ab, wie groß der Rahmen
 * auf dem Bildschirm gerade ist (Drehen, Klapphandy).
 */
object AvatarCrop {
    const val MAX_ZOOM = 4f
    /** Erst groß, dann kleiner – jeweils mit allen Qualitätsstufen, bis es unter [MAX_LENGTH] passt. */
    val SIDES = listOf(512, 400, 320)
    val QUALITIES = listOf(72, 60, 45, 30)
    /** Höchstens so viele Zeichen Base64 – der Server nimmt 80 000 je Datensatz, mit Luft für den Rest (wie Avatar.maxLength). */
    const val MAX_LENGTH = 60_000

    /** Ein quadratischer Ausschnitt im Foto, in Pixeln des Fotos. */
    data class Square(val left: Double, val top: Double, val side: Double)

    /** Wie weit sich das Foto bei `zoom` höchstens verschieben lässt, ohne dass der Rahmen leer wird (in Rahmenseiten). */
    fun limit(width: Int, height: Int, zoom: Float): Pair<Float, Float> {
        val short = min(width, height).coerceAtLeast(1).toFloat()
        return ((width * zoom / short - 1) / 2).coerceAtLeast(0f) to ((height * zoom / short - 1) / 2).coerceAtLeast(0f)
    }

    /** Zoom und Verschiebung in die erlaubten Grenzen. */
    fun clamp(width: Int, height: Int, zoom: Float, x: Float, y: Float): Triple<Float, Float, Float> {
        val z = zoom.coerceIn(1f, MAX_ZOOM)
        val (lx, ly) = limit(width, height, z)
        return Triple(z, x.coerceIn(-lx, lx), y.coerceIn(-ly, ly))
    }

    /**
     * Der Ausschnitt, den der Rahmen zeigt. `x`/`y` > 0 schiebt das Foto nach rechts/unten, man sieht also mehr von
     * links/oben. Die Seite ist die kürzere Fotoseite geteilt durch den Zoom.
     */
    fun square(width: Int, height: Int, zoom: Float = 1f, x: Float = 0f, y: Float = 0f): Square {
        val (z, cx, cy) = clamp(width, height, zoom, x, y)
        val short = min(width, height).coerceAtLeast(1).toDouble()
        val side = short / z
        val left = width / 2.0 - cx * short / z - side / 2
        val top = height / 2.0 - cy * short / z - side / 2
        // Rundungsreste dürfen nicht über den Rand führen.
        return Square(left.coerceIn(0.0, (width - side).coerceAtLeast(0.0)), top.coerceIn(0.0, (height - side).coerceAtLeast(0.0)), side)
    }

    /**
     * Die erste Kodierung unter der Grenze: 512 px mit allen Qualitätsstufen, dann 400, dann 320. Das Kodieren macht der
     * Aufrufer (`encode`: Seite, Qualität → Base64), damit es sich ohne Gerät prüfen lässt; null, wenn nichts passt.
     */
    fun fit(encode: (side: Int, quality: Int) -> String?): String? {
        for (side in SIDES) for (q in QUALITIES) {
            val s = encode(side, q) ?: continue
            if (s.length <= MAX_LENGTH) return s
        }
        return null
    }
}
