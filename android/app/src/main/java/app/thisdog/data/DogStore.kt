package app.thisdog.data

import app.thisdog.i18n.L
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.thisdog.model.*
import java.io.File
import kotlinx.serialization.KSerializer
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/** Gemeinsame Einstellungen für JSON: unbekannte Felder (neuere Fassungen) stören nicht, Vorgaben werden geschrieben. */
val ThisDogJson = Json { ignoreUnknownKeys = true; encodeDefaults = true; explicitNulls = false; coerceInputValues = true }

/** Eine Art im Abgleich mit ihrem Format – wie `static kind` der Swift-Typen. */
class Kind<T : SyncedItem>(val name: String, val serializer: KSerializer<T>)

object Kinds {
    val event = Kind(DogEvent.KIND, DogEvent.serializer())
    val walk = Kind(Walk.KIND, Walk.serializer())
    val profile = Kind(DogProfile.KIND, DogProfile.serializer())
    val weight = Kind(WeightEntry.KIND, WeightEntry.serializer())
    val vaccination = Kind(Vaccination.KIND, Vaccination.serializer())
    val deworming = Kind(Deworming.KIND, Deworming.serializer())
    val medication = Kind(Medication.KIND, Medication.serializer())
    val settings = Kind(ToolSettings.KIND, ToolSettings.serializer())
    val favorite = Kind(FavoriteFood.KIND, FavoriteFood.serializer())
    val checks = Kind(TipChecks.KIND, TipChecks.serializer())
    val avatar = Kind(Avatar.KIND, Avatar.serializer())
    val friendKey = Kind(FriendKey.KIND, FriendKey.serializer())
    val checkIn = Kind(app.thisdog.gassi.CheckIn.KIND, app.thisdog.gassi.CheckIn.serializer())
    val note = Kind(HealthNote.KIND, HealthNote.serializer())
    val care = Kind(Care.KIND, Care.serializer())
    val handover = Kind(Handover.KIND, Handover.serializer())
    val heat = Kind(Heat.KIND, Heat.serializer())
    val doc = Kind(DogDoc.KIND, DogDoc.serializer())
    val report = Kind(Report.KIND, Report.serializer())
    val take = Kind(Take.KIND, Take.serializer())
    val comment = Kind(EventComment.KIND, EventComment.serializer())
    /** Im Feed: Reaktionen und Kommentare zu Berichten, Runden und Versorgung (`model/Feed.kt`). */
    val reaction = Kind(Reaction.KIND, Reaction.serializer())
    val reply = Kind(Reply.KIND, Reply.serializer())
    val all: List<Kind<out SyncedItem>> = listOf(event, walk, profile, weight, vaccination, deworming, medication, settings, favorite, checks, avatar, friendKey, checkIn, note,
        care, handover, heat, doc, report, take, comment, reaction, reply)
    fun byName(n: String) = all.firstOrNull { it.name == n }
}

/** Ein Datensatz im Abgleich – dasselbe Format wie auf iOS und auf dem Server. `payload == null` ist ein Grabstein. */
@Serializable
data class SyncRecord(val kind: String, val id: String, val updatedAt: Double, val by: Int? = null, val payload: JsonElement? = null)

/**
 * Die Daten eines Hundes auf diesem Gerät – genau ein Rudel –, mit derselben Abgleichs-Logik wie DogStore.swift:
 * das Jüngere gewinnt, Löschungen reisen als Grabsteine, offene Änderungen bleiben offen, bis der Server sie hat.
 * Wer mehrere Hunde hat (eigene, als Hundesitter:in), hat mehrere davon; `Dogs` hält sie zusammen.
 */
class DogStore(val file: File, private val now: () -> Double = { System.currentTimeMillis().toDouble() }) {
    /** Bleibt, solange es die Datei gibt – auch wenn der Hund das Rudel wechselt. */
    val id: String get() = file.name

    companion object {
        /** Was beim Beitreten dem Rudel den Vortritt lässt. */
        val YIELDING = setOf("${DogProfile.KIND}:profile", "${Avatar.KIND}:${Avatar.DOG}", "${ToolSettings.KIND}:settings", "${TipChecks.KIND}:checks")

        /** Die Kennung der Auffrischung zu `previous` – auf jedem Gerät dieselbe (wie iOS: `<alte Kennung>_n`). */
        @Suppress("UNUSED_PARAMETER")
        fun followID(prefix: String, previous: String): String = "${previous}_n"
    }

    var items by mutableStateOf<Map<String, Map<String, SyncedItem>>>(emptyMap()); private set
    var graves by mutableStateOf<Map<String, Double>>(emptyMap()); private set
    var packID by mutableStateOf<Int?>(null); private set
    var rev by mutableStateOf(0); private set
    var dirty by mutableStateOf<Set<String>>(emptySet()); private set
    var changedBy by mutableStateOf<Map<String, Int>>(emptyMap()); private set

    /** Nur bei Änderungen auf diesem Gerät – sie lösen einen Abgleich aus, eingehende nicht. */
    var onLocalChange: () -> Unit = {}

    /** Die Art der letzten Änderung auf diesem Gerät: Versorgung wartet länger auf den Abgleich (Rückgängig). */
    var lastLocalKind: String? = null; private set

    init { load() }

    // MARK: Lesen

    @Suppress("UNCHECKED_CAST")
    fun <T : SyncedItem> list(k: Kind<T>): List<T> = items[k.name]?.values?.map { it as T }.orEmpty()

    val events get() = list(Kinds.event)
    val walks get() = list(Kinds.walk)
    // Ältere Fassungen speicherten den Namen ungekürzt („Stella “ → „Stella s letzte Runde“).
    // Kommt das Profil per Abgleich ohne Gewicht (anderes Gerät, ältere Fassung), gilt das jüngste aus der Gewichtsliste –
    // sonst bat der Futter-Rechner um ein Gewicht, das längst eingetragen war.
    val profile get() = (list(Kinds.profile).firstOrNull() ?: DogProfile()).let { p ->
        p.copy(name = p.name.trim(), weightKg = p.weightKg ?: weights.maxByOrNull { it.d }?.kg)
    }
    val hasProfile get() = profile.name.isNotEmpty()
    val weights get() = list(Kinds.weight)
    val vaccinations get() = list(Kinds.vaccination)
    val dewormings get() = list(Kinds.deworming)
    val meds get() = list(Kinds.medication)
    val notes get() = list(Kinds.note)
    val settings get() = list(Kinds.settings).firstOrNull() ?: ToolSettings()
    val favorites get() = list(Kinds.favorite)
    val checks get() = list(Kinds.checks).firstOrNull() ?: TipChecks()
    val avatars get() = list(Kinds.avatar)
    val checkIns get() = list(Kinds.checkIn)
    val cares get() = list(Kinds.care)
    /** Der Übergabe-Steckbrief; ohne Datensatz ein leerer. */
    val handover get() = list(Kinds.handover).firstOrNull { it.id == Handover.ID } ?: Handover()
    val hasHandover get() = list(Kinds.handover).any { it.id == Handover.ID }
    val heats get() = list(Kinds.heat)
    val docs get() = list(Kinds.doc)
    val reports get() = list(Kinds.report)
    val takes get() = list(Kinds.take)
    val comments get() = list(Kinds.comment)
    val reactions get() = list(Kinds.reaction)
    val replies get() = list(Kinds.reply)
    fun event(id: String) = events.firstOrNull { it.id == id }
    fun care(id: String) = items[Care.KIND]?.get(id) as Care?

    /** Läufigkeit gibt es nur bei Hündinnen. */
    val tracksHeat get() = profile.sex == "f"

    /** Läufigkeiten (nur bei Hündinnen) als Zeiträume im Kalender. */
    fun heatEntries(today: Day = Day.today()): List<CalendarEntry> = if (tracksHeat) HeatForecast.entries(heats, today) else emptyList()

    /** Was nur zu diesem Hund gehört: Termine, Geburtstag, Fälligkeiten, Läufigkeit – ohne die Hinweise für alle. */
    val ownEntries: List<CalendarEntry> get() = CalendarBuilder.all(events, emptyList()) + CalendarBuilder.dogEntries(profile, dues) + heatEntries()

    /**
     * Nichts eingetragen: kein Name, keine Termine, Runden, Gesundheitsdaten, Versorgung, Berichte oder Dokumente.
     * Zuständigkeiten und Kommentare zählen nicht: Ohne ihre Termine zeigt sie die App nirgends an.
     */
    val isEmpty: Boolean get() = !hasProfile && events.isEmpty() && walks.isEmpty() && weights.isEmpty() && vaccinations.isEmpty() &&
        dewormings.isEmpty() && meds.isEmpty() && notes.isEmpty() && checkIns.isEmpty() &&
        cares.isEmpty() && reports.isEmpty() && docs.isEmpty() && heats.isEmpty()
    fun friendKey(invite: String) = list(Kinds.friendKey).firstOrNull { it.id == invite }

    /** Was in den Gesundheitsdaten fällig wird, aufsteigend. */
    val dues: List<HealthDue> get() {
        val out = mutableListOf<HealthDue>()
        for (v in vaccinations) Day.parse(v.next)?.let { out += HealthDue("due_${v.id}", v.name.ifEmpty { L.t("Impfung") }, L.t("Impfung"), Day.parse(v.date), it) }
        for (d in dewormings) Day.parse(d.next)?.let { out += HealthDue("due_${d.id}", d.product.ifEmpty { L.t("Entwurmung") }, L.t("Entwurmung"), Day.parse(d.date), it) }
        for (m in meds) Day.parse(m.to)?.let { out += HealthDue("due_${m.id}", m.name.ifEmpty { L.t("Medikament") }, L.t("Medikament endet"), Day.parse(m.from), it) }
        return out.sortedBy { it.due }
    }

    /** Fälligkeiten, die sich abhaken lassen (Impfung, Entwurmung). */
    val markableDueIds: Set<String> get() =
        (vaccinations.filter { it.next.isNotEmpty() }.map { "due_${it.id}" } + dewormings.filter { it.next.isNotEmpty() }.map { "due_${it.id}" }).toSet()

    /** Abhaken lässt sich, was sich wiederholt und in den nächsten zwei Wochen fällig ist oder überfällig. */
    fun canMarkDone(due: HealthDue, today: Day = Day.today()) = due.id in markableDueIds && today.daysUntil(due.due) <= 14

    /**
     * Impfung oder Entwurmung erledigt: ein neuer Eintrag von heute, der im bisherigen Abstand wieder fällig wird
     * (ohne bekannten Abstand: Impfung nach einem Jahr, Entwurmung nach drei Monaten). Der alte bleibt als Verlauf.
     */
    fun markDone(dueId: String, today: Day = Day.today()): Boolean {
        fun next(date: String, due: String, fallback: Day): String {
            val a = Day.parse(date); val b = Day.parse(due)
            return if (a != null && b != null && a < b) today.addingDays(a.daysUntil(b)).iso else fallback.iso
        }
        // Nur, was noch fällig ist: Ein zweiter Tipp (doppelt getippt, zwei im Rudel) legte sonst eine zweite Auffrischung an.
        // Die Kennung der Auffrischung folgt aus der des Vorgängers: Haken zwei Geräte offline ab, bleibt es eine.
        vaccinations.firstOrNull { "due_${it.id}" == dueId && it.next.isNotEmpty() }?.let { v ->
            save(v.copy(next = ""))
            save(Vaccination(followID("vaccinations", v.id), v.name, today.iso, next(v.date, v.next, today.addingYears(1))))
            lastDone = DoneUndo(v, null, followID("vaccinations", v.id))
            return true
        }
        dewormings.firstOrNull { "due_${it.id}" == dueId && it.next.isNotEmpty() }?.let { d ->
            save(d.copy(next = ""))
            save(Deworming(followID("deworming", d.id), d.product, today.iso, next(d.date, d.next, today.addingMonths(3))))
            lastDone = DoneUndo(null, d, followID("deworming", d.id))
            return true
        }
        return false
    }

    private class DoneUndo(val vaccination: Vaccination?, val deworming: Deworming?, val created: String)
    private var lastDone: DoneUndo? = null

    /** „Rückgängig“ nach „Erledigt“: die Auffrischung weg, die alte Fälligkeit wieder da. */
    fun undoMarkDone() {
        val u = lastDone ?: return
        lastDone = null
        u.vaccination?.let { remove(Kinds.vaccination, u.created); save(it) }
        u.deworming?.let { remove(Kinds.deworming, u.created); save(it) }
    }

    /** Ein Gewichtseintrag weg (vertippt); das Profil folgt dem dann jüngsten. */
    fun deleteWeight(day: String) {
        remove(Kinds.weight, day)
        val latest = weights.maxByOrNull { it.d }
        if (latest?.kg != profile.weightKg) save(profile.copy(weightKg = latest?.kg))
    }

    fun changer(kind: String, id: String) = changedBy["$kind:$id"]

    // MARK: Schreiben

    fun <T : SyncedItem> upsert(k: Kind<T>, item: T) {
        val e = item.stamped(now())
        items = items + (k.name to (items[k.name].orEmpty() + (e.id to e)))
        val key = "${k.name}:${e.id}"
        graves = graves - key; dirty = dirty + key; changedBy = changedBy - key
        lastLocalKind = k.name
        persist(); onLocalChange()
    }

    fun remove(k: Kind<*>, id: String) {
        items = items + (k.name to (items[k.name].orEmpty() - id))
        val key = "${k.name}:$id"
        graves = graves + (key to now()); dirty = dirty + key
        lastLocalKind = k.name
        persist(); onLocalChange()
    }

    fun save(e: DogEvent) = upsert(Kinds.event, e)
    fun deleteEvent(id: String) = remove(Kinds.event, id)

    // MARK: Serien: ein Vorkommen, alle folgenden, alle (wie DogStore.swift)

    /** Die Ausnahmen einer Serie: abgesagte und einzeln geänderte Vorkommen. */
    fun exceptions(series: DogEvent) = events.filter { it.exceptionOf?.first == series.id }

    /** Die Ausnahme für das Vorkommen `day` (Tag laut Regel), falls es eine gibt. */
    fun exception(series: DogEvent, day: Day) = event(DogEvent.exceptionID(series.id, day))

    /** Wie das Vorkommen `day` der Serie gerade aussieht: einzeln geändert oder so, wie die Regel es vorgibt. */
    fun shown(series: DogEvent, day: Day): DogEvent = exception(series, day)?.takeIf { !it.isCancelled } ?: series.occurrence(day)

    /** „Nur dieser Termin“: Das Vorkommen `day` bekommt die Daten von `edited` (Tag, Uhrzeit, Titel, Notiz). */
    fun saveOccurrence(edited: DogEvent, series: DogEvent, day: Day) =
        upsert(Kinds.event, edited.copy(id = DogEvent.exceptionID(series.id, day), repetition = "", repeatUntil = ""))

    /** „Nur diesen Termin absagen“. Übernahme und Kommentare bleiben liegen (ohne Vorkommen zeigt sie niemand). */
    fun cancelOccurrence(series: DogEvent, day: Day) = upsert(Kinds.event, series.cancellation(day))

    /**
     * „Dieser und alle folgenden“: Die Serie endet am Tag davor, ab `day` gilt eine neue mit den Daten von `edited`.
     * Übernahmen, Kommentare und Ausnahmen ab `day` ziehen mit (um so viele Tage, wie der Beginn verschoben wurde).
     * Am ersten Vorkommen ist das dasselbe wie „Alle Termine“.
     */
    fun saveFollowing(edited: DogEvent, series: DogEvent, day: Day) {
        val first = series.startDay
        if (first == null || day <= first) return saveAll(edited, series, day)
        exception(series, day)?.let { remove(Kinds.event, it.id) }
        val next = edited.copy(id = DogEvent.newID())
        upsert(Kinds.event, series.copy(repeatUntil = day.addingDays(-1).iso))
        upsert(Kinds.event, next)
        moveTalk(series.id, next.id, day, day.daysUntil(next.startDay ?: day))
    }

    /**
     * „Alle Termine“: Die ganze Serie bekommt die Daten von `edited`; wurde das Vorkommen `day` verschoben, wandert der
     * Beginn der Serie um dieselben Tage (und mit ihm Übernahmen, Kommentare und Ausnahmen).
     */
    fun saveAll(edited: DogEvent, series: DogEvent, day: Day) {
        exception(series, day)?.let { remove(Kinds.event, it.id) }
        val shift = day.daysUntil(edited.startDay ?: day)
        var all = edited.copy(id = series.id)
        val s = series.startDay; val e = edited.startDay
        if (s != null && e != null) {
            val begin = s.addingDays(shift)
            all = all.copy(start = begin.iso, end = edited.endDay?.takeIf { it > e }?.let { begin.addingDays(e.daysUntil(it)).iso } ?: "")
        }
        upsert(Kinds.event, all)
        if (shift != 0 && s != null) moveTalk(series.id, series.id, s, shift)
    }

    /** „Dieser und alle folgenden“ löschen: Die Serie endet am Tag davor. Am ersten Vorkommen: die ganze Serie. */
    fun deleteFollowing(series: DogEvent, day: Day) {
        val first = series.startDay
        if (first == null || day <= first) return deleteSeries(series)
        upsert(Kinds.event, series.copy(repeatUntil = day.addingDays(-1).iso))
        for (x in exceptions(series)) if ((x.exceptionOf?.second ?: day) >= day) remove(Kinds.event, x.id)
    }

    /** Die ganze Serie samt ihren Ausnahmen löschen. */
    fun deleteSeries(series: DogEvent) {
        for (x in exceptions(series)) remove(Kinds.event, x.id)
        remove(Kinds.event, series.id)
    }

    /**
     * Übernahmen, Kommentare und Ausnahmen der Serie `from` ab dem Tag `since` an die Serie `to` hängen, ihre Tage um
     * `shift` verschoben. Kommentare für die ganze Serie (ohne Tag) bleiben, wo sie sind.
     */
    private fun moveTalk(from: String, to: String, since: Day, shift: Int) {
        if (from == to && shift == 0) return
        for (t in takes) {
            val d = t.day ?: continue
            if (t.eventID != from || d < since) continue
            remove(Kinds.take, t.id)
            val moved = d.addingDays(shift)
            upsert(Kinds.take, Take(Take.id(to, moved), to, moved.iso, t.who))
        }
        for (c in comments) {
            val d = Day.parse(c.d) ?: continue
            if (c.eventID != from || d < since) continue
            upsert(Kinds.comment, c.copy(eventID = to, d = d.addingDays(shift).iso))
        }
        for (x in events) {
            val (series, d) = x.exceptionOf ?: continue
            if (series != from || d < since) continue
            remove(Kinds.event, x.id)
            upsert(Kinds.event, x.copy(id = DogEvent.exceptionID(to, d.addingDays(shift))))
        }
    }
    fun save(w: Walk) = upsert(Kinds.walk, w)
    fun deleteWalk(id: String) = remove(Kinds.walk, id)

    /** Eine Runde, die auch dieser Hund mitgelaufen ist: dieselbe Kennung, damit die Listen sie nur einmal zeigen. */
    fun adopt(w: Walk) { if (walks.none { it.id == w.id }) save(w) }
    fun save(p: DogProfile) = upsert(Kinds.profile, p)
    fun save(v: Vaccination) = upsert(Kinds.vaccination, v)
    fun save(d: Deworming) = upsert(Kinds.deworming, d)
    fun save(m: Medication) = upsert(Kinds.medication, m)
    fun save(n: HealthNote) = upsert(Kinds.note, n)
    fun deleteNote(id: String) = remove(Kinds.note, id)
    fun save(t: ToolSettings) = upsert(Kinds.settings, t)
    fun save(c: Care) = upsert(Kinds.care, c)
    fun deleteCare(id: String) = remove(Kinds.care, id)
    fun save(h: Handover) = upsert(Kinds.handover, h.copy(id = Handover.ID))
    fun save(h: Heat) = upsert(Kinds.heat, h)
    fun deleteHeat(id: String) = remove(Kinds.heat, id)
    fun save(d: DogDoc) = upsert(Kinds.doc, d)
    fun deleteDoc(id: String) = remove(Kinds.doc, id)
    fun save(r: Report) = upsert(Kinds.report, r)
    fun deleteReport(id: String) = remove(Kinds.report, id)

    // MARK: Wer übernimmt, Kommentare

    /** Wer das Vorkommen am Tag `day` übernimmt; null, wenn niemand. */
    fun take(eventID: String, day: Day): Take? = items[Take.KIND]?.get(Take.id(eventID, day)) as Take?
        // Ein einmaliger Termin, der verschoben wurde: Die Übernahme hängt noch am alten Tag, gilt aber weiter (L17).
        ?: if (event(eventID)?.let { it.rule == null } == true) takes.filter { it.eventID == eventID }.maxByOrNull { it.u } else null

    /**
     * „Wer übernimmt?“ setzen. `who == null` („Niemand“) löscht den Datensatz – als Grabstein, damit es die anderen
     * Geräte auch erfahren. Unverändertes schreibt nichts: Jeder Datensatz weckt das Rudel mit einer Mitteilung.
     */
    fun setTake(eventID: String, day: Day, who: Int?) {
        val id = Take.id(eventID, day)
        val current = take(eventID, day)
        if (who == null) { if (current != null) remove(Kinds.take, current.id) }
        else if (current?.who != who) {
            if (current != null && current.id != id) remove(Kinds.take, current.id)
            upsert(Kinds.take, Take(id, eventID, day.iso, who))
        }
    }

    /** Die Kommentare zu einem Vorkommen, älteste zuerst. Bei Serien nur die dieses Tages und die für die ganze Serie. */
    fun comments(eventID: String, day: Day, series: Boolean): List<EventComment> =
        comments.filter { it.eventID == eventID && it.belongs(day, series) }.sortedBy { it.at }

    /** Ein Kommentar am Vorkommen `day`; leer bleibt es ungeschrieben, zu lang wird gekürzt. */
    fun addComment(eventID: String, day: Day, text: String): EventComment? {
        val t = text.trim().take(EventComment.MAX)
        if (t.isEmpty()) return null
        return EventComment(eventID = eventID, d = day.iso, text = t, at = now()).also { upsert(Kinds.comment, it) }
    }

    fun deleteComment(id: String) = remove(Kinds.comment, id)

    // MARK: Feed: Reaktionen und Kommentare

    fun reactions(on: FeedRef): List<Reaction> = reactions.filter { it.on == on.key }
    fun replies(on: FeedRef): List<Reply> = replies.filter { it.on == on.key }.sortedBy { it.at }
    fun reaction(on: FeedRef, who: Int): Reaction? = items[Reaction.KIND]?.get(Reaction.id(on, who)) as Reaction?

    /** Reagieren: Dasselbe Emoji noch einmal nimmt die Reaktion zurück, ein anderes ersetzt sie – je Person eine. */
    fun react(on: FeedRef, who: Int, emoji: String) {
        val mine = reaction(on, who)
        if (mine != null && mine.emoji == emoji) remove(Kinds.reaction, mine.id) else upsert(Kinds.reaction, Reaction.of(on, who, emoji))
    }

    /** Ein Kommentar; ohne Text und Sticker bleibt er ungeschrieben. */
    fun reply(on: FeedRef, text: String, sticker: String = ""): Reply? {
        if (text.isBlank() && sticker.isEmpty()) return null
        return Reply.of(on, text, sticker, now()).also { upsert(Kinds.reply, it) }
    }

    fun save(r: Reply) = upsert(Kinds.reply, r)
    fun deleteReply(id: String) = remove(Kinds.reply, id)

    /**
     * Den Zeitpunkt einer Versorgung ändern – auch den Tag. Die Kennung hängt am Tag (zwei Geräte, die dieselbe Mahlzeit
     * abhaken, schreiben denselben Datensatz); ein anderer Tag ist darum ein neuer Datensatz, der alte wird gelöscht.
     * Gibt die Kennung danach zurück.
     */
    fun move(c: Care, at: Double, note: String = c.note): String {
        val day = Day(java.time.Instant.ofEpochMilli(at.toLong()).atZone(java.time.ZoneId.systemDefault()).toLocalDate())
        var e = c.copy(at = at, note = note)
        if (day.iso == c.d) { if (e != c) save(e); return c.id }
        e = e.copy(d = day.iso, id = when {
            c.isMed -> Care.medID(day, c.medID, c.slot)
            c.slot.isEmpty() -> Care.extraID(day)
            else -> Care.mealID(day, Care.clockKey(c.slot))
        })
        // Am Zieltag gibt es diese Mahlzeit schon: dann zusätzlich statt laut Plan, sonst überschriebe sie die andere.
        if (care(e.id) != null) e = e.copy(id = Care.extraID(day), slot = "")
        save(e)
        deleteCare(c.id)
        return e.id
    }

    /**
     * Nachtragen: gefüttert oder gegeben zu einem früheren Zeitpunkt. `meal`: die Uhrzeit der Mahlzeit laut Plan, `med`
     * und `slot` bei einer Gabe. Ist die Mahlzeit an dem Tag schon abgehakt, wird zusätzlich gefüttert.
     */
    fun addCare(at: Double, what: String, meal: String = "", med: String = "", slot: String = "", note: String = ""): String {
        val day = Day(java.time.Instant.ofEpochMilli(at.toLong()).atZone(java.time.ZoneId.systemDefault()).toLocalDate())
        val c = when {
            what == Care.MED -> Care(Care.medID(day, med, slot), day.iso, Care.MED, slot, at, med)
            meal.isNotEmpty() && care(Care.mealID(day, Care.clockKey(meal))) == null -> Care(Care.mealID(day, Care.clockKey(meal)), day.iso, Care.FEED, meal, at)
            else -> Care(Care.extraID(day), day.iso, Care.FEED, at = at)
        }.copy(note = note.trim())
        save(c)
        return c.id
    }

    /**
     * Abhaken im Tagesplan: Gibt es den Datensatz, wird er gelöscht (rückgängig), sonst angelegt. Die Kennung ist fest
     * (`Care.mealID`, `Care.medID`): Tippen zwei gleichzeitig, bleibt es eine Mahlzeit.
     */
    fun toggleCare(c: Care) { if (care(c.id) != null) deleteCare(c.id) else save(c.copy(at = if (c.at > 0) c.at else now())) }

    /** Füttern ohne Plan (oder zusätzlich): jedes Mal ein eigener Datensatz. */
    fun feedExtra(day: Day = Day.today()): Care = Care(Care.extraID(day), day.iso, Care.FEED, at = now()).also { save(it) }

    /** Ein Gewicht je Tag; ein zweites am selben Tag ersetzt das erste. Das Profil folgt dem jüngsten. */
    fun saveWeight(kg: Double, day: Day = Day.today()) {
        upsert(Kinds.weight, WeightEntry(day.iso, kg))
        val latest = weights.maxByOrNull { it.d } ?: return
        if (latest.kg != profile.weightKg) save(profile.copy(weightKg = latest.kg))
    }

    fun isFavorite(f: Food) = favorites.any { it.name == f.name }
    fun toggleFavorite(f: Food) = if (isFavorite(f)) remove(Kinds.favorite, f.name) else upsert(Kinds.favorite, FavoriteFood(f.name))

    fun toggleCheck(tip: Tip, index: Int) {
        val c = checks
        val count = tip.checklist?.size ?: 0
        val list = (c.bySlug[tip.slug].orEmpty() + List(maxOf(0, count - (c.bySlug[tip.slug]?.size ?: 0))) { false }).toMutableList()
        if (index !in list.indices) return
        list[index] = !list[index]
        upsert(Kinds.checks, c.copy(bySlug = c.bySlug + (tip.slug to list)))
    }

    // MARK: Abgleich

    private fun stamp(key: String): Double? {
        val (kind, id) = split(key)
        return items[kind]?.get(id)?.u ?: graves[key]
    }

    private fun split(key: String): Pair<String, String> {
        val i = key.indexOf(':'); return if (i < 0) "" to key else key.substring(0, i) to key.substring(i + 1)
    }

    private val allKeys get() = items.flatMap { (kind, m) -> m.keys.map { "$kind:$it" } }

    /** Was seit dem letzten Abgleich geändert wurde, im Format des Servers. */
    @Suppress("UNCHECKED_CAST")
    fun outgoingRecords(): List<SyncRecord> = dirty.sorted().mapNotNull { key ->
        val (kind, id) = split(key)
        val k = Kinds.byName(kind) as Kind<SyncedItem>?
        val item = items[kind]?.get(id)
        if (k != null && item != null) SyncRecord(kind, id, item.u, payload = ThisDogJson.encodeToJsonElement(k.serializer, item))
        else graves[key]?.let { SyncRecord(kind, id, it, payload = null) }
    }

    /** Übernimmt, was der Server liefert; die jüngere Fassung gewinnt. Was gerade abgeschickt wurde, ist danach nicht mehr offen. */
    /**
     * `rejected`/`adjusted` aus der Antwort: Hat der Server eine Fassung abgelehnt, weil seine jünger ist (`stale`) oder
     * eine Grenze greift (`limit`), steht seine Fassung in `records` und gilt – auch wenn der Stempel hier jünger ist.
     * Gekappte Stempel (`adjusted`) übernimmt das Gerät, sonst gewönne es später gegen Änderungen der anderen.
     * Gibt die Datensätze zurück, die zu groß waren oder an der Speichergrenze scheiterten – die App sagt das.
     */
    fun applyIncoming(records: List<SyncRecord>, newRev: Int, sent: List<SyncRecord>,
                      rejected: List<SyncResponse.Rejected> = emptyList(), adjusted: List<SyncResponse.Adjusted> = emptyList()): List<SyncResponse.Rejected> {
        for (a in adjusted) restamp("${a.kind}:${a.id}", a.updatedAt, sent)
        val sentStamps = sent.associate { "${it.kind}:${it.id}" to (adjusted.firstOrNull { a -> a.kind == it.kind && a.id == it.id }?.updatedAt ?: it.updatedAt) }
        for ((key, u) in sentStamps) if (stamp(key) == u) dirty = dirty - key
        val forced = rejected.filter { it.reason == "stale" || it.reason == "limit" }.map { "${it.kind}:${it.id}" }.toSet()
        for (r in records) merge(r, force = "${r.kind}:${r.id}" in forced)
        // An der Speichergrenze bleibt es offen: Wird im Rudel Platz frei, geht es beim nächsten Mal mit.
        for (q in rejected.filter { it.reason == "quota" }) dirty = dirty + "${q.kind}:${q.id}"
        rev = newRev
        persist()
        return rejected.filter { it.reason == "too_large" || it.reason == "quota" }
    }

    /** Ein vom Server gekappter Stempel: lokal übernehmen, solange hier nichts Neueres steht. */
    @Suppress("UNCHECKED_CAST")
    private fun restamp(key: String, u: Double, sent: List<SyncRecord>) {
        val (kind, id) = split(key)
        val was = sent.firstOrNull { it.kind == kind && it.id == id }?.updatedAt ?: return
        if (stamp(key) != was) return
        items[kind]?.get(id)?.let { item -> items = items + (kind to (items[kind].orEmpty() + (id to item.stamped(u)))) }
            ?: graves[key]?.let { graves = graves + (key to u) }
    }

    @Suppress("UNCHECKED_CAST")
    private fun merge(r: SyncRecord, force: Boolean = false) {
        val k = (Kinds.byName(r.kind) ?: return) as Kind<SyncedItem>   // Arten, die diese Fassung nicht kennt, bleiben auf dem Server.
        val key = "${r.kind}:${r.id}"
        if (!force && r.updatedAt < (stamp(key) ?: -1.0)) return
        // Fehlt `u` (Datensätze aus der Web-App), gilt der Zeitpunkt des Servers.
        val payload = (r.payload as? JsonObject)?.let { if ("u" in it) it else JsonObject(it + ("u" to JsonPrimitive(r.updatedAt))) } ?: r.payload
        val item = payload?.let { runCatching { ThisDogJson.decodeFromJsonElement(k.serializer, it) }.getOrNull() }
        if (item != null) {
            items = items + (r.kind to (items[r.kind].orEmpty() + (item.id to item.stamped(r.updatedAt))))
            graves = graves - key
        } else if (r.payload == null) {
            items = items + (r.kind to (items[r.kind].orEmpty() - r.id))
            graves = graves + (key to r.updatedAt)
        } else return
        dirty = dirty - key
        changedBy = if (r.by != null) changedBy + (key to r.by) else changedBy - key
    }

    /** Nach dem Anmelden: Alles, was bisher nur auf dem Gerät lag, gehört ins Rudel. */
    fun markAllChanged() { dirty = dirty + allKeys; persist() }

    /** Wechselt das Rudel. Mit `keepLocal` wandern die Daten mit (Beitreten), sonst bleibt das Gerät leer (Verlassen). */
    fun switchPack(id: Int?, keepLocal: Boolean = true) {
        packID = id; rev = 0; changedBy = emptyMap()
        if (keepLocal) dirty = dirty + allKeys else { items = emptyMap(); graves = emptyMap(); dirty = emptySet() }
        persist()
    }

    /**
     * Beitreten: Der Hund des Rudels ist der Hund. Profil, Hundebild, Einstellungen und Abgehaktes von hier gelten nur,
     * wenn das Rudel sie noch nicht hat – sonst überschriebe, wer beim Einrichten schnell den Namen getippt hat, das ganze
     * Profil der anderen. Alles andere wandert mit. Nach dem ersten Abgleich `claimUnanswered()` aufrufen.
     */
    fun joinPack(id: Int) {
        packID = id; rev = 0; changedBy = emptyMap()
        items = items.mapValues { (kind, m) -> m.mapValues { (itemId, item) -> if ("$kind:$itemId" in YIELDING) item.stamped(0.0) else item } }
        // Schlüssel von Hundefreundschaften gehören zum alten Rudel; im neuen öffnete sie niemand.
        dirty = (dirty + allKeys - YIELDING).filterNot { it.startsWith("${FriendKey.KIND}:") }.toSet()
        persist()
    }

    /** Was das Rudel beim Beitreten nicht hatte, gehört jetzt ihm. */
    fun claimUnanswered() {
        val t = now()
        val open = YIELDING.filter { key -> val (k, i) = split(key); items[k]?.get(i)?.u == 0.0 }
        items = items.mapValues { (kind, m) -> m.mapValues { (itemId, item) -> if ("$kind:$itemId" in open) item.stamped(t) else item } }
        dirty = dirty + open
        persist()
    }

    /**
     * „Derselbe Hund“: Übernimmt die Daten eines anderen Hundes auf diesem Gerät, der sich als dieser herausstellt
     * (beim Einrichten getippt, dann ins Rudel eingeladen). Was das Rudel schon hat, gewinnt, wenn es jünger ist;
     * Profil, Hundebild, Einstellungen und Abgehaktes des Rudels bleiben in jedem Fall. Hundefreundschaften bleiben
     * beim anderen Rudel – ihre Schlüssel bekäme das neue nicht.
     */
    fun absorb(other: DogStore) {
        for ((kind, m) in other.items) {
            if (kind == FriendKey.KIND) continue
            for ((itemId, item) in m) {
                val key = "$kind:$itemId"
                if (key in YIELDING && items[kind]?.containsKey(itemId) == true) continue
                val mine = stamp(key)
                if (mine != null && mine >= item.u) continue
                items = items + (kind to (items[kind].orEmpty() + (itemId to item)))
                graves = graves - key; dirty = dirty + key; changedBy = changedBy - key
            }
        }
        persist(); onLocalChange()
    }

    /** Die Datei des Hundes löschen (Rudel verlassen, Hund zusammengeführt). */
    fun deleteFile() { file.delete() }

    fun resetSync() { packID = null; rev = 0; dirty = emptySet(); changedBy = emptyMap(); persist() }

    // MARK: Datei

    @Serializable
    private data class Saved(
        val items: Map<String, List<JsonElement>> = emptyMap(), val graves: Map<String, Double> = emptyMap(),
        val packID: Int? = null, val rev: Int = 0, val dirty: Set<String> = emptySet(), val changedBy: Map<String, Int> = emptyMap(),
    )

    @Suppress("UNCHECKED_CAST")
    private fun persist() {
        val saved = Saved(
            items.mapValues { (kind, m) -> val k = Kinds.byName(kind) as Kind<SyncedItem>? ?: return@mapValues emptyList(); m.values.map { ThisDogJson.encodeToJsonElement(k.serializer, it) } },
            graves, packID, rev, dirty, changedBy)
        file.parentFile?.mkdirs()
        val tmp = File(file.path + ".neu")
        tmp.writeText(ThisDogJson.encodeToString(Saved.serializer(), saved))
        tmp.renameTo(file)
    }

    @Suppress("UNCHECKED_CAST")
    private fun load() {
        val saved = runCatching { ThisDogJson.decodeFromString(Saved.serializer(), file.readText()) }.getOrNull() ?: return
        items = saved.items.mapNotNull { (kind, list) ->
            val k = Kinds.byName(kind) as Kind<SyncedItem>? ?: return@mapNotNull null
            kind to list.mapNotNull { runCatching { ThisDogJson.decodeFromJsonElement(k.serializer, it) }.getOrNull() }.associateBy { it.id }
        }.toMap()
        graves = saved.graves; packID = saved.packID; rev = saved.rev; dirty = saved.dirty; changedBy = saved.changedBy
    }
}
