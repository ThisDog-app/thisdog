import Foundation
import Observation

/// Alle Hunde auf diesem Gerät: je Rudel ein `DogStore` mit eigener Datei, eigenem Abgleich und eigenem Schlüssel.
///
/// Wer bei einem Hund Besitzer:in und bei einem anderen Hundesitter:in ist, hat zwei Rudel – und damit zwei Hunde, deren
/// Daten nie vermischt werden. Ein Hund ist der gewählte (`active`): Ihm gehören Hund, Gesundheit, Futter und Startseite.
/// Kalender und Runden zeigen alle Hunde zusammen, jeder Eintrag mit seinem Hund.
///
/// Dateien: `thisdog.json` ist der Hund, mit dem das Gerät angefangen hat; weitere heißen `thisdog-hund-<Kennung>.json`.
@MainActor
@Observable
final class Dogs {
    private(set) var stores: [DogStore]
    private(set) var active: DogStore

    /// Nach jeder Änderung an Terminen oder Gesundheitsdaten irgendeines Hundes (Erinnerungen, Systemkalender).
    @ObservationIgnored var onEventsChanged: (() -> Void)? { didSet { wire() } }
    /// Nur bei Änderungen auf diesem Gerät, mit dem Hund, der sich geändert hat.
    @ObservationIgnored var onLocalChange: ((DogStore) -> Void)? { didSet { wire() } }

    /// Je Rudel die Betreuungszeiträume der Hundesitter:innen – gesetzt vom Konto, sobald es die Rudel kennt.
    var sitterSpans: [SitterSpan] = []

    @ObservationIgnored private let folder: URL
    @ObservationIgnored private let defaults: UserDefaults
    static let homeFile = "thisdog.json"
    private static let prefix = "thisdog-hund-"
    private static let activeKey = "aktiverHund"

    init(folder: URL = .applicationSupportDirectory, defaults: UserDefaults = .standard) {
        self.folder = folder
        self.defaults = defaults
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let home = folder.appending(path: Self.homeFile)
        let others = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path())) ?? [])
            .filter { $0.hasPrefix(Self.prefix) && $0.hasSuffix(".json") }
            .sorted()
        var list: [DogStore] = []
        // Der erste Hund ist immer da – außer er wurde mit einem anderen zusammengeführt und es gibt andere.
        if FileManager.default.fileExists(atPath: home.path()) || others.isEmpty { list.append(DogStore(file: home)) }
        for name in others { list.append(DogStore(file: folder.appending(path: name), sharing: list.first)) }
        stores = list
        let chosen = defaults.string(forKey: Self.activeKey)
        active = list.first { $0.id == chosen } ?? list[0]
        wire()
    }

    var hasSeveral: Bool { stores.count > 1 }

    func store(pack: Int?) -> DogStore? {
        guard let pack else { return nil }
        return stores.first { $0.packID == pack }
    }

    func store(id: String) -> DogStore? { stores.first { $0.id == id } }

    /// Der Name, unter dem der Hund in Listen steht. Ohne Namen (gerade beigetreten, noch nicht abgeglichen) „Hund 2“.
    func name(of store: DogStore) -> String {
        if store.hasProfile { return store.profile.name }
        let n = (stores.firstIndex { $0 === store } ?? 0) + 1
        return String(localized: "Hund \(n)")
    }

    func activate(_ store: DogStore) {
        guard stores.contains(where: { $0 === store }) else { return }
        active = store
        defaults.set(store.id, forKey: Self.activeKey)
    }

    /// Ein neuer, leerer Hund für ein Rudel. Seine Daten kommen mit dem ersten Abgleich.
    @discardableResult
    func add(pack: Int) -> DogStore {
        if let existing = store(pack: pack) { return existing }
        let file = folder.appending(path: "\(Self.prefix)\(UUID().uuidString.lowercased()).json")
        let s = DogStore(file: file, sharing: stores.first)
        s.switchPack(to: pack, keepLocal: false)
        stores.append(s)
        wire()
        return s
    }

    /// Einen Hund vom Gerät nehmen (Rudel verlassen, mit einem anderen zusammengeführt). Der letzte bleibt immer.
    func remove(_ store: DogStore) {
        guard stores.count > 1, let i = stores.firstIndex(where: { $0 === store }) else { return }
        stores.remove(at: i)
        store.onLocalChange = nil
        store.onEventsChanged = nil
        store.deleteFile()
        if active === store { activate(stores[0]) }
        onEventsChanged?()
    }

    private func wire() {
        for s in stores {
            s.onEventsChanged = { [weak self] _ in self?.onEventsChanged?() }
            s.onLocalChange = { [weak self, weak s] in if let s { self?.onLocalChange?(s) } }
        }
    }

    // MARK: Alle Hunde zusammen

    /// Was der Kalender zeigt: die Hinweise für alle einmal, dazu je Hund Termine, Geburtstag und Fälligkeiten.
    /// Mit mehreren Hunden trägt jeder Eintrag seinen Hund.
    var entries: [CalendarEntry] {
        guard hasSeveral else {
            let spans = spanEntries
            return spans.isEmpty ? active.entries : (active.entries + spans).sorted { ($0.start, $0.time, $0.title) < ($1.start, $1.time, $1.title) }
        }
        var out = active.seasonal.compactMap(\.entry) + spanEntries
        for s in stores {
            let name = name(of: s)
            out += s.ownEntries.map { $0.tagged(dog: s.id, name: name) }
        }
        return out.sorted { ($0.start, $0.time, $0.title) < ($1.start, $1.time, $1.title) }
    }

    /// Betreuungszeiträume als Einträge: „Betreuung: Anna“ bei Besitzer:innen, „Du betreust Luna“ bei Sitter:innen.
    /// Nicht bearbeitbar – ändern lässt sich der Zeitraum im Rudel.
    var spanEntries: [CalendarEntry] {
        sitterSpans.compactMap { span in
            // Ohne Ende kein Eintrag: Ein offener Zeitraum hätte im Kalender keine Form (wie auf Android).
            guard let s = store(id: span.dog), let until = span.until else { return nil }
            let start = min(span.from ?? until, until)
            let end = until
            let title = span.isMe ? String(localized: "Du betreust \(name(of: s))") : String(localized: "Betreuung: \(span.name)")
            var e = CalendarEntry(id: "span_\(span.dog)_\(span.member)", eventID: nil, title: title, start: start, end: end, time: "",
                                  notes: "", kind: .personal, repetition: nil, tipSlug: "")
            if hasSeveral { e.dog = s.id; e.dogName = name(of: s) }
            return e
        }
    }

    /// Mein Betreuungszeitraum bei diesem Hund, wenn ich ihn als Hundesitter:in betreue.
    func mySpan(of s: DogStore) -> SitterSpan? { sitterSpans.first { $0.dog == s.id && $0.isMe } }

    /// Alle offenen Gaben der nächsten Tage, über alle Hunde; mit mehreren Hunden mit Namen.
    func doses(now: Date = Date()) -> [MedDose] {
        stores.flatMap { MedDose.upcoming($0, dogName: hasSeveral ? name(of: $0) : "", now: now) }.sorted { $0.at < $1.at }
    }

    /// „Gegeben“ an einer Erinnerung: beim Hund, dem das Medikament gehört.
    func give(dog: String, med: String, slot: String, day: Day) {
        (store(id: dog) ?? stores.first { $0.meds.contains { $0.id == med } })?.toggleDose(med, slot: slot, on: day, given: true)
    }

    /// Der Hund, zu dem ein Eintrag im Kalender gehört (ohne Kennzeichnung: der gewählte).
    func store(of entry: CalendarEntry) -> DogStore {
        store(id: entry.dog) ?? active
    }

    /// Der gespeicherte Termin hinter einem Eintrag, mit seinem Hund.
    func event(of entry: CalendarEntry) -> (store: DogStore, event: DogEvent)? {
        let s = store(of: entry)
        guard let id = entry.eventID, let ev = s.event(id: id) else { return nil }
        return (s, ev)
    }

    /// Das Vorkommen eines Termins, zu dem eine Mitteilung führt: am genannten Tag, sonst das nächste ab heute, sonst
    /// das letzte. `id` wie in den Nutzdaten: die Kennung des Termins, bei Erinnerungen weiterer Hunde „<Hund>~<Termin>“
    /// (`eventsForSystem`), bei einem einzeln geänderten Vorkommen „<Serie>@<Tag>“. `dog`: nur bei diesem Hund suchen.
    func entry(event id: String, dog: String? = nil, day: Day? = nil, today: Day = .today) -> CalendarEntry? {
        var id = id, dog = dog, day = day
        if let i = id.firstIndex(of: "~") { dog = String(id[..<i]); id = String(id[id.index(after: i)...]) }
        let all = entries.filter { $0.eventID != nil && (dog == nil || !hasSeveral || $0.dog == dog) }
        var list = all.filter { $0.eventID == id }
        if list.isEmpty, let at = id.firstIndex(of: "@") {
            // Das Vorkommen gehört zur Serie; sein Tag steht hinter dem @.
            list = all.filter { $0.eventID == String(id[..<at]) }
            day = day ?? Day(iso: String(id[id.index(after: at)...]))
        }
        if let day, let e = list.first(where: { $0.occurrenceDay == day || $0.start == day }) { return e }
        return list.first { $0.end >= today } ?? list.last
    }

    /// Alle Runden aller Hunde. Eine Runde mit mehreren Hunden (dieselbe Kennung) steht nur einmal da.
    var walks: [Walk] {
        guard hasSeveral else { return active.walks }
        var seen = Set<String>()
        return stores.flatMap(\.walks).filter { seen.insert($0.id).inserted }
    }

    /// Welche Hunde bei einer Runde dabei waren.
    func dogs(of walk: Walk) -> [DogStore] {
        stores.filter { s in s.walks.contains { $0.id == walk.id } }
    }

    /// Alle Termine aller Hunde für Erinnerungen und Systemkalender. Mit mehreren Hunden steht der Name vorn
    /// („Stella: Tierarzt“) und die Kennung bekommt den Hund, damit nichts zusammenfällt.
    var eventsForSystem: [DogEvent] {
        guard hasSeveral else { return active.events }
        return stores.flatMap { s in
            let name = name(of: s)
            return s.events.map { ev in
                var e = ev
                e.title = "\(name): \(ev.title)"
                if s !== stores[0] { e.id = "\(s.id)~\(ev.id)" }
                return e
            }
        }
    }

    /// Wer welches Vorkommen übernimmt, wenn es jemand anderes ist – für die Erinnerungen. Schlüssel:
    /// „<Kennung wie in `eventsForSystem`>@<Tag>“; `name` liefert den Namen im Rudel des Hundes (nil: ich oder unbekannt).
    func takersForSystem(name: (DogStore, Int) -> String?) -> [String: String] {
        var out: [String: String] = [:]
        for s in stores {
            for t in s.takes where s.event(id: t.eventID) != nil {
                guard let n = name(s, t.who) else { continue }
                let id = hasSeveral && s !== stores[0] ? "\(s.id)~\(t.eventID)" : t.eventID
                out["\(id)@\(t.d)"] = n
            }
        }
        return out
    }

    /// Geburtstage und Fälligkeiten aller Hunde für die Erinnerungen.
    var dogEntriesForSystem: [CalendarEntry] {
        stores.flatMap { s in
            let extra = CalendarBuilder.dogEntries(profile: s.profile, dues: s.dues)
            guard hasSeveral else { return extra }
            let name = name(of: s)
            return extra.map { e in
                // Die Kennung der Fälligkeit bleibt („due_…“): Mit ihr hakt „Erledigt“ in der Mitteilung ab.
                guard e.kind == .health else { return e.tagged(dog: s.id, name: name) }
                var t = e
                t.dog = s.id
                t.dogName = name
                return t
            }
        }
    }

    var markableDueIDs: Set<String> { stores.reduce(into: Set<String>()) { $0.formUnion($1.markableDueIDs) } }

    /// „Erledigt“ an einer Erinnerung: bei dem Hund, dem die Fälligkeit gehört.
    @discardableResult
    func markDone(_ dueID: String) -> Bool {
        for s in stores where s.markableDueIDs.contains(dueID) { return s.markDone(dueID) }
        return false
    }

    /// Neue Inhalte vom Server einmal holen und allen Hunden geben.
    func refreshContent(force: Bool = false) async {
        let first = stores[0]
        await first.refreshContent(force: force)
        for s in stores.dropFirst() { s.takeContent(from: first) }
    }
}

/// Ein Betreuungszeitraum: wer (Name, Konto) einen Hund von wann bis wann betreut.
struct SitterSpan: Hashable, Sendable {
    /// `DogStore.id`
    let dog: String
    let member: Int
    let name: String
    let from: Day?
    let until: Day?
    let isMe: Bool
}

#if DEBUG
extension Dogs {
    /// Für Bildschirmfotos (`-zweihunde`): ein zweiter Hund, Luna, für den man Hundesitter:in ist – mit Terminen und einer Runde.
    func seedSecondDog() {
        guard !hasSeveral else { return }
        let luna = add(pack: 2)
        var p = DogProfile()
        p.name = String(localized: "Luna"); p.breed = String(localized: "Border Collie"); p.sex = "f"
        p.birthdate = Day.today.adding(years: -4).iso
        luna.save(p)
        let t = Day.today
        luna.save(DogEvent(title: String(localized: "Luna abholen"), start: t, time: "08:00"))
        luna.save(DogEvent(title: String(localized: "Luna zurückbringen"), start: t.adding(days: 3), time: "18:30"))
        luna.save(DogEvent(title: String(localized: "Tierarzt: Kontrolle"), start: t.adding(days: 2), time: "11:00"))
        // Alex (Konto 1) übernimmt heute das Abholen und den Tierarzt; Maria hat zum Tierarzt etwas geschrieben.
        for ev in luna.events where ev.title != String(localized: "Luna zurückbringen") {
            if let d = ev.startDay { luna.setTake(of: ev.id, on: d, who: 1) }
        }
        if let vet = luna.events.first(where: { $0.title.hasPrefix(String(localized: "Tierarzt")) }) {
            luna.addComment(to: vet, on: vet.startDay ?? t, text: String(localized: "Bitte nach dem Gewicht fragen, sie frisst gerade wenig."),
                            at: Date().addingTimeInterval(-90 * 60))
        }
        var h = Handover()
        h.meals = [Meal(time: "08:00", amount: String(localized: "200 g Nassfutter")), Meal(time: "19:00", amount: String(localized: "200 g Nassfutter"))]
        h.routine = String(localized: "Braucht viel Bewegung: zwei große Runden, gern mit Ball.")
        h.quirks = String(localized: "Hütet Kinder und Radfahrer:innen. Rückruf mit Pfeife.")
        h.home = String(localized: "Schlüssel im Kasten neben der Tür, Code 4711.")
        h.contacts = String(localized: "Maria: +43 676 333 44 55")
        luna.save(h)
        if let w = stores[0].walks.max(by: { $0.start < $1.start }) { luna.adopt(w) }
    }
}
#endif
