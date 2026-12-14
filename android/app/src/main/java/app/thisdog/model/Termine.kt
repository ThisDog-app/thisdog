package app.thisdog.model

import app.thisdog.i18n.L
import java.time.Instant
import java.time.ZoneId
import kotlinx.serialization.Serializable

/**
 * Wer übernimmt (Art „take“): die Zuständigkeit für genau ein Vorkommen eines Termins. Ein eigener Datensatz statt eines
 * Felds am Termin – so überschreibt niemand beim Übernehmen den Termin eines anderen, und Hundesitter:innen dürfen es auch bei
 * „nur das Nötige“. Die Kennung ist fest (`<eventID>@<Tag>`): Tippen zwei gleichzeitig „Ich übernehme“, fallen sie
 * zusammen, der jüngere gewinnt. „Niemand“ heißt löschen.
 */
@Serializable
data class Take(
    override val id: String,
    val eventID: String = "",
    /** Der Tag des Vorkommens „JJJJ-MM-TT“; bei einmaligen Terminen der Beginn. */
    val d: String = "",
    /** Konto-ID der Person, die übernimmt (aus `pack.members`). */
    val who: Int = 0,
    override val u: Double = 0.0,
) : SyncedItem {
    override fun stamped(u: Double) = copy(u = u)
    val day get() = Day.parse(d)

    companion object {
        const val KIND = "take"
        fun id(eventID: String, day: Day) = "$eventID@${day.iso}"
    }
}

/**
 * Ein Kommentar am Termin (Art „comment“). Wer ihn geschrieben hat, steht nicht darin, sondern kommt aus dem Abgleich
 * (`changedBy`; null = ich). Bearbeiten gibt es nicht, löschen nur der Autor.
 */
@Serializable
data class EventComment(
    override val id: String = newHealthID("cmt"),
    val eventID: String = "",
    /** Das Vorkommen „JJJJ-MM-TT“, an dem kommentiert wurde; leer = für die ganze Serie. */
    val d: String = "",
    val text: String = "",
    /** Wann geschrieben, in Millisekunden seit 1970. */
    val at: Double = 0.0,
    override val u: Double = 0.0,
) : SyncedItem {
    override fun stamped(u: Double) = copy(u = u)

    /**
     * Gehört er zu diesem Vorkommen? Bei einmaligen Terminen immer (verschiebt jemand den Termin, wandern die Kommentare
     * mit); bei Serien nur am eigenen Tag – ein leeres `d` gilt überall.
     */
    fun belongs(day: Day, series: Boolean) = !series || d.isEmpty() || d == day.iso

    companion object {
        const val KIND = "comment"
        const val MAX = 1000
    }
}

/** Die Texte rund um „Wer übernimmt?“ und Kommentare – hier, damit sie sich ohne Oberfläche prüfen lassen. */
object EventTalk {
    /** Ein angefangener Kommentar, der beim Schließen verloren ginge (nur Leerzeichen zählen nicht). */
    fun isPending(draft: String): Boolean = draft.isNotBlank()

    /** In der Meta-Zeile: „übernimmst du“ oder „übernimmt Andreas“; ohne bekannten Namen nichts. */
    fun takeMeta(mine: Boolean, name: String?): String? =
        if (mine) L.t("übernimmst du") else name?.let { L.t("übernimmt %1\$s", it) }

    /** Im Tagesplan: „Tierarzt 10:00 – du übernimmst“, ganztägig ohne Uhrzeit. */
    fun planTitle(title: String, time: String): String =
        L.t("%1\$s – du übernimmst", listOf(title, time).filter(String::isNotBlank).joinToString(" "))

    /** In der Erinnerung, wenn es jemand anderes ist. */
    fun reminderLine(name: String) = L.t("Übernimmt %1\$s", name)

    /** In „Neu im Rudel“. */
    fun newsTake(name: String, title: String) = L.t("%1\$s: übernimmt %2\$s", name, title)
    /** Hat jemand die Zuständigkeit einem anderen gegeben: „Andreas: Anna übernimmt Tierarzt“ bzw. „du übernimmst“. */
    fun newsTake(name: String, title: String, taker: String?) =
        if (taker == null) L.t("%1\$s: du übernimmst %2\$s", name, title) else L.t("%1\$s: %2\$s übernimmt %3\$s", name, taker, title)
    fun newsComment(name: String, text: String) = L.t("%1\$s: „%2\$s“", name, text.trim().lines().first())

    /** Unter „Wer übernimmt?“ bei Serien: „Do 20.11.“ */
    fun occurrence(d: Day) = "${Day.WEEKDAY_SHORT[d.weekdayFromMonday]} ${d.day}.${d.month}."

    /** Wann ein Kommentar geschrieben wurde: „heute 14:10“, „gestern 9:05“, sonst „Do 20.11., 14:10“ (wie auf iOS). */
    fun relative(at: Double, today: Day = Day.today(), zone: ZoneId = ZoneId.systemDefault()): String {
        val t = Instant.ofEpochMilli(at.toLong()).atZone(zone)
        val clock = CalendarEntry.clockText(t.hour to t.minute)
        return when (Day(t.toLocalDate()).daysUntil(today)) {
            0 -> L.t("heute %1\$s", clock)
            1 -> L.t("gestern %1\$s", clock)
            else -> "${occurrence(Day(t.toLocalDate()))}, $clock"
        }
    }
}
