package app.thisdog.model

import app.thisdog.data.Member
import app.thisdog.i18n.L
import java.time.Instant
import java.time.ZoneId
import java.time.temporal.ChronoUnit

/** „Zuletzt aktiv“ und doppelte Mitglieder im Rudel (KONTO.md, wie auf iOS). */
object PackMembers {
    /**
     * „gerade aktiv“, „heute aktiv“, „gestern aktiv“, „vor 3 Tagen aktiv“, „seit über einem Monat nicht aktiv“,
     * „noch nie aktiv“ – klein geschrieben, damit es auch mitten im Satz steht („Das ältere Konto war …“).
     * Tage nach Kalender, nicht nach 24 Stunden: Wer gestern Abend da war, war „gestern“ aktiv.
     */
    fun lastSeenText(lastSeenAt: Long?, now: Instant = Instant.now(), zone: ZoneId = ZoneId.systemDefault()): String {
        val seen = Instant.ofEpochSecond(lastSeenAt ?: return L.t("noch nie aktiv"))
        if (ChronoUnit.MINUTES.between(seen, now) < 30) return L.t("gerade aktiv")
        val days = ChronoUnit.DAYS.between(seen.atZone(zone).toLocalDate(), now.atZone(zone).toLocalDate())
        return when {
            days <= 0 -> L.t("heute aktiv")
            days == 1L -> L.t("gestern aktiv")
            days <= 30 -> L.t("vor %1\$d Tagen aktiv", days.toInt())
            else -> L.t("seit über einem Monat nicht aktiv")
        }
    }

    /**
     * Der Namenskern: erstes Wort, nur Buchstaben und Ziffern, klein („Andreas 🐶🐾“ → „andreas“). Null, wenn nichts
     * übrig bleibt oder es der Standardname „Rudelmitglied“ ist – den tragen viele, das ist kein Hinweis auf dieselbe Person.
     */
    fun nameCore(name: String): String? {
        val first = name.trim().split(Regex("\\s+")).firstOrNull().orEmpty()
        val core = first.filter { it.isLetterOrDigit() }.lowercase()
        return core.takeIf { it.isNotEmpty() && it != "rudelmitglied" }
    }

    /** Zwei Konten mit demselben Namenskern; `older` ist das, das wohl weg kann. */
    data class Duplicate(val older: Member, val newer: Member)

    /**
     * Je Namenskern mit mehreren Mitgliedern (ohne einen selbst) das ältere Konto: das länger nicht aktive (nie aktiv
     * zählt als am ältesten), bei Gleichstand das früher beigetretene. Meist ein altes Telefon oder eine Neuinstallation.
     */
    fun duplicates(members: List<Member>, me: Int?): List<Duplicate> =
        members.filter { it.id != me }.groupBy { nameCore(it.name) }.filterKeys { it != null }.values
            .filter { it.size >= 2 }
            .map { group ->
                val sorted = group.sortedWith(compareBy<Member>({ it.lastSeenAt ?: Long.MIN_VALUE }, { it.joinedAt }, { it.id }))
                Duplicate(sorted.first(), sorted.last())
            }
}
