package app.thisdog.model

import app.thisdog.i18n.L
import kotlinx.serialization.Serializable

/**
 * Versorgung (Art „care“): eine Mahlzeit oder eine Medikamenten-Gabe ist erledigt, solange es den Datensatz gibt;
 * rückgängig heißt löschen. Die Kennungen sind fest, damit zwei Geräte, die gleichzeitig abhaken, zusammenfallen.
 * Wer es war, steht nicht darin, sondern kommt aus dem Abgleich (`changedBy`; null = ich).
 */
@Serializable
data class Care(
    override val id: String,
    /** „JJJJ-MM-TT“ */
    val d: String = "",
    /** „futter“ oder „med“ */
    val what: String = FEED,
    /** „HH:mm“ der Mahlzeit oder Gabe; leer bei zusätzlichem Füttern. */
    val slot: String = "",
    /** Wann erledigt, in Millisekunden seit 1970. */
    val at: Double = 0.0,
    val medID: String = "",
    val note: String = "",
    override val u: Double = 0.0,
) : SyncedItem {
    override fun stamped(u: Double) = copy(u = u)
    val isMed get() = what == MED

    companion object {
        const val KIND = "care"
        const val FEED = "futter"
        const val MED = "med"

        /**
         * Mahlzeit laut Plan: `<Tag>_futter_<HHmm>` aus ihrer Uhrzeit (`Handover.mealKeys`). An der Uhrzeit, nicht an der
         * Position: Wurde eine Mahlzeit gelöscht, rutschte „erledigt“ sonst auf die nächste (L16).
         */
        fun mealID(day: Day, key: String) = "${day.iso}_futter_$key"
        /** Die alte Kennung nach Position in `handover.meals` – nur noch zum Lesen von Altbestand und älteren Apps. */
        fun legacyMealID(day: Day, index: Int) = "${day.iso}_futter_$index"
        /** Füttern ohne Plan oder zusätzlich: `<Tag>_futter_x<6 Zufallszeichen>`. */
        fun extraID(day: Day) = "${day.iso}_futter_x" + (1..6).map { "abcdefghijklmnopqrstuvwxyz0123456789".random() }.joinToString("")
        /** „8:00“, „08:00“ → „0800“; unlesbar „0000“ (wie `Handover.mealKeys` für die erste Mahlzeit einer Uhrzeit). */
        fun clockKey(time: String): String = Regex("^(\\d{1,2}):(\\d{2})$").find(time.trim())?.destructured?.let { (h, mm) ->
            h.toInt().takeIf { it in 0..23 }?.let { hh -> mm.toInt().takeIf { it in 0..59 }?.let { "%02d%02d".format(hh, it) } }
        } ?: "0000"
        /** Medikamenten-Gabe: `<Tag>_med_<Medikament>_<HHmm>`. */
        fun medID(day: Day, med: String, slot: String) = "${day.iso}_med_${med}_${slot.replace(":", "")}"
    }
}

/** Eine Mahlzeit im Übergabe-Steckbrief: Uhrzeit „HH:mm“ und Menge. */
@Serializable
data class Meal(val time: String = "", val amount: String = "")

/** Der Übergabe-Steckbrief (Art „handover“, genau ein Datensatz). Besitzer:innen schreiben, Hundesitter:innen lesen. */
@Serializable
data class Handover(
    override val id: String = ID,
    val meals: List<Meal> = emptyList(),
    val food: String = "",
    val treats: String = "",
    val routine: String = "",
    val commands: String = "",
    val quirks: String = "",
    val leash: String = "",
    val home: String = "",
    val contacts: String = "",
    val notes: String = "",
    override val u: Double = 0.0,
) : SyncedItem {
    override fun stamped(u: Double) = copy(u = u)

    /** Die Textfelder mit ihrer Beschriftung, in der Reihenfolge der App. */
    val texts: List<Pair<String, String>> get() = listOf(
        L.t("Futter") to food, L.t("Leckerli und Verbotenes") to treats, L.t("Tagesablauf") to routine,
        L.t("Kommandos") to commands, L.t("Eigenheiten und Ängste") to quirks, L.t("Leine und Freilauf") to leash,
        L.t("Wohnung und Schlüssel") to home, L.t("Weitere Kontakte") to contacts, L.t("Sonstiges") to notes)

    val isEmpty get() = meals.isEmpty() && texts.all { it.second.isBlank() }

    /** Die Mahlzeiten nach Uhrzeit, jede mit ihrer Position in `meals`. */
    val sortedMeals: List<Pair<Int, Meal>> get() = meals.withIndex().map { it.index to it.value }.sortedBy { it.second.time }

    /** Je Position die Kennung der Mahlzeit: „0800“, bei derselben Uhrzeit ein zweites Mal „0800_2“, unlesbar „0000“. */
    val mealKeys: List<String> get() {
        val seen = mutableMapOf<String, Int>()
        return meals.map { m ->
            // Unlesbare Uhrzeit: „0000“ (wie iOS).
            val base = Regex("^(\\d{1,2}):(\\d{2})$").find(m.time.trim())?.destructured?.let { (h, mm) ->
                h.toInt().takeIf { it in 0..23 }?.let { hh -> mm.toInt().takeIf { it in 0..59 }?.let { "%02d%02d".format(hh, it) } }
            } ?: "0000"
            val n = (seen[base] ?: 0) + 1; seen[base] = n
            if (n == 1) base else "${base}_$n"
        }
    }

    companion object {
        const val KIND = "handover"
        const val ID = "handover"
    }
}

/** Eine Läufigkeit (Art „heat“, nur Hündinnen). `to` leer: läuft noch. */
@Serializable
data class Heat(
    override val id: String = newHealthID("heat"),
    val from: String = "",
    val to: String = "",
    val notes: String = "",
    override val u: Double = 0.0,
) : SyncedItem {
    override fun stamped(u: Double) = copy(u = u)
    val fromDay get() = Day.parse(from)
    val toDay get() = Day.parse(to)
    companion object { const val KIND = "heat" }
}

/** Die erwartete nächste Läufigkeit. */
data class HeatForecast(val start: Day, val end: Day) {
    companion object {
        const val DEFAULT_INTERVAL = 182
        const val DEFAULT_LENGTH = 21

        /**
         * Nächster Beginn = letzter Beginn + Mittel der Abstände zwischen den Beginnen (ab zwei Einträgen), sonst + 182 Tage.
         * Dauer = Mittel der abgeschlossenen, sonst 21 Tage. Ohne Eintrag keine Vorhersage.
         */
        fun of(heats: List<Heat>): HeatForecast? {
            val starts = heats.mapNotNull { it.fromDay }.sorted()
            val last = starts.lastOrNull() ?: return null
            val gaps = starts.zipWithNext { a, b -> a.daysUntil(b) }.filter { it > 0 }
            val interval = if (starts.size >= 2 && gaps.isNotEmpty()) Math.round(gaps.average()).toInt() else DEFAULT_INTERVAL
            val start = last.addingDays(interval)
            return HeatForecast(start, start.addingDays(length(heats)))
        }

        /** Wie lange eine Läufigkeit dauert, nach den abgeschlossenen. */
        fun length(heats: List<Heat>): Int {
            val done = heats.mapNotNull { h -> val a = h.fromDay; val b = h.toDay; if (a != null && b != null && b >= a) a.daysUntil(b) else null }
            return if (done.isEmpty()) DEFAULT_LENGTH else Math.round(done.average()).toInt()
        }

        /**
         * Für den Kalender: jede Läufigkeit als Zeitraum (eine laufende bis zum erwarteten Ende, mindestens bis heute),
         * die erwartete nur, wenn sie noch beginnt oder gerade läuft.
         */
        fun entries(heats: List<Heat>, today: Day = Day.today()): List<CalendarEntry> {
            val out = mutableListOf<CalendarEntry>()
            val len = length(heats)
            for (h in heats) {
                val a = h.fromDay ?: continue
                val b = h.toDay ?: maxOf(today, a.addingDays(len))
                out += CalendarEntry("heat_${h.id}", null, L.t("Läufigkeit"), a, maxOf(a, b), "", h.notes, EntryKind.HEALTH, null, "")
            }
            // Läuft gerade eine, ist die nächste erst nach ihr zu erwarten – die Vorhersage zählt vom letzten Beginn.
            of(heats)?.let { f -> if (f.start > today || f.end >= today) out += CalendarEntry("heat_expected", null, L.t("Läufigkeit erwartet"), f.start, f.end, "", "", EntryKind.HEALTH, null, "") }
            return out
        }
    }
}

/** Ein Dokument (Art „doc“): Impfpass, Versicherung, Befund … als JPEG. */
@Serializable
data class DogDoc(
    override val id: String = newHealthID("doc"),
    val title: String = "",
    val category: String = "sonstiges",
    /** „JJJJ-MM-TT“ */
    val d: String = Day.today().iso,
    val jpeg: String = "",
    override val u: Double = 0.0,
) : SyncedItem {
    override fun stamped(u: Double) = copy(u = u)
    companion object {
        const val KIND = "doc"
        val CATEGORIES get() = listOf("impfpass" to L.t("Impfpass"), "versicherung" to L.t("Versicherung"), "befund" to L.t("Befund"),
            "vertrag" to L.t("Vertrag"), "sonstiges" to L.t("Sonstiges"))
        fun label(category: String) = CATEGORIES.firstOrNull { it.first == category }?.second ?: L.t("Sonstiges")
    }
}

/** Ein Bericht (Art „report“): kurz, was war – meist von Hundesitter:innen an das Rudel. Foto optional. */
@Serializable
data class Report(
    override val id: String = newHealthID("rep"),
    val d: String = Day.today().iso,
    /** „HH:mm“ */
    val time: String = "",
    val text: String = "",
    val jpeg: String = "",
    override val u: Double = 0.0,
) : SyncedItem {
    override fun stamped(u: Double) = copy(u = u)
    val day get() = Day.parse(d)
    companion object { const val KIND = "report" }
}

/** Eine Markierung unterwegs: Pipi, Kot, Erbrochen, Durchfall – mit Zeit und, wenn bekannt, Ort. */
@Serializable
data class WalkMark(val t: Double, val k: String, val lat: Double? = null, val lng: Double? = null) {
    companion object {
        const val PIPI = "pipi"; const val KOT = "kot"; const val VOMIT = "erbrochen"; const val DIARRHEA = "durchfall"
        val KINDS = listOf(PIPI, KOT, VOMIT, DIARRHEA)
        fun label(k: String) = when (k) { PIPI -> L.t("Pipi"); KOT -> L.t("Kot"); VOMIT -> L.t("Erbrochen"); DIARRHEA -> L.t("Durchfall"); else -> k }
        /** Was davon ins Gesundheitstagebuch gehört. */
        fun isHealth(k: String) = k == VOMIT || k == DIARRHEA
    }
}

/**
 * Bilder für den Abgleich: längste Seite höchstens `longest`, dann so lange kleiner, bis das Base64 unter die Grenze
 * passt. Das Kodieren macht der Aufrufer (`encode`: Breite, Höhe → Länge in Zeichen), damit es sich ohne Gerät prüfen lässt.
 */
object ImageFit {
    /** Die Größe, auf die ein Bild zuerst verkleinert wird. */
    fun start(width: Int, height: Int, longest: Int): Pair<Int, Int> {
        val k = minOf(1.0, longest.toDouble() / maxOf(width, height, 1))
        return maxOf(1, Math.round(width * k).toInt()) to maxOf(1, Math.round(height * k).toInt())
    }

    /** Die erste Größe, deren Kodierung unter `limit` bleibt; null, wenn nicht einmal 200 px reichen. */
    fun <T> fit(width: Int, height: Int, longest: Int, limit: Int, encode: (Int, Int) -> T?, length: (T) -> Int): T? {
        var (w, h) = start(width, height, longest)
        while (true) {
            val out = encode(w, h)
            if (out != null && length(out) <= limit) return out
            if (maxOf(w, h) <= 200) return null
            w = maxOf(1, (w * 0.8).toInt()); h = maxOf(1, (h * 0.8).toInt())
        }
    }

    /** Dokumente: 1600 px, Qualität 0,6, Base64 höchstens 280 000 Zeichen. */
    const val DOC_EDGE = 1600; const val DOC_LIMIT = 280_000
    /** Berichte: 1200 px, Qualität 0,6, Base64 höchstens 150 000 Zeichen. */
    const val REPORT_EDGE = 1200; const val REPORT_LIMIT = 150_000
    const val QUALITY = 60
}
