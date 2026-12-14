package app.thisdog.data

import app.thisdog.i18n.L
import app.thisdog.model.*
import java.time.Instant
import java.time.ZoneId

/**
 * Versorgung abhaken, ohne zu gängeln: Rückfragen nur, wenn ein Eintrag unwahrscheinlich ist (Mahlzeit oder Gabe noch
 * weit hin, gerade erst gefüttert, schon so oft wie geplant). Jeder Eintrag weckt das Rudel mit einer Mitteilung – Spaß-
 * und Testeinträge sollen gar nicht erst entstehen. Dazu, wer welchen Eintrag ändern darf, und der Verlauf. Alles rein
 * berechnet, damit es sich ohne Gerät prüfen lässt; `now` in Millisekunden seit 1970.
 */
object CareCheck {
    /** Ab so viel Vorlauf fragt die App bei Mahlzeit und Gabe nach. */
    const val EARLY_MS = 3 * 3600_000.0
    /** Wer innerhalb dieser Zeit noch einmal füttert, wird gefragt. */
    const val RECENT_MS = 2 * 3600_000.0
    /** Ohne Mahlzeiten-Plan gelten drei Fütterungen am Tag als üblich. */
    const val DEFAULT_MEALS = 3
    /** So lange steht „Rückgängig“ unten; so lange wartet auch der Abgleich (siehe Account.scheduleSync). */
    const val UNDO_MS = 6000L
    /** Der Verlauf reicht so viele Tage zurück (heute eingeschlossen). */
    const val HISTORY_DAYS = 14

    private val zone get() = ZoneId.systemDefault()

    /** Wer einen Eintrag gemacht hat, so wie Rückfrage und Detailblatt es sagen. */
    sealed interface Who {
        object Me : Who
        data class Other(val name: String) : Who
        /** Allein ohne Rudel – dann ist „von dir“ überflüssig. */
        object Nobody : Who
    }

    /** „07:12“ – die Uhrzeit, wie sie in Rückfragen und im Detailblatt steht. */
    fun clock(ms: Double): String = Instant.ofEpochMilli(ms.toLong()).atZone(zone).toLocalTime().let { "%02d:%02d".format(it.hour, it.minute) }

    /** Ein Zeitpunkt am Tag `day` um „HH:mm“ (null, wenn die Uhrzeit nicht stimmt). */
    fun at(day: Day, slot: String): Double? = app.thisdog.system.Reminders.clock(slot.trim())
        ?.let { (h, m) -> day.date.atTime(h, m).atZone(zone).toInstant().toEpochMilli().toDouble() }

    /**
     * Mahlzeit oder Gabe mehr als drei Stunden vor ihrer Uhrzeit: „Die Mahlzeit um 18:00 ist erst in 10 Std. Schon jetzt
     * eintragen?“ bzw. „Rimadyl um 08:00 ist erst in 4 Std. dran. …“ (`med`: Name und Dosis). Sonst null – dann wird
     * gleich abgehakt.
     */
    fun early(care: Care, now: Double, med: String? = null): String? {
        val day = Day.parse(care.d) ?: return null
        val due = at(day, care.slot) ?: return null
        val ahead = due - now
        if (ahead <= EARLY_MS) return null
        val hours = Math.round(ahead / 3600_000).toInt()
        return if (care.isMed) L.t("%1\$s um %2\$s ist erst in %3\$s Std. dran. Schon jetzt eintragen?", med ?: L.t("Medikament"), care.slot, hours)
        else L.t("Die Mahlzeit um %1\$s ist erst in %2\$s Std. Schon jetzt eintragen?", care.slot, hours)
    }

    /**
     * Füttern ohne Plan oder zusätzlich: Gab es vor weniger als zwei Stunden schon eine Fütterung, nennt die Frage wann
     * und wer. Sonst, wenn heute schon so oft gefüttert wurde wie Mahlzeiten geplant sind (ohne Plan drei), die Zahl.
     * `fed`: die Fütterungen von heute (laut Plan und zusätzlich).
     */
    fun extraFeed(fed: List<Care>, planned: Int, now: Double, dog: String, who: (Care) -> Who): String? {
        val feeds = fed.filter { !it.isMed }
        val last = feeds.filter { it.at > 0 && it.at <= now }.maxByOrNull { it.at }
        if (last != null && now - last.at < RECENT_MS) {
            val t = clock(last.at)
            return when (val w = who(last)) {
                is Who.Other -> L.t("%1\$s wurde schon um %2\$s von %3\$s gefüttert. Noch einmal?", dog, t, w.name)
                Who.Me -> L.t("%1\$s wurde schon um %2\$s von dir gefüttert. Noch einmal?", dog, t)
                Who.Nobody -> L.t("%1\$s wurde schon um %2\$s gefüttert. Noch einmal?", dog, t)
            }
        }
        val usual = if (planned > 0) planned else DEFAULT_MEALS
        if (feeds.size >= usual) return L.t("Heute schon %1\$s× gefüttert. Wirklich noch einmal?", feeds.size)
        return null
    }

    /** Ändern und löschen: eigene Einträge immer, fremde nur Besitzer:innen. `by`: wer ihn geschrieben hat (null = ich). */
    fun canEdit(by: Int?, me: Int?, isOwner: Boolean): Boolean = by == null || by == me || isOwner

    /**
     * Der Verlauf: die Versorgung der letzten 14 Tage bis heute, nach Tagen gruppiert, neuester Tag zuerst; innerhalb
     * eines Tages nach Uhrzeit – so liest man ihn wie den Plan.
     */
    fun history(cares: List<Care>, today: Day = Day.today(), days: Int = HISTORY_DAYS): List<Pair<Day, List<Care>>> {
        val from = today.addingDays(-(days - 1))
        return cares.mapNotNull { c -> Day.parse(c.d)?.takeIf { it in from..today }?.let { it to c } }
            .groupBy({ it.first }, { it.second })
            .toSortedMap(compareByDescending { it })
            .map { (d, list) -> d to list.sortedWith(compareBy<Care> { it.at }.thenBy { it.id }) }
    }

    /** Die neue Uhrzeit eines Eintrags: derselbe Tag, die gewählte Uhrzeit. */
    fun retimed(care: Care, hour: Int, minute: Int): Care {
        val day = Day.parse(care.d) ?: Day.today()
        return care.copy(at = day.date.atTime(hour, minute).atZone(zone).toInstant().toEpochMilli().toDouble())
    }

    /** Kopf des Detailblatts: „Gefüttert um 07:12 von Andreas“, „Gegeben um 08:04 von dir“. */
    fun headline(care: Care, who: Who): String {
        val t = clock(care.at)
        return when (who) {
            is Who.Other -> if (care.isMed) L.t("Gegeben um %1\$s von %2\$s", t, who.name) else L.t("Gefüttert um %1\$s von %2\$s", t, who.name)
            Who.Me -> if (care.isMed) L.t("Gegeben um %1\$s von dir", t) else L.t("Gefüttert um %1\$s von dir", t)
            Who.Nobody -> if (care.isMed) L.t("Gegeben um %1\$s", t) else L.t("Gefüttert um %1\$s", t)
        }
    }

    /** Menge laut Plan bzw. Dosis des Medikaments – leer, wenn es keine gibt (Füttern ohne Plan). */
    fun amount(care: Care, store: DogStore): String {
        if (care.isMed) return store.meds.firstOrNull { it.id == care.medID }?.dose.orEmpty()
        if (care.slot.isEmpty()) return ""
        return store.handover.meals.firstOrNull { it.time == care.slot }?.amount.orEmpty()
    }
}
