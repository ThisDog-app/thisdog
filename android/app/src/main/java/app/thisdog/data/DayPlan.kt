package app.thisdog.data

import app.thisdog.i18n.L
import app.thisdog.model.*

/**
 * Der Tag eines Hundes als Abhakliste (wie DayPlan.swift), rein berechnet aus seinem Speicher: Mahlzeiten aus der
 * Übergabe (ohne Plan eine Zeile „Füttern“ mit Zähler), Gaben der laufenden Medikamente, die Runde und was an
 * Impfung oder Entwurmung bis heute fällig ist. Dazu die Termine von heute, die ich (`me`) übernehme – nur als Hinweis,
 * abhaken lassen sie sich nicht.
 */
class DayPlan(private val store: DogStore, val day: Day = Day.today(), private val me: Int? = null) {
    enum class Kind { MEAL, FEED, MED, WALK, DUE, TAKE }

    /**
     * Eine Zeile. `care` ist der Datensatz, den Abhaken schreibt (bei Mahlzeit und Gabe), `doneAt`/`doneBy` sagen,
     * wann und von wem (null = ich). `count`: Fütterungen ohne Plan oder Runden heute. `eventID`/`occurrence`: der
     * übernommene Termin, den Antippen öffnet.
     */
    data class Row(
        val id: String, val kind: Kind, val title: String, val detail: String, val done: Boolean,
        val doneAt: Double? = null, val doneBy: Int? = null, val care: Care? = null, val dueID: String? = null, val count: Int = 0,
        val eventID: String? = null, val occurrence: Day? = null,
    )

    private val todayCares get() = store.cares.filter { it.d == day.iso }

    /** Die Fütterungen des Tages (laut Plan und zusätzlich), älteste zuerst – für die Liste und die Rückfragen. */
    val fed: List<Care> get() = todayCares.filter { !it.isMed }.sortedBy { it.at }

    val rows: List<Row> by lazy {
        val out = mutableListOf<Row>()
        val meals = store.handover.sortedMeals
        val keys = store.handover.mealKeys
        if (meals.isNotEmpty()) for ((index, meal) in meals) {
            val fresh = Care.mealID(day, keys[index])
            // Abgehakt mit der neuen Kennung – oder noch mit der alten (Position), von einer älteren App.
            val c = store.care(fresh) ?: store.care(Care.legacyMealID(day, index))
            val id = c?.id ?: fresh
            out += Row(id, Kind.MEAL, meal.time.ifEmpty { L.t("Mahlzeit") }, meal.amount, c != null, c?.at, c?.let { store.changer(Care.KIND, it.id) },
                care = Care(fresh, day.iso, Care.FEED, meal.time))
        } else {
            val fed = this.fed
            val last = fed.lastOrNull()
            out += Row("feed", Kind.FEED, L.t("Füttern"), if (fed.isEmpty()) "" else if (fed.size == 1) L.t("Einmal gefüttert") else L.t("%1\$s-mal gefüttert", fed.size),
                fed.isNotEmpty(), last?.at, last?.let { store.changer(Care.KIND, it.id) }, count = fed.size)
        }
        for (m in store.meds.filter { it.runs(day) }.sortedBy { it.name }) for (slot in m.times.sorted()) {
            val id = Care.medID(day, m.id, slot)
            val c = store.care(id)
            out += Row(id, Kind.MED, m.title, slot, c != null, c?.at, c?.let { store.changer(Care.KIND, it.id) },
                care = Care(id, day.iso, Care.MED, slot, medID = m.id))
        }
        val walks = store.walks.filter { it.day == day }.sortedBy { it.start }
        val minutes = Math.round(walks.sumOf { it.seconds } / 60).toInt()
        val lastWalk = walks.lastOrNull()
        out += Row("walk", Kind.WALK, L.t("Runde"),
            if (walks.isEmpty()) "" else if (walks.size == 1) L.t("Eine Runde, %1\$s Min.", minutes) else L.t("%1\$s Runden, %2\$s Min.", walks.size, minutes),
            walks.isNotEmpty(), lastWalk?.end, lastWalk?.let { store.changer(Walk.KIND, it.id) }, count = walks.size)
        // Übernommen: Die Zuständigkeit hängt am Beginn des Vorkommens; mehrtägige zählen an jedem ihrer Tage.
        // Bei einzeln verschobenen Vorkommen hängt sie am Tag laut Regel (`occurrenceDay`).
        if (me != null) for (e in CalendarBuilder.expand(store.events, day)) {
            val id = e.eventID ?: continue
            if (!e.covers(day) || store.take(id, e.occurrenceDay)?.who != me) continue
            out += Row("take_${Take.id(id, e.occurrenceDay)}", Kind.TAKE, EventTalk.planTitle(e.plainTitle, if (e.start == day) e.time else ""), "", false,
                eventID = id, occurrence = e.occurrenceDay)
        }
        for (d in store.dues.filter { it.id in store.markableDueIds && it.due <= day }) {
            val n = d.due.daysUntil(day)
            out += Row(d.id, Kind.DUE, d.title, if (n == 0) L.t("%1\$s, heute fällig", d.kind) else if (n == 1) L.t("%1\$s, seit gestern fällig", d.kind) else L.t("%1\$s, seit %2\$s Tagen fällig", d.kind, n), false, dueID = d.id)
        }
        out
    }

    val meals get() = rows.filter { it.kind == Kind.MEAL }
    // Übernommene Termine sind nur ein Hinweis: offen oder erledigt sind sie nie.
    val open get() = rows.count { !it.done && it.kind != Kind.TAKE }
    val doneCount get() = rows.count { it.done }

    /** Für „Alle Hunde heute“: „1 von 2 Mahlzeiten · 1 Runde · Medikament offen“. */
    val summary: String get() {
        val parts = mutableListOf<String>()
        val meals = this.meals
        if (meals.size == 1) parts += if (meals[0].done) L.t("Mahlzeit gegeben") else L.t("Mahlzeit offen")
        else if (meals.isNotEmpty()) parts += L.t("%1\$s von %2\$s Mahlzeiten", meals.count { it.done }, meals.size)
        else rows.firstOrNull { it.kind == Kind.FEED }?.let { parts += if (it.count == 0) L.t("noch nicht gefüttert") else if (it.count == 1) L.t("einmal gefüttert") else L.t("%1\$s-mal gefüttert", it.count) }
        val walks = rows.firstOrNull { it.kind == Kind.WALK }?.count ?: 0
        parts += if (walks == 0) L.t("keine Runde") else if (walks == 1) L.t("1 Runde") else L.t("%1\$s Runden", walks)
        val meds = rows.filter { it.kind == Kind.MED }
        if (meds.isNotEmpty()) parts += if (meds.all { it.done }) L.t("Medikament gegeben") else L.t("Medikament offen")
        rows.count { it.kind == Kind.DUE }.takeIf { it > 0 }?.let { parts += L.t("%1\$s fällig", it) }
        return parts.joinToString(" · ")
    }

    companion object {
        /**
         * Die Gaben der nächsten Tage für die Erinnerungen: Tag, Medikament, Uhrzeit, Kennung des care-Datensatzes.
         * Was schon gegeben ist, fehlt.
         */
        data class Dose(val day: Day, val med: Medication, val slot: String, val careID: String)

        fun doses(store: DogStore, from: Day, days: Int): List<Dose> = (0 until days).flatMap { i ->
            val d = from.addingDays(i)
            store.meds.filter { it.runs(d) }.flatMap { m -> m.times.map { t -> Dose(d, m, t, Care.medID(d, m.id, t)) } }
        }.filter { store.care(it.careID) == null }.sortedWith(compareBy({ it.day }, { it.slot }))
    }
}
