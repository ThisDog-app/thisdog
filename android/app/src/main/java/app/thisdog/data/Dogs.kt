package app.thisdog.data

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.thisdog.i18n.L
import app.thisdog.model.*
import java.io.File
import java.util.UUID

/**
 * Alle Hunde auf diesem Gerät, wie Dogs.swift: je Rudel ein `DogStore` mit eigener Datei, eigenem Abgleich und
 * eigenem Schlüssel.
 *
 * Wer bei einem Hund Besitzer:in und bei einem anderen Hundesitter:in ist, hat zwei Rudel – und damit zwei Hunde, deren Daten
 * nie vermischt werden. Ein Hund ist der gewählte (`active`): Ihm gehören Hund, Gesundheit, Futter und Startseite.
 * Kalender und Runden zeigen alle Hunde zusammen, jeder Eintrag mit seinem Hund.
 *
 * Dateien: `thisdog.json` ist der Hund, mit dem das Gerät angefangen hat; weitere heißen `thisdog-hund-<Kennung>.json`.
 */
class Dogs(private val folder: File, private val memory: Memory = Memory.InMemory()) {
    /** Wo der gewählte Hund gemerkt wird (App: SharedPreferences, Tests: im Speicher). */
    interface Memory {
        var active: String?
        class InMemory : Memory { override var active: String? = null }
    }

    private val initial: List<DogStore> = run {
        folder.mkdirs()
        val home = File(folder, HOME)
        val others = folder.listFiles().orEmpty().map { it.name }.filter { it.startsWith(PREFIX) && it.endsWith(".json") }.sorted()
        // Der erste Hund ist immer da – außer er wurde mit einem anderen zusammengeführt und es gibt andere.
        (if (home.exists() || others.isEmpty()) listOf(DogStore(home)) else emptyList()) + others.map { DogStore(File(folder, it)) }
    }
    var stores by mutableStateOf(initial); private set
    var active by mutableStateOf(initial.firstOrNull { it.id == memory.active } ?: initial[0]); private set

    /** Nach jeder Änderung an Terminen oder Gesundheitsdaten irgendeines Hundes (Erinnerungen, Systemkalender). */
    var onChanged: () -> Unit = {}
        set(v) { field = v; wire() }
    /** Nur bei Änderungen auf diesem Gerät, mit dem Hund, der sich geändert hat. */
    var onLocalChange: (DogStore) -> Unit = {}
        set(v) { field = v; wire() }

    companion object {
        const val HOME = "thisdog.json"
        private const val PREFIX = "thisdog-hund-"
    }

    init { wire() }

    val hasSeveral get() = stores.size > 1

    /**
     * Ein Betreuungszeitraum in einem Rudel: wer betreut (Name der Person), von wann bis wann (null: offen) und
     * ob ich es bin. `Account` setzt sie nach jedem Laden der Rudel.
     */
    data class SitterSpan(val name: String, val from: Day?, val until: Day?, val mine: Boolean)

    /** Je Hund (`DogStore.id`) die Betreuungszeiträume seines Rudels. */
    var sitterSpans by mutableStateOf<Map<String, List<SitterSpan>>>(emptyMap())

    /** Die Hunde, die ich als Hundesitter:in betreue (laut Rudel). */
    var sitting by mutableStateOf<Set<String>>(emptySet())

    /** Eigene Hunde zuerst, dann die betreuten – so stehen sie im Umschalter. */
    val ordered: List<DogStore> get() = stores.filter { it.id !in sitting } + stores.filter { it.id in sitting }

    /**
     * Die Betreuung als Einträge im Kalender (nicht bearbeitbar): „Betreuung: Anna“ bei Besitzer:innen, „Du betreust Luna“
     * bei Hundesitter:innen. Nur Zeiträume mit Ende; ohne Beginn ab dem Ende rückwärts ein Tag.
     */
    fun sitterEntries(s: DogStore): List<CalendarEntry> = sitterSpans[s.id].orEmpty().mapNotNull { span ->
        val end = span.until ?: return@mapNotNull null
        val start = minOf(span.from ?: end, end)
        val title = if (span.mine) L.t("Du betreust %1\$s", name(s)) else L.t("Betreuung: %1\$s", span.name)
        CalendarEntry("sit_${span.name}_${start.iso}_${end.iso}", null, title, start, end, "", "", EntryKind.PERSONAL, null, "")
    }

    fun store(pack: Int?): DogStore? = pack?.let { p -> stores.firstOrNull { it.packID == p } }
    fun store(id: String): DogStore? = stores.firstOrNull { it.id == id }

    /** Der Name, unter dem der Hund in Listen steht. Ohne Namen (gerade beigetreten, noch nicht abgeglichen) „Hund 2“. */
    fun name(of: DogStore): String =
        if (of.hasProfile) of.profile.name else L.t("Hund %1\$s", (stores.indexOfFirst { it === of }.coerceAtLeast(0) + 1).toString())

    fun activate(s: DogStore) {
        if (stores.none { it === s }) return
        active = s
        memory.active = s.id
    }

    /** Ein neuer, leerer Hund für ein Rudel. Seine Daten kommen mit dem ersten Abgleich. */
    fun add(pack: Int): DogStore {
        store(pack)?.let { return it }
        val s = DogStore(File(folder, "$PREFIX${UUID.randomUUID().toString().lowercase()}.json"))
        s.switchPack(pack, keepLocal = false)
        stores = stores + s
        wire()
        return s
    }

    /** Einen Hund vom Gerät nehmen (Rudel verlassen, mit einem anderen zusammengeführt). Der letzte bleibt immer. */
    fun remove(s: DogStore) {
        if (stores.size <= 1 || stores.none { it === s }) return
        stores = stores.filterNot { it === s }
        s.onLocalChange = {}
        s.deleteFile()
        if (active === s) activate(stores[0])
        onChanged()
    }

    private fun wire() {
        for (s in stores) s.onLocalChange = { onLocalChange(s); onChanged() }
    }

    // MARK: Alle Hunde zusammen

    /**
     * Was der Kalender zeigt: die Hinweise für alle einmal, dazu je Hund Termine, Geburtstag und Fälligkeiten.
     * Mit mehreren Hunden trägt jeder Eintrag seinen Hund.
     */
    fun entries(seasonal: List<SeasonalHint>): List<CalendarEntry> {
        if (!hasSeveral) return CalendarBuilder.all(active.events, seasonal) + CalendarBuilder.dogEntries(active.profile, active.dues) +
            active.heatEntries() + sitterEntries(active)
        val out = seasonal.mapNotNull { it.entry }.toMutableList()
        for (s in stores) { val n = name(s); out += (s.ownEntries + sitterEntries(s)).map { it.tagged(s.id, n) } }
        return out.sortedWith(compareBy({ it.start }, { it.time }, { it.title }))
    }

    /**
     * Das Vorkommen eines Termins, zu dem eine Mitteilung führt (wie `Dogs.entry(event:)` auf iOS): am genannten Tag,
     * sonst das nächste ab heute, sonst das letzte. `id` wie in den Nutzdaten: die Kennung des Termins, bei Erinnerungen
     * weiterer Hunde „<Hund>~<Termin>“, bei einem einzeln geänderten Vorkommen „<Serie>@<Tag>“.
     */
    fun entry(event: String, dog: String? = null, day: Day? = null, seasonal: List<SeasonalHint> = emptyList(), today: Day = Day.today()): CalendarEntry? {
        var id = event; var hund = dog; var tag = day
        id.indexOf('~').takeIf { it >= 0 }?.let { i -> hund = id.substring(0, i); id = id.substring(i + 1) }
        val all = entries(seasonal).filter { it.eventID != null && (hund == null || !hasSeveral || it.dog == hund) }
        var list = all.filter { it.eventID == id }
        if (list.isEmpty()) id.indexOf('@').takeIf { it >= 0 }?.let { at ->
            // Das Vorkommen gehört zur Serie; sein Tag steht hinter dem @.
            list = all.filter { it.eventID == id.substring(0, at) }
            tag = tag ?: Day.parse(id.substring(at + 1))
        }
        tag?.let { d -> list.firstOrNull { it.occurrenceDay == d || it.start == d }?.let { return it } }
        return list.firstOrNull { it.end >= today } ?: list.lastOrNull()
    }

    /** Der Hund, zu dem ein Eintrag im Kalender gehört (ohne Kennzeichnung: der gewählte). */
    fun store(of: CalendarEntry): DogStore = store(of.dog) ?: active

    /** Der gespeicherte Termin hinter einem Eintrag, mit seinem Hund. */
    fun event(of: CalendarEntry): Pair<DogStore, DogEvent>? {
        val s = store(of)
        val ev = of.eventID?.let { s.event(it) } ?: return null
        return s to ev
    }

    /** Alle Runden aller Hunde. Eine Runde mit mehreren Hunden (dieselbe Kennung) steht nur einmal da. */
    val walks: List<Walk> get() = if (!hasSeveral) active.walks else stores.flatMap { it.walks }.distinctBy { it.id }

    /** Welche Hunde bei einer Runde dabei waren. */
    fun dogs(of: Walk): List<DogStore> = stores.filter { s -> s.walks.any { it.id == of.id } }

    /**
     * Alle Termine aller Hunde für Erinnerungen und Systemkalender. Mit mehreren Hunden steht der Name vorn
     * („Stella: Tierarzt“) und die Kennung bekommt den Hund, damit nichts zusammenfällt; der erste Hund behält seine.
     */
    val eventsForSystem: List<DogEvent> get() {
        if (!hasSeveral) return active.events
        return stores.flatMap { s ->
            val n = name(s)
            s.events.map { ev -> ev.copy(title = "$n: ${ev.title}", id = if (s === stores[0]) ev.id else "${s.id}~${ev.id}") }
        }
    }

    /** Hund und eigentliche Kennung eines Termins aus `eventsForSystem` (umgekehrt zu dessen Kennzeichnung). */
    fun systemEvent(id: String): Pair<DogStore, String>? {
        if (!hasSeveral) return active to id
        val i = id.indexOf('~')
        return if (i < 0) stores[0] to id else store(id.substring(0, i))?.let { it to id.substring(i + 1) }
    }

    /** Geburtstage und Fälligkeiten aller Hunde für die Erinnerungen. */
    val dogEntriesForSystem: List<CalendarEntry> get() = stores.flatMap { s ->
        val extra = CalendarBuilder.dogEntries(s.profile, s.dues)
        if (!hasSeveral) extra else {
            val n = name(s)
            // Die Kennung der Fälligkeit bleibt („due_…“): Mit ihr hakt „Erledigt“ in der Mitteilung ab.
            extra.map { e -> if (e.kind == EntryKind.HEALTH) e.copy(dog = s.id, dogName = n) else e.tagged(s.id, n) }
        }
    }

    val markableDueIds: Set<String> get() = stores.flatMap { it.markableDueIds }.toSet()

    /** „Erledigt“ an einer Erinnerung: bei dem Hund, dem die Fälligkeit gehört. */
    fun markDone(dueId: String): Boolean = stores.firstOrNull { dueId in it.markableDueIds }?.markDone(dueId) ?: false
}
