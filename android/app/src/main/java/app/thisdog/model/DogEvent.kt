package app.thisdog.model

import app.thisdog.i18n.L
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/** Wie oft sich ein Termin wiederholt – dieselben Schlüssel wie in der iOS-Fassung und im Abgleich. */
enum class Repetition(val key: String, val label: String) {
    WEEKLY("weekly", L.t("Jede Woche")), BIWEEKLY("biweekly", L.t("Alle zwei Wochen")), MONTHLY("monthly", L.t("Jeden Monat")),
    QUARTERLY("quarterly", L.t("Alle drei Monate")), HALFYEARLY("halfyearly", L.t("Alle sechs Monate")), YEARLY("yearly", L.t("Jedes Jahr"));

    /** Der n-te Termin der Serie, immer vom Beginn aus gerechnet: So wandert der 31. nicht dauerhaft auf den 28. */
    fun step(start: Day, n: Int): Day = when (this) {
        WEEKLY -> start.addingDays(7 * n)
        BIWEEKLY -> start.addingDays(14 * n)
        MONTHLY -> start.addingMonths(n)
        QUARTERLY -> start.addingMonths(3 * n)
        HALFYEARLY -> start.addingMonths(6 * n)
        YEARLY -> start.addingYears(n)
    }

    companion object { fun of(key: String) = entries.firstOrNull { it.key == key } }
}

/**
 * Ein eigener Termin (Art „event“). Leere Zeichenketten statt null, damit die Nutzlast gleich aussieht wie auf iOS.
 *
 * Ausnahmen einer Serie („nur dieser Termin“) sind ebenfalls Termine, mit fester Kennung `<Serie>@<JJJJ-MM-TT>` (der
 * Tag, an dem das Vorkommen laut Regel läge). Leerer `start`: Das Vorkommen ist abgesagt. Sonst ersetzt die Ausnahme
 * das Vorkommen mit eigenem Titel, Tag, Uhrzeit und Notiz. Ältere Fassungen sehen eine verschobene Ausnahme als
 * zusätzlichen einmaligen Termin und eine Absage gar nicht (ohne Beginn kein Vorkommen) – nichts geht verloren.
 * Gleiches Format auf iOS; Beispiele in `tests/gemeinsam/serien.json`.
 */
@Serializable
data class DogEvent(
    override val id: String = newID(),
    val title: String = "",
    val start: String = "",
    val end: String = "",
    val time: String = "",
    /** Ende „HH:mm“ am letzten Tag (oder am Beginntag); leer = keine Endzeit. Nur mit `time` von Bedeutung. */
    val endTime: String = "",
    val notes: String = "",
    val kind: String = "personal",
    @SerialName("repeat") val repetition: String = "",
    val repeatUntil: String = "",
    override val u: Double = 0.0,
) : SyncedItem {
    val startDay get() = Day.parse(start)
    val endDay get() = Day.parse(end)
    val untilDay get() = Day.parse(repeatUntil)
    val rule get() = Repetition.of(repetition)
    override fun stamped(u: Double) = copy(u = u)

    /** Bei einer Ausnahme: zu welcher Serie sie gehört und welches Vorkommen (Tag laut Regel) sie ersetzt. */
    val exceptionOf: Pair<String, Day>? get() {
        val at = id.lastIndexOf('@')
        if (at <= 0) return null
        val rest = id.substring(at + 1)
        val day = Day.parse(rest)?.takeIf { rest.length == 10 && it.iso == rest } ?: return null
        return id.substring(0, at) to day
    }
    val isException get() = exceptionOf != null
    /** Eine Ausnahme ohne Beginn: Das Vorkommen fällt aus. */
    val isCancelled get() = isException && start.isEmpty()

    /** Das Vorkommen am Tag `day` als einzelner Termin: Beginn `day`, gleiche Dauer, gleiche Regel (für die Anzeige). */
    fun occurrence(day: Day): DogEvent {
        val s = startDay; val last = endDay
        return copy(start = day.iso, end = if (s != null && last != null && last > s) day.addingDays(s.daysUntil(last)).iso else "")
    }

    /** Die Absage des Vorkommens `day` dieser Serie. Der Titel bleibt, damit „Neu im Rudel“ sagen kann, worum es geht. */
    fun cancellation(day: Day) = DogEvent(id = exceptionID(id, day), title = title)

    companion object {
        const val KIND = "event"
        /** Die Kennung der Ausnahme für das Vorkommen der Serie `series` am Tag `day`. */
        fun exceptionID(series: String, day: Day) = "$series@${day.iso}"
        /** Kennung im Format der Web-App: `evt_<Zeit base36><5 Zeichen>`. */
        fun newID(prefix: String = "evt"): String {
            val t = System.currentTimeMillis().toString(36)
            val r = (1..5).map { "abcdefghijklmnopqrstuvwxyz0123456789".random() }.joinToString("")
            return "${prefix}_$t$r"
        }
    }
}
