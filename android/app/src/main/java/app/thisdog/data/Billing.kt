package app.thisdog.data

import app.thisdog.i18n.L
import app.thisdog.model.*
import java.time.YearMonth
import java.util.Locale

/**
 * Die Abrechnung für Hundesitter:innen (wie Billing.swift): lokal, nur für Hunde, die ich betreue, nur was ich gemacht habe.
 * Je Monat Runden (Anzahl, Minuten, km), Versorgungen und Betreuungstage; mit Stundensatz und Satz je Besuch eine Summe.
 *
 * Betreuungstage kommen aus dem Betreuungszeitraum; ohne Zeitraum zählt jeder Tag mit eigener Runde oder Versorgung.
 * Ein Besuch ist ein Betreuungstag. Betrag: Rundenminuten × Stundensatz + Betreuungstage × Satz je Besuch.
 */
class Billing(
    store: DogStore, val dog: String, val month: YearMonth, me: Int?, spans: List<Dogs.SitterSpan> = emptyList(),
    val hourly: Double? = null, val perVisit: Double? = null, today: Day = Day.today(),
) {

    private fun mine(by: Int?, me: Int?) = by == null || by == me
    private fun inMonth(d: Day) = d.year == month.year && d.month == month.monthValue

    val walks: List<Walk> = store.walks.filter { inMonth(it.day) && mine(store.changer(Walk.KIND, it.id), me) }.sortedBy { it.start }
    val cares: List<Care> = store.cares.filter { c -> Day.parse(c.d)?.let(::inMonth) == true && mine(store.changer(Care.KIND, c.id), me) }.sortedBy { it.at }
    val minutes: Int get() = walks.sumOf { Math.round(it.seconds / 60).toInt() }
    val km: Double get() = walks.sumOf { it.meters } / 1000

    /** Die Betreuungstage im Monat. */
    val days: List<Day> = run {
        val first = Day(month.year, month.monthValue, 1)
        // Nur bis heute: Tage in der Zukunft sind noch nicht betreut (L24).
        val last = minOf(Day(month.year, month.monthValue, month.lengthOfMonth()), today)
        val own = spans.filter { it.mine && (it.from != null || it.until != null) }
        if (own.isNotEmpty()) own.flatMap { s ->
            val a = maxOf(s.from ?: first, first); val b = minOf(s.until ?: last, last)
            if (a > b) emptyList() else (0..a.daysUntil(b)).map { a.addingDays(it) }
        }.distinct().sorted()
        else (walks.map { it.day } + cares.mapNotNull { Day.parse(it.d) }).distinct().sorted()
    }

    /** Die Zeilen der Tabelle: Runden, Mahlzeiten, Gaben und Betreuungstage, sortiert wie in `BillingCSV`. */
    val rows: List<BillingCSV.Row> get() {
        val out = mutableListOf<BillingCSV.Row>()
        for (w in walks) {
            val m = Math.round(w.seconds / 60).toInt()
            out += BillingCSV.Row(w.day, BillingCSV.Kind.WALK, m, w.meters, (hourly ?: 0.0) * m / 60)
        }
        for (c in cares) Day.parse(c.d)?.let { out += BillingCSV.Row(it, if (c.isMed) BillingCSV.Kind.MED else BillingCSV.Kind.FEED, 0, 0.0, 0.0) }
        for (d in days) out += BillingCSV.Row(d, BillingCSV.Kind.DAY, 0, 0.0, perVisit ?: 0.0)
        return BillingCSV.sorted(out)
    }

    val total: Double get() = (hourly ?: 0.0) * minutes / 60 + (perVisit ?: 0.0) * days.size

    /** Nur dieser Hund als Tabelle (Format: `BillingCSV`). */
    fun csv(): String = BillingCSV.text(listOf(dog to rows))

    companion object {
        /** Die Abrechnung aller Hunde als eine Tabelle mit einer Summenzeile am Ende (wie auf iOS). */
        fun csv(list: List<Billing>): String = BillingCSV.text(list.map { it.dog to it.rows })
        /** Der Dateiname, gleich auf iOS: „Abrechnung-2026-11.csv“. */
        fun fileName(month: YearMonth) = String.format(Locale.ROOT, "Abrechnung-%04d-%02d.csv", month.year, month.monthValue)
        /** „12,50“ oder „12.5“ → 12.5; leer oder ungültig → null. */
        fun amount(s: String): Double? = s.trim().replace(',', '.').toDoubleOrNull()?.takeIf { it >= 0 }
        fun money(v: Double) = String.format(L.locale, "%.2f €", v)
    }
}

/**
 * Das gemeinsame CSV-Format der Abrechnung – Zeichen für Zeichen gleich auf iOS (`BillingCSV` in Billing.swift),
 * geprüft auf beiden mit denselben Beispielen (`tests/gemeinsam/abrechnung.json`):
 *
 *     Datum;Hund;Art;Minuten;km;Betrag
 *     03.11.2026;Luna;Runde;30;1,50;6,00
 *     03.11.2026;Luna;Füttern;;;0,00
 *     03.11.2026;Luna;Betreuungstag;;;5,00
 *     Summe;;;30;1,50;11,00
 *
 * - Eine Zeile je Runde, Mahlzeit („Füttern“), Gabe („Medikament“) und Betreuungstag; je Hund ein Block, darin nach
 *   Tag, dann in dieser Reihenfolge der Arten, dann wie erfasst.
 * - Kopfzeile und Arten sind fest deutsch, Zahlen mit Komma und ohne Tausenderpunkt – unabhängig von der Sprache des
 *   Telefons, damit eine Tabellenvorlage immer passt.
 * - Minuten und km nur bei Runden, dort immer (auch „0“ und „0,00“ ohne aufgezeichnete Strecke); sonst leer.
 * - Gerundet wird jede Zeile auf zwei Stellen; die Summenzeile am Ende (für alle Hunde zusammen) addiert die gerundeten
 *   Werte, damit sie zur Summe der Spalte in der Tabelle passt.
 * - „;“ im Hundenamen wird zu „,“. Zeilenende „\n“, auch nach der letzten Zeile. Die Datei bekommt vorn ein BOM
 *   (`BOM`), damit Excel die Umlaute erkennt.
 */
object BillingCSV {
    const val HEADER = "Datum;Hund;Art;Minuten;km;Betrag"
    const val SUM = "Summe"
    /** Vor der Datei: das BOM für UTF-8. */
    const val BOM = "\uFEFF"

    /** Die Arten in der Reihenfolge, in der sie an einem Tag stehen; `key` ist der Schlüssel der Beispiele. */
    enum class Kind(val key: String, val csvLabel: String) {
        WALK("walk", "Runde"), FEED("feed", "Füttern"), MED("med", "Medikament"), DAY("day", "Betreuungstag");
        companion object { fun of(key: String) = entries.first { it.key == key } }
    }

    data class Row(val day: Day, val kind: Kind, val minutes: Int, val meters: Double, val amount: Double)

    /** Nach Tag und Art; Gleiches bleibt in der Reihenfolge, in der es kam (sortedWith ist stabil). */
    fun sorted(rows: List<Row>): List<Row> = rows.sortedWith(compareBy({ it.day }, { it.kind.ordinal }))

    /** Auf Hundertstel gerundet, halbe aufwärts (wie auf iOS). */
    fun hundredths(v: Double): Int = Math.round(v * 100).toInt()

    /** 1234 → „12,34“. */
    fun number(hundredths: Int) = "${hundredths / 100}," + String.format(Locale.ROOT, "%02d", hundredths % 100)

    fun date(d: Day) = String.format(Locale.ROOT, "%02d.%02d.%04d", d.day, d.month, d.year)

    fun text(blocks: List<Pair<String, List<Row>>>): String {
        val out = mutableListOf(HEADER)
        var minutes = 0; var km = 0; var amount = 0
        for ((dog, rows) in blocks) {
            val name = dog.replace(";", ",")
            for (r in sorted(rows)) {
                val walk = r.kind == Kind.WALK
                val k = if (walk) Math.round(r.meters / 10).toInt() else 0
                val a = hundredths(r.amount)
                if (walk) { minutes += r.minutes; km += k }
                amount += a
                out += listOf(date(r.day), name, r.kind.csvLabel, if (walk) "${r.minutes}" else "", if (walk) number(k) else "", number(a)).joinToString(";")
            }
        }
        out += listOf(SUM, "", "", "$minutes", number(km), number(amount)).joinToString(";")
        return out.joinToString("\n") + "\n"
    }
}
