import CoreLocation
import CryptoKit
import Foundation
import Observation
import UIKit

/// Ein Datensatz, der abgeglichen wird: Termine, Runden, später Gesundheitsdaten.
/// `kind` ist die Art im Abgleich (`api/sync.php`, KINDS), `u` der Zeitpunkt der letzten Änderung in ms.
protocol SyncedItem: Codable, Identifiable, Sendable where ID == String {
    static var kind: String { get }
    var u: Double { get set }
}

extension DogEvent: SyncedItem { static let kind = "event" }
extension Walk: SyncedItem { static let kind = "walk" }

/// Die Daten eines Hundes auf diesem Gerät – genau ein Rudel. Gespeichert als eine JSON-Datei im Format der
/// Web-App, damit der Abgleich (`api/sync.php`) dieselben Datensätze bekommt. Wer mehrere Hunde hat (eigene,
/// als Hundesitter:in), hat mehrere davon; `Dogs` hält sie zusammen.
@MainActor
@Observable
final class DogStore: Identifiable {
    private(set) var events: [DogEvent] = []
    private(set) var walks: [Walk] = []
    /// Höchstens ein Eintrag – das Profil läuft durch dieselbe Maschine wie die Listen.
    private(set) var profiles: [DogProfile] = []
    private(set) var weights: [WeightEntry] = []
    private(set) var vaccinations: [Vaccination] = []
    private(set) var dewormings: [Deworming] = []
    private(set) var meds: [Medication] = []
    private(set) var notes: [HealthNote] = []
    private(set) var toolSettings: [ToolSettings] = []
    private(set) var favorites: [FavoriteFood] = []
    private(set) var tipChecks: [TipChecks] = []
    private(set) var avatars: [Avatar] = []
    private(set) var friendKeys: [FriendKey] = []
    private(set) var checkIns: [CheckIn] = []
    /// Der Alltag: Füttern und Gaben, Übergabe (höchstens ein Eintrag), Läufigkeiten, Dokumente, Berichte.
    private(set) var cares: [Care] = []
    private(set) var handovers: [Handover] = []
    private(set) var heats: [HeatCycle] = []
    private(set) var documents: [DogDocument] = []
    private(set) var reports: [Report] = []
    /// Abstimmung am Termin: wer ein Vorkommen übernimmt, Kommentare (siehe `EventTalk.swift`).
    private(set) var takes: [EventTake] = []
    private(set) var comments: [EventComment] = []
    /// Im Feed: Reaktionen und Kommentare zu Berichten, Runden und Versorgung (siehe `FeedTalk.swift`).
    private(set) var reactions: [Reaction] = []
    private(set) var replies: [Reply] = []
    /// Entschlüsselte Bilder, nach Datensatz und Stand.
    @ObservationIgnored private var avatarCache: [String: (u: Double, image: UIImage)] = [:]
    /// Dokumente und Berichte, dekodiert – sie sind groß, und die Listen zeigen viele davon.
    @ObservationIgnored private var imageCache: [String: (u: Double, image: UIImage)] = [:]
    private(set) var tips: [Tip] = []
    /// Lebensmittel aus dem Inhaltsspeicher – mitgeliefert, vom Server aktualisierbar.
    private(set) var foods: [Food] = []
    @ObservationIgnored private(set) var foodSearch = FoodSearch([])
    /// Löschungen für den Abgleich: „<Art>:<id>“ → Zeitpunkt in ms.
    private(set) var graves: [String: Double] = [:]
    private(set) var seasonal: [SeasonalHint] = []

    /// Abgleich: in welchem Rudel die Daten liegen, bis zu welcher Revision gelesen wurde,
    /// was seit dem letzten Abgleich geändert ist, und wer im Rudel zuletzt etwas geändert hat.
    private(set) var packID: Int?
    private(set) var rev = 0
    private(set) var dirty: Set<String> = []
    private(set) var changedBy: [String: Int] = [:]

    /// Wird nach jeder Änderung an Terminen gerufen (Systemkalender, Erinnerungen).
    @ObservationIgnored var onEventsChanged: (([DogEvent]) -> Void)?
    /// Nur bei Änderungen auf diesem Gerät – sie lösen einen Abgleich aus, eingehende nicht.
    @ObservationIgnored var onLocalChange: (() -> Void)?

    @ObservationIgnored let content: ContentStore
    @ObservationIgnored let file: URL
    /// Bleibt, solange es die Datei gibt – auch wenn der Hund das Rudel wechselt.
    nonisolated var id: String { file.lastPathComponent }

    private struct Saved: Codable {
        var events: [DogEvent] = []
        var walks: [Walk]?
        var profiles: [DogProfile]?
        var weights: [WeightEntry]?
        var vaccinations: [Vaccination]?
        var dewormings: [Deworming]?
        var meds: [Medication]?
        var notes: [HealthNote]?
        var toolSettings: [ToolSettings]?
        var favorites: [FavoriteFood]?
        var tipChecks: [TipChecks]?
        var avatars: [Avatar]?
        var friendKeys: [FriendKey]?
        var checkIns: [CheckIn]?
        var cares: [Care]?
        var handovers: [Handover]?
        var heats: [HeatCycle]?
        var documents: [DogDocument]?
        var reports: [Report]?
        var takes: [EventTake]?
        var comments: [EventComment]?
        var reactions: [Reaction]?
        var replies: [Reply]?
        var graves: [String: Double] = [:]
        var packID: Int?
        var rev: Int?
        var dirty: Set<String>?
        var changedBy: [String: Int]?
    }

    /// Liest die Datei Eintrag für Eintrag: Ein einzelner unlesbarer Eintrag (geänderter Typ nach einem Update) kostet nur
    /// ihn, nicht den ganzen Hund. Ist die Datei gar nicht zu lesen, bleibt eine Kopie liegen, bevor sie überschrieben wird.
    private static func load(_ data: Data, file: URL) -> Saved? {
        if let saved = try? JSONDecoder().decode(Saved.self, from: data) { return saved }
        guard let raw = try? JSONDecoder().decode([String: JSONValue].self, from: data) else {
            backup(file)
            return nil
        }
        func list<T: Decodable>(_ key: String) -> [T]? {
            guard case .array(let items)? = raw[key] else { return nil }
            return items.compactMap { try? $0.decode(T.self) }
        }
        func value<T: Decodable>(_ key: String) -> T? { try? raw[key]?.decode(T.self) }
        backup(file)
        return Saved(events: list("events") ?? [], walks: list("walks"), profiles: list("profiles"), weights: list("weights"),
                     vaccinations: list("vaccinations"), dewormings: list("dewormings"), meds: list("meds"), notes: list("notes"),
                     toolSettings: list("toolSettings"), favorites: list("favorites"), tipChecks: list("tipChecks"), avatars: list("avatars"),
                     friendKeys: list("friendKeys"), checkIns: list("checkIns"), cares: list("cares"), handovers: list("handovers"),
                     heats: list("heats"), documents: list("documents"), reports: list("reports"), takes: list("takes"),
                     comments: list("comments"), reactions: list("reactions"), replies: list("replies"), graves: value("graves") ?? [:], packID: value("packID"), rev: value("rev"),
                     dirty: value("dirty"), changedBy: value("changedBy"))
    }

    /// Eine Kopie der Datei neben ihr („…-defekt-<Zeit>.json“), damit nichts verloren ist, wenn ein Update sie nicht lesen kann.
    private static func backup(_ file: URL) {
        let stamp = Int(Date().timeIntervalSince1970)
        let copy = file.deletingPathExtension().appendingPathExtension("defekt-\(stamp).json")
        try? FileManager.default.copyItem(at: file, to: copy)
    }

    /// `sharing`: Inhalte (Tipps, Lebensmittel, Hinweise) von einem schon geladenen Hund übernehmen, statt sie für
    /// jeden Hund noch einmal zu lesen.
    init(file: URL = URL.applicationSupportDirectory.appending(path: "thisdog.json"), sharing other: DogStore? = nil) {
        self.file = file
        content = other?.content ?? ContentStore()
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: file), let saved = Self.load(data, file: file) {
            events = saved.events
            walks = saved.walks ?? []
            profiles = saved.profiles ?? []
            weights = saved.weights ?? []
            vaccinations = saved.vaccinations ?? []
            dewormings = saved.dewormings ?? []
            meds = saved.meds ?? []
            notes = saved.notes ?? []
            toolSettings = saved.toolSettings ?? []
            favorites = saved.favorites ?? []
            tipChecks = saved.tipChecks ?? []
            avatars = saved.avatars ?? []
            friendKeys = saved.friendKeys ?? []
            checkIns = saved.checkIns ?? []
            cares = saved.cares ?? []
            handovers = saved.handovers ?? []
            heats = saved.heats ?? []
            documents = saved.documents ?? []
            reports = saved.reports ?? []
            takes = saved.takes ?? []
            comments = saved.comments ?? []
            reactions = saved.reactions ?? []
            replies = saved.replies ?? []
            graves = saved.graves
            packID = saved.packID
            rev = saved.rev ?? 0
            dirty = saved.dirty ?? []
            changedBy = saved.changedBy ?? [:]
        }
        if let other {
            seasonal = other.seasonal
            foods = other.foods
            foodSearch = other.foodSearch
            tips = other.tips
        } else {
            seasonal = content.seasonalHints()
            loadFoods()
            loadTips()
        }
    }

    /// Die Inhalte eines anderen Hundes übernehmen, nachdem dieser sie neu geladen hat.
    func takeContent(from other: DogStore) {
        seasonal = other.seasonal
        foods = other.foods
        foodSearch = other.foodSearch
        tips = other.tips
    }

    private func loadTips() {
        tips = content.data(.tips).flatMap { try? JSONDecoder().decode([Tip].self, from: $0) } ?? []
    }

    var checks: TipChecks { tipChecks.first ?? TipChecks() }

    func toggleCheck(_ tip: Tip, _ index: Int) {
        var c = checks
        var list = c.bySlug[tip.slug] ?? []
        let count = tip.checklist?.count ?? 0
        if list.count < count { list += [Bool](repeating: false, count: count - list.count) }
        guard index < list.count else { return }
        list[index].toggle()
        c.bySlug[tip.slug] = list
        upsert(c, \.tipChecks)
    }

    private func loadFoods() {
        foods = content.data(.foods).flatMap { try? JSONDecoder().decode([Food].self, from: $0) } ?? []
        foodSearch = FoodSearch(foods)
    }

    func isFavorite(_ f: Food) -> Bool { favorites.contains { $0.name == f.name } }

    func toggleFavorite(_ f: Food) {
        if isFavorite(f) { remove(FavoriteFood.self, id: f.name, \.favorites) } else { upsert(FavoriteFood(name: f.name), \.favorites) }
    }

    var entries: [CalendarEntry] {
        CalendarBuilder.all(events: events, seasonal: seasonal) + CalendarBuilder.dogEntries(profile: profile, dues: dues) + heatEntries
    }

    /// Was nur zu diesem Hund gehört: Termine, Geburtstag, Fälligkeiten, Läufigkeit – ohne die Hinweise für alle.
    var ownEntries: [CalendarEntry] {
        CalendarBuilder.all(events: events, seasonal: []) + CalendarBuilder.dogEntries(profile: profile, dues: dues) + heatEntries
    }

    /// Läufigkeiten gibt es nur bei Hündinnen; bei einem Rüden blieben alte Einträge sonst im Kalender stehen.
    var heatEntries: [CalendarEntry] { profile.sex == "f" ? HeatForecast.entries(heats) : [] }

    /// Nichts eingetragen: kein Name, keine Termine, Runden oder Gesundheitsdaten.
    var isEmpty: Bool {
        !hasProfile && events.isEmpty && walks.isEmpty && weights.isEmpty && vaccinations.isEmpty && dewormings.isEmpty
            && meds.isEmpty && notes.isEmpty && checkIns.isEmpty && cares.isEmpty && reports.isEmpty && documents.isEmpty && heats.isEmpty
    }

    // MARK: Bilder

    func avatarImage(_ id: String) -> UIImage? {
        guard let a = avatars.first(where: { $0.id == id }) else { return nil }
        if let hit = avatarCache[id], hit.u == a.u { return hit.image }
        guard let data = Data(base64Encoded: a.jpeg), let image = UIImage(data: data) else { return nil }
        avatarCache[id] = (a.u, image)
        return image
    }

    /// Setzt ein Bild aus der Fotomediathek; `nil` entfernt es.
    func setAvatar(_ id: String, photo: Data?) {
        if let photo, let jpeg = Avatar.prepare(photo) {
            upsert(Avatar(id: id, jpeg: jpeg), \.avatars)
        } else if photo == nil {
            remove(Avatar.self, id: id, \.avatars)
        }
    }

    /// Setzt ein Bild aus dem gewählten Ausschnitt (Zuschneiden-Blatt). `false`, wenn sich kein JPEG machen ließ.
    @discardableResult
    func setAvatar(_ id: String, image: UIImage, crop: CGRect) -> Bool {
        guard let jpeg = Avatar.prepare(image, crop: crop) else { return false }
        upsert(Avatar(id: id, jpeg: jpeg), \.avatars)
        return true
    }

    /// Ein Bild aus einem Dokument oder Bericht, zwischengespeichert nach Datensatz und Stand.
    func image(key: String, u: Double, base64: String) -> UIImage? {
        if let hit = imageCache[key], hit.u == u { return hit.image }
        guard !base64.isEmpty, let data = Data(base64Encoded: base64), let image = UIImage(data: data) else { return nil }
        imageCache[key] = (u, image)
        return image
    }

    func image(of d: DogDocument) -> UIImage? { image(key: "doc:\(d.id)", u: d.u, base64: d.jpeg) }
    func image(of r: Report) -> UIImage? { image(key: "report:\(r.id)", u: r.u, base64: r.jpeg) }

    // MARK: Alltag

    var handover: Handover { handovers.first ?? Handover() }
    func save(_ h: Handover) { upsert(h, \.handovers) }

    func care(id: String) -> Care? { cares.first { $0.id == id } }
    func save(_ c: Care) { upsert(c, \.cares) }
    func deleteCare(id: String) { remove(Care.self, id: id, \.cares) }

    /// Die Kennung der Mahlzeit `index` des Plans: aus ihrer Uhrzeit, bei gleicher Uhrzeit mit laufender Nummer.
    func mealID(_ index: Int, on day: Day = .today) -> String {
        let meals = handover.meals
        guard meals.indices.contains(index) else { return Care.legacyMealID(day, index) }
        let clock = Care.normalizedClock(meals[index].time)
        let occurrence = meals[...index].filter { Care.normalizedClock($0.time) == clock }.count
        return Care.mealID(day, time: meals[index].time, occurrence: occurrence)
    }

    /// Ist die Mahlzeit `index` des Plans erledigt? Der Eintrag mit der Kennung aus der Uhrzeit – oder, von älteren
    /// Fassungen, der alte Eintrag an ihrer jetzigen Stelle.
    func mealCare(_ index: Int, on day: Day = .today) -> Care? {
        care(id: mealID(index, on: day)) ?? care(id: Care.legacyMealID(day, index))
    }

    /// Die Mahlzeit `index` des Plans: abhaken oder, wenn schon erledigt, zurücknehmen. Geschrieben wird nur die neue
    /// Kennung; beim Zurücknehmen verschwindet auch ein alter Eintrag, wenn er es war.
    func toggleMeal(_ index: Int, on day: Day = .today) {
        let id = mealID(index, on: day)
        if let done = mealCare(index, on: day) {
            deleteCare(id: done.id)
            return
        }
        let slot = handover.meals.indices.contains(index) ? handover.meals[index].time : ""
        save(Care(id: id, d: day.iso, what: Care.feed, slot: slot))
    }

    /// Gefüttert, ohne Plan oder zusätzlich zum Plan. Gibt die Kennung zurück (für „Rückgängig“).
    @discardableResult
    func feed(on day: Day = .today) -> String {
        let id = Care.extraFeedID(day)
        save(Care(id: id, d: day.iso, what: Care.feed))
        return id
    }

    /// Alle Fütterungen eines Tages, laut Plan und zusätzlich.
    func feeds(on day: Day = .today) -> [Care] { cares.filter { $0.d == day.iso && $0.what == Care.feed } }

    /// Eine Gabe abhaken oder zurücknehmen. `given`: nur abhaken (Mitteilung „Gegeben“, zweimal getippt bleibt gegeben).
    func toggleDose(_ med: String, slot: String, on day: Day = .today, given: Bool? = nil) {
        let id = Care.medID(day, med: med, slot: slot)
        let done = care(id: id) != nil
        if done, given != true { deleteCare(id: id) } else if !done, given != false {
            save(Care(id: id, d: day.iso, what: Care.med, slot: slot, medID: med))
        }
    }

    func save(_ h: HeatCycle) { upsert(h, \.heats) }
    func deleteHeat(id: String) { remove(HeatCycle.self, id: id, \.heats) }
    func save(_ d: DogDocument) { upsert(d, \.documents) }
    func deleteDocument(id: String) { remove(DogDocument.self, id: id, \.documents) }
    func save(_ r: Report) { upsert(r, \.reports) }
    func deleteReport(id: String) { remove(Report.self, id: id, \.reports) }

    // MARK: Feed: Reaktionen und Kommentare

    func reactions(on item: FeedRef) -> [Reaction] { reactions.filter { $0.on == item.key } }
    func replies(on item: FeedRef) -> [Reply] { replies.filter { $0.on == item.key }.sorted { $0.at < $1.at } }
    func reaction(on item: FeedRef, by who: Int) -> Reaction? { reactions.first { $0.id == Reaction.id(on: item, who: who) } }

    /// Reagieren: Dasselbe Emoji noch einmal nimmt die Reaktion zurück, ein anderes ersetzt sie – je Person eine.
    func react(on item: FeedRef, who: Int, emoji: String) {
        if let mine = reaction(on: item, by: who), mine.emoji == emoji {
            remove(Reaction.self, id: mine.id, \.reactions)
        } else {
            upsert(Reaction(on: item, who: who, emoji: emoji), \.reactions)
        }
    }

    func save(_ r: Reply) { upsert(r, \.replies) }
    func deleteReply(id: String) { remove(Reply.self, id: id, \.replies) }

    /// Den Zeitpunkt einer Versorgung ändern – auch den Tag. Die Kennung hängt am Tag (zwei Geräte, die dieselbe Mahlzeit
    /// abhaken, schreiben denselben Datensatz); ein anderer Tag ist darum ein neuer Datensatz, der alte wird gelöscht.
    /// Gibt die Kennung danach zurück.
    @discardableResult
    func move(_ c: Care, to at: Date, note: String) -> String {
        let day = Day(date: at)
        var e = c
        e.at = at.timeIntervalSince1970 * 1000
        e.note = note
        guard day.iso != c.d else {
            if e != c { save(e) }
            return c.id
        }
        e.d = day.iso
        e.id = c.what == Care.med ? Care.medID(day, med: c.medID, slot: c.slot)
            : c.slot.isEmpty ? Care.extraFeedID(day) : Care.mealID(day, time: c.slot)
        // Am Zieltag gibt es diese Mahlzeit schon: dann zusätzlich statt laut Plan, sonst überschriebe sie die andere.
        if care(id: e.id) != nil { e.id = Care.extraFeedID(day); e.slot = "" }
        save(e)
        deleteCare(id: c.id)
        return e.id
    }

    /// Nachtragen: gefüttert oder gegeben zu einem früheren Zeitpunkt. `meal`: die Uhrzeit der Mahlzeit laut Plan, `med`
    /// und `slot` bei einer Gabe. Ist die Mahlzeit bzw. Gabe an dem Tag schon abgehakt, wird zusätzlich gefüttert.
    @discardableResult
    func addCare(at: Date, what: String, meal: String = "", med: String = "", slot: String = "", note: String = "") -> String {
        let day = Day(date: at)
        var c: Care
        if what == Care.med {
            c = Care(id: Care.medID(day, med: med, slot: slot), d: day.iso, what: Care.med, slot: slot, at: at.timeIntervalSince1970 * 1000, medID: med)
        } else if !meal.isEmpty, care(id: Care.mealID(day, time: meal)) == nil {
            c = Care(id: Care.mealID(day, time: meal), d: day.iso, what: Care.feed, slot: meal, at: at.timeIntervalSince1970 * 1000)
        } else {
            c = Care(id: Care.extraFeedID(day), d: day.iso, what: Care.feed, at: at.timeIntervalSince1970 * 1000)
        }
        c.note = note
        save(c)
        return c.id
    }

    // MARK: Hundefreunde

    func friendKey(invite: String) -> FriendKey? { friendKeys.first { $0.id == invite } }

    func saveFriendKey(invite: String, key: SymmetricKey) {
        upsert(FriendKey(id: invite, key: Sealing.encode(key)), \.friendKeys)
    }

    func removeFriendKey(invite: String) { remove(FriendKey.self, id: invite, \.friendKeys) }

    func save(_ c: CheckIn) { upsert(c, \.checkIns) }
    func removeCheckIn(_ c: CheckIn) { remove(CheckIn.self, id: c.id, \.checkIns) }

    // MARK: Termine

    func save(_ event: DogEvent) {
        // Ein einmaliger Termin wird verschoben: Wer ihn übernommen hat, zieht mit – die Übernahme hängt am Beginn-Tag.
        if let old = self.event(id: event.id), old.repetition.isEmpty, event.repetition.isEmpty,
           let from = old.startDay, let to = event.startDay, from != to,
           let take = takes.first(where: { $0.id == EventTake.id(eventID: event.id, day: from) }) {
            remove(EventTake.self, id: take.id, \.takes)
            upsert(EventTake(eventID: event.id, day: to, who: take.who), \.takes)
        }
        upsert(event, \.events)
    }
    func delete(id: String) { remove(DogEvent.self, id: id, \.events) }
    func event(id: String) -> DogEvent? { events.first { $0.id == id } }

    // MARK: Serien: ein Vorkommen, alle folgenden, alle

    /// Die Ausnahmen einer Serie: abgesagte und einzeln geänderte Vorkommen.
    func exceptions(of series: DogEvent) -> [DogEvent] { events.filter { $0.exceptionOf?.series == series.id } }

    /// Die Ausnahme für das Vorkommen `day` (Tag laut Regel), falls es eine gibt.
    func exception(of series: DogEvent, on day: Day) -> DogEvent? { event(id: DogEvent.exceptionID(series: series.id, day: day)) }

    /// Wie das Vorkommen `day` der Serie gerade aussieht: einzeln geändert oder so, wie die Regel es vorgibt.
    func shown(_ series: DogEvent, on day: Day) -> DogEvent {
        if let x = exception(of: series, on: day), !x.isCancelled { return x }
        return series.occurrence(on: day)
    }

    /// „Nur dieser Termin“: Das Vorkommen `day` bekommt die Daten von `edited` (Tag, Uhrzeit, Titel, Notiz).
    func saveOccurrence(_ edited: DogEvent, of series: DogEvent, on day: Day) {
        var x = edited
        x.id = DogEvent.exceptionID(series: series.id, day: day)
        x.repetition = ""
        x.repeatUntil = ""
        upsert(x, \.events)
    }

    /// „Nur diesen Termin absagen“. Übernahme und Kommentare bleiben liegen (ohne Vorkommen zeigt sie niemand).
    func cancelOccurrence(of series: DogEvent, on day: Day) {
        upsert(series.cancellation(on: day), \.events)
    }

    /// „Dieser und alle folgenden“: Die Serie endet am Tag davor, ab `day` gilt eine neue mit den Daten von `edited`.
    /// Übernahmen, Kommentare und Ausnahmen ab `day` ziehen mit (um so viele Tage, wie der Beginn verschoben wurde).
    /// Am ersten Vorkommen ist das dasselbe wie „Alle Termine“.
    func saveFollowing(_ edited: DogEvent, of series: DogEvent, from day: Day) {
        guard let first = series.startDay, day > first else { return saveAll(edited, of: series, at: day) }
        if let x = exception(of: series, on: day) { remove(DogEvent.self, id: x.id, \.events) }
        var old = series
        old.repeatUntil = day.adding(days: -1).iso
        var next = edited
        next.id = DogEvent.newID()
        upsert(old, \.events)
        upsert(next, \.events)
        moveTalk(from: series.id, to: next.id, since: day, by: day.days(until: next.startDay ?? day))
    }

    /// „Alle Termine“: Die ganze Serie bekommt die Daten von `edited`; wurde das Vorkommen `day` verschoben, wandert
    /// der Beginn der Serie um dieselben Tage (und mit ihm Übernahmen, Kommentare und Ausnahmen).
    func saveAll(_ edited: DogEvent, of series: DogEvent, at day: Day) {
        if let x = exception(of: series, on: day) { remove(DogEvent.self, id: x.id, \.events) }
        let shift = day.days(until: edited.startDay ?? day)
        var all = edited
        all.id = series.id
        if let s = series.startDay, let e = edited.startDay {
            let begin = s.adding(days: shift)
            all.start = begin.iso
            all.end = edited.endDay.map { $0 > e ? begin.adding(days: e.days(until: $0)).iso : "" } ?? ""
        }
        upsert(all, \.events)
        if shift != 0, let s = series.startDay { moveTalk(from: series.id, to: series.id, since: s, by: shift) }
    }

    /// „Dieser und alle folgenden“ löschen: Die Serie endet am Tag davor. Am ersten Vorkommen: die ganze Serie.
    func deleteFollowing(of series: DogEvent, from day: Day) {
        guard let first = series.startDay, day > first else { return deleteSeries(series) }
        var old = series
        old.repeatUntil = day.adding(days: -1).iso
        upsert(old, \.events)
        for x in exceptions(of: series) where (x.exceptionOf?.day ?? day) >= day { remove(DogEvent.self, id: x.id, \.events) }
    }

    /// Die ganze Serie samt ihren Ausnahmen löschen.
    func deleteSeries(_ series: DogEvent) {
        for x in exceptions(of: series) { remove(DogEvent.self, id: x.id, \.events) }
        remove(DogEvent.self, id: series.id, \.events)
    }

    /// Übernahmen, Kommentare und Ausnahmen der Serie `from` ab dem Tag `since` an die Serie `to` hängen, ihre Tage um
    /// `shift` verschoben. Kommentare für die ganze Serie (ohne Tag) bleiben, wo sie sind.
    private func moveTalk(from: String, to: String, since: Day, by shift: Int) {
        guard from != to || shift != 0 else { return }
        for t in takes where t.eventID == from {
            guard let d = Day(iso: t.d), d >= since else { continue }
            remove(EventTake.self, id: t.id, \.takes)
            upsert(EventTake(eventID: to, day: d.adding(days: shift), who: t.who), \.takes)
        }
        for c in comments where c.eventID == from {
            guard let d = Day(iso: c.d), d >= since else { continue }
            var moved = c
            moved.eventID = to
            moved.d = d.adding(days: shift).iso
            upsert(moved, \.comments)
        }
        for x in events {
            guard let (series, d) = x.exceptionOf, series == from, d >= since else { continue }
            remove(DogEvent.self, id: x.id, \.events)
            var moved = x
            moved.id = DogEvent.exceptionID(series: to, day: d.adding(days: shift))
            upsert(moved, \.events)
        }
    }

    // MARK: Abstimmung am Termin

    /// Wer das Vorkommen am Tag `day` übernimmt; nur, solange es den Termin gibt (Waisen zeigt die App nicht).
    func take(of eventID: String, on day: Day) -> EventTake? {
        guard event(id: eventID) != nil else { return nil }
        return takes.first { $0.id == EventTake.id(eventID: eventID, day: day) }
    }

    /// Übernehmen oder abgeben. `nil` („Niemand“) löscht den Datensatz – ein Grabstein, damit es alle erfahren.
    func setTake(of eventID: String, on day: Day, who: Int?) {
        let id = EventTake.id(eventID: eventID, day: day)
        // Dieselbe Person noch einmal gewählt: nichts schreiben – sonst ginge eine Mitteilung ins Rudel.
        if let who, takes.first(where: { $0.id == id })?.who == who { return }
        if let who {
            upsert(EventTake(eventID: eventID, day: day, who: who), \.takes)
        } else if takes.contains(where: { $0.id == id }) {
            remove(EventTake.self, id: id, \.takes)
        }
    }

    /// Die Kommentare zu einem Vorkommen, ältester zuerst.
    func comments(of event: DogEvent, on day: Day) -> [EventComment] {
        comments.filter { $0.belongs(to: event, on: day) }.sorted { $0.at < $1.at }
    }

    /// Schreibt einen Kommentar am Vorkommen `day`; leerer Text schreibt nichts.
    @discardableResult
    func addComment(to event: DogEvent, on day: Day, text: String, at: Date = Date()) -> EventComment? {
        let c = EventComment(eventID: event.id, day: day, text: text, at: at)
        guard !c.text.isEmpty else { return nil }
        upsert(c, \.comments)
        return c
    }

    func deleteComment(id: String) { remove(EventComment.self, id: id, \.comments) }

    // MARK: Runden

    func save(_ walk: Walk) { upsert(walk, \.walks) }
    func deleteWalk(id: String) { remove(Walk.self, id: id, \.walks) }

    // MARK: Hund

    /// Der Name ohne Leerzeichen am Rand: Ältere Android-Fassungen speicherten ihn ungekürzt („Stella s letzte Runde“).
    var profile: DogProfile {
        var p = profiles.first ?? DogProfile()
        p.name = p.name.trimmingCharacters(in: .whitespacesAndNewlines)
        // Steht kein Gewicht im Profil (etwa weil es von einem anderen Gerät ohne Gewicht kam), gilt das jüngste aus der
        // Gewichtsliste – sonst hieß es im Futter-Reiter „Trag das Gewicht ein“, obwohl es eingetragen ist.
        if p.weightKg == nil, let latest = weights.max(by: { $0.d < $1.d }) { p.weightKg = latest.kg }
        return p
    }
    var hasProfile: Bool { !profile.name.isEmpty }

    func save(_ p: DogProfile) { upsert(p, \.profiles) }

    /// Ein Gewicht je Tag; ein zweites am selben Tag ersetzt das erste. Das Profil folgt dem jüngsten.
    func saveWeight(_ kg: Double, on day: Day = .today) {
        upsert(WeightEntry(d: day.iso, kg: kg), \.weights)
        if let latest = weights.max(by: { $0.d < $1.d }), latest.kg != profile.weightKg {
            var p = profile
            p.weightKg = latest.kg
            save(p)
        }
    }
    func deleteWeight(day: String) { remove(WeightEntry.self, id: day, \.weights) }

    func save(_ v: Vaccination) { upsert(v, \.vaccinations) }
    func deleteVaccination(id: String) { remove(Vaccination.self, id: id, \.vaccinations) }
    func save(_ d: Deworming) { upsert(d, \.dewormings) }
    func deleteDeworming(id: String) { remove(Deworming.self, id: id, \.dewormings) }
    func save(_ m: Medication) { upsert(m, \.meds) }
    func deleteMedication(id: String) { remove(Medication.self, id: id, \.meds) }
    func save(_ n: HealthNote) { upsert(n, \.notes) }
    func deleteNote(id: String) { remove(HealthNote.self, id: id, \.notes) }

    var settings: ToolSettings { toolSettings.first ?? ToolSettings() }
    func save(_ t: ToolSettings) { upsert(t, \.toolSettings) }

    /// Was in den Gesundheitsdaten fällig wird, aufsteigend.
    var dues: [HealthDue] {
        var out: [HealthDue] = []
        for v in vaccinations { if let due = Day(iso: v.next) { out.append(HealthDue(id: "due_\(v.id)", title: v.name.isEmpty ? String(localized: "Impfung") : v.name, kind: "Impfung", last: Day(iso: v.date), due: due)) } }
        for d in dewormings { if let due = Day(iso: d.next) { out.append(HealthDue(id: "due_\(d.id)", title: d.product.isEmpty ? String(localized: "Entwurmung") : d.product, kind: "Entwurmung", last: Day(iso: d.date), due: due)) } }
        for m in meds { if let due = Day(iso: m.to) { out.append(HealthDue(id: "due_\(m.id)", title: m.name.isEmpty ? String(localized: "Medikament") : m.name, kind: "Medikament endet", last: Day(iso: m.from), due: due)) } }
        return out.sorted { $0.due < $1.due }
    }

    /// Fälligkeiten, die sich abhaken lassen (Impfung, Entwurmung).
    var markableDueIDs: Set<String> {
        Set(vaccinations.filter { !$0.next.isEmpty }.map { "due_\($0.id)" } + dewormings.filter { !$0.next.isEmpty }.map { "due_\($0.id)" })
    }

    /// Abhaken lässt sich, was sich wiederholt (Impfung, Entwurmung) und in den nächsten zwei Wochen fällig ist
    /// oder schon überfällig. Medikamente haben nur Beginn und Ende, keine einzelnen Gaben.
    func canMarkDone(_ due: HealthDue, today: Day = .today) -> Bool {
        let repeats = vaccinations.contains { "due_\($0.id)" == due.id } || dewormings.contains { "due_\($0.id)" == due.id }
        return repeats && today.days(until: due.due) <= 14
    }

    /// Impfung oder Entwurmung erledigt: ein neuer Eintrag von heute, der wieder im bisherigen Abstand fällig wird
    /// (ohne bekannten Abstand: Impfung nach einem Jahr, Entwurmung nach drei Monaten). Der alte Eintrag bleibt
    /// als Verlauf, ist aber nicht mehr fällig.
    @discardableResult
    func markDone(_ dueID: String, today: Day = .today) -> Bool {
        func next(from date: String, to due: String, fallback: Day) -> String {
            guard let a = Day(iso: date), let b = Day(iso: due), a < b else { return fallback.iso }
            return today.adding(days: a.days(until: b)).iso
        }
        // Nur, was noch fällig ist: Ein zweiter Tipp (Watch und iPhone, zwei im Rudel) legt sonst eine zweite Auffrischung an.
        if var v = vaccinations.first(where: { "due_\($0.id)" == dueID }), !v.next.isEmpty {
            // Die Kennung des Nachfolgers folgt aus der des Vorgängers: Tippen zwei Geräte ohne Netz „Erledigt“, entsteht
            // derselbe Datensatz statt zwei.
            let renewed = Vaccination(id: "\(v.id)_n", name: v.name, date: today.iso,
                                      next: next(from: v.date, to: v.next, fallback: today.adding(years: 1)), notes: "")
            v.next = ""
            save(v)
            save(renewed)
            return true
        }
        if var d = dewormings.first(where: { "due_\($0.id)" == dueID }), !d.next.isEmpty {
            let renewed = Deworming(id: "\(d.id)_n", product: d.product, date: today.iso,
                                    next: next(from: d.date, to: d.next, fallback: today.adding(months: 3)))
            d.next = ""
            save(d)
            save(renewed)
            return true
        }
        return false
    }

    /// Wer die Runde gelaufen ist, wenn es jemand anderes im Rudel war.
    func changer(of item: some SyncedItem) -> Int? { changedBy["\(type(of: item).kind):\(item.id)"] }

    /// Neue Inhalte vom Server übernehmen.
    func refreshContent(force: Bool = false) async {
        let changed = await content.refresh(force: force)
        if changed.contains(.publicEvents) { seasonal = content.seasonalHints() }
        if changed.contains(.foods) { loadFoods() }
        if changed.contains(.tips) { loadTips() }
    }

    // MARK: Allgemein

    private func upsert<T: SyncedItem>(_ item: T, _ list: ReferenceWritableKeyPath<DogStore, [T]>) {
        var e = item
        e.u = Date().timeIntervalSince1970 * 1000
        if let i = self[keyPath: list].firstIndex(where: { $0.id == e.id }) { self[keyPath: list][i] = e } else { self[keyPath: list].append(e) }
        let key = "\(T.kind):\(e.id)"
        graves[key] = nil
        dirty.insert(key)
        changedBy[key] = nil
        persist()
        onLocalChange?()
    }

    private func remove<T: SyncedItem>(_ type: T.Type, id: String, _ list: ReferenceWritableKeyPath<DogStore, [T]>) {
        self[keyPath: list].removeAll { $0.id == id }
        let key = "\(T.kind):\(id)"
        graves[key] = Date().timeIntervalSince1970 * 1000
        dirty.insert(key)
        persist()
        onLocalChange?()
    }

    private func stamp(of key: String) -> Double? {
        let (kind, id) = Self.split(key)
        switch kind {
        case DogEvent.kind: return events.first { $0.id == id }?.u ?? graves[key]
        case Walk.kind: return walks.first { $0.id == id }?.u ?? graves[key]
        case DogProfile.kind: return profiles.first?.u ?? graves[key]
        case WeightEntry.kind: return weights.first { $0.id == id }?.u ?? graves[key]
        case Vaccination.kind: return vaccinations.first { $0.id == id }?.u ?? graves[key]
        case Deworming.kind: return dewormings.first { $0.id == id }?.u ?? graves[key]
        case Medication.kind: return meds.first { $0.id == id }?.u ?? graves[key]
        case HealthNote.kind: return notes.first { $0.id == id }?.u ?? graves[key]
        case ToolSettings.kind: return toolSettings.first?.u ?? graves[key]
        case FavoriteFood.kind: return favorites.first { $0.id == id }?.u ?? graves[key]
        case TipChecks.kind: return tipChecks.first?.u ?? graves[key]
        case Avatar.kind: return avatars.first { $0.id == id }?.u ?? graves[key]
        case FriendKey.kind: return friendKeys.first { $0.id == id }?.u ?? graves[key]
        case CheckIn.kind: return checkIns.first { $0.id == id }?.u ?? graves[key]
        case Care.kind: return cares.first { $0.id == id }?.u ?? graves[key]
        case Handover.kind: return handovers.first?.u ?? graves[key]
        case HeatCycle.kind: return heats.first { $0.id == id }?.u ?? graves[key]
        case DogDocument.kind: return documents.first { $0.id == id }?.u ?? graves[key]
        case Report.kind: return reports.first { $0.id == id }?.u ?? graves[key]
        case EventTake.kind: return takes.first { $0.id == id }?.u ?? graves[key]
        case EventComment.kind: return comments.first { $0.id == id }?.u ?? graves[key]
        case Reaction.kind: return reactions.first { $0.id == id }?.u ?? graves[key]
        case Reply.kind: return replies.first { $0.id == id }?.u ?? graves[key]
        default: return graves[key]
        }
    }

    private static func split(_ key: String) -> (String, String) {
        let parts = key.split(separator: ":", maxSplits: 1).map(String.init)
        return parts.count == 2 ? (parts[0], parts[1]) : ("", key)
    }

    private var allKeys: [String] {
        events.map { "\(DogEvent.kind):\($0.id)" } + walks.map { "\(Walk.kind):\($0.id)" }
            + profiles.map { "\(DogProfile.kind):\($0.id)" } + weights.map { "\(WeightEntry.kind):\($0.id)" }
            + vaccinations.map { "\(Vaccination.kind):\($0.id)" } + dewormings.map { "\(Deworming.kind):\($0.id)" }
            + meds.map { "\(Medication.kind):\($0.id)" } + notes.map { "\(HealthNote.kind):\($0.id)" } + toolSettings.map { "\(ToolSettings.kind):\($0.id)" }
            + favorites.map { "\(FavoriteFood.kind):\($0.id)" } + tipChecks.map { "\(TipChecks.kind):\($0.id)" }
            + avatars.map { "\(Avatar.kind):\($0.id)" } + friendKeys.map { "\(FriendKey.kind):\($0.id)" }
            + checkIns.map { "\(CheckIn.kind):\($0.id)" } + cares.map { "\(Care.kind):\($0.id)" }
            + handovers.map { "\(Handover.kind):\($0.id)" } + heats.map { "\(HeatCycle.kind):\($0.id)" }
            + documents.map { "\(DogDocument.kind):\($0.id)" } + reports.map { "\(Report.kind):\($0.id)" }
            + takes.map { "\(EventTake.kind):\($0.id)" } + comments.map { "\(EventComment.kind):\($0.id)" }
            + reactions.map { "\(Reaction.kind):\($0.id)" } + replies.map { "\(Reply.kind):\($0.id)" }
    }

    // MARK: Abgleich

    /// Was seit dem letzten Abgleich geändert wurde, im Format des Servers.
    func outgoingRecords() -> [SyncRecord] {
        var out: [SyncRecord] = []
        for key in dirty.sorted() {
            let (kind, id) = Self.split(key)
            let payload: JSONValue?? = switch kind {
            case DogEvent.kind: event(id: id).map { try? JSONValue.from($0) }
            case Walk.kind: walks.first { $0.id == id }.map { try? JSONValue.from($0) }
            case DogProfile.kind: profiles.first.map { try? JSONValue.from($0) }
            case WeightEntry.kind: weights.first { $0.id == id }.map { try? JSONValue.from($0) }
            case Vaccination.kind: vaccinations.first { $0.id == id }.map { try? JSONValue.from($0) }
            case Deworming.kind: dewormings.first { $0.id == id }.map { try? JSONValue.from($0) }
            case Medication.kind: meds.first { $0.id == id }.map { try? JSONValue.from($0) }
            case HealthNote.kind: notes.first { $0.id == id }.map { try? JSONValue.from($0) }
            case ToolSettings.kind: toolSettings.first.map { try? JSONValue.from($0) }
            case FavoriteFood.kind: favorites.first { $0.id == id }.map { try? JSONValue.from($0) }
            case TipChecks.kind: tipChecks.first.map { try? JSONValue.from($0) }
            case Avatar.kind: avatars.first { $0.id == id }.map { try? JSONValue.from($0) }
            case FriendKey.kind: friendKeys.first { $0.id == id }.map { try? JSONValue.from($0) }
            case CheckIn.kind: checkIns.first { $0.id == id }.map { try? JSONValue.from($0) }
            case Care.kind: care(id: id).map { try? JSONValue.from($0) }
            case Handover.kind: handovers.first.map { try? JSONValue.from($0) }
            case HeatCycle.kind: heats.first { $0.id == id }.map { try? JSONValue.from($0) }
            case DogDocument.kind: documents.first { $0.id == id }.map { try? JSONValue.from($0) }
            case Report.kind: reports.first { $0.id == id }.map { try? JSONValue.from($0) }
            case EventTake.kind: takes.first { $0.id == id }.map { try? JSONValue.from($0) }
            case EventComment.kind: comments.first { $0.id == id }.map { try? JSONValue.from($0) }
            case Reaction.kind: reactions.first { $0.id == id }.map { try? JSONValue.from($0) }
            case Reply.kind: replies.first { $0.id == id }.map { try? JSONValue.from($0) }
            default: nil
            }
            // `payload` ist doppelt optional: außen „gibt es den Datensatz“, innen „ließ er sich kodieren“. Was sich nicht
            // kodieren lässt, darf nicht als Löschung hinausgehen – es bleibt offen.
            if case .some(.none) = payload { continue }
            if let payload = payload ?? nil, let stamp = stamp(of: key) {
                out.append(SyncRecord(kind: kind, id: id, updatedAt: stamp, payload: payload))
            } else if let when = graves[key] {
                out.append(SyncRecord(kind: kind, id: id, updatedAt: when, payload: nil))
            }
        }
        return out
    }

    /// Übernimmt, was der Server liefert. Die jüngere Fassung gewinnt – wie auf dem Server.
    /// Was gerade abgeschickt wurde, ist danach nicht mehr offen.
    /// `forced`: Datensätze („<Art>:<id>“), deren Fassung der Server abgelehnt hat (`stale`, `limit`) – seine gilt dann
    /// unbedingt, auch wenn die Uhr dieses Geräts vorgeht. `adjusted`: vom Server gekappte Zeitstempel.
    /// `dropped`: Datensätze, die der Server nie annehmen wird (zu groß, unbekannt) – sie bleiben hier, gehen aber nicht
    /// immer wieder hinaus.
    func applyIncoming(_ records: [SyncRecord], rev newRev: Int, sent: [SyncRecord], forced: Set<String> = [],
                       adjusted: [String: Double] = [:], dropped: Set<String> = []) {
        // Erledigt ist nur, was seit dem Abschicken nicht noch einmal geändert wurde.
        for r in sent {
            let key = "\(r.kind):\(r.id)"
            guard stamp(of: key) == r.updatedAt else { continue }
            dirty.remove(key)
            if let fixed = adjusted[key] { restamp(key, to: fixed) }
        }
        dirty.subtract(dropped)
        for r in records {
            let force = forced.contains("\(r.kind):\(r.id)")
            switch r.kind {
            case DogEvent.kind: merge(r, \.events, force: force)
            case Walk.kind: merge(r, \.walks, force: force)
            case DogProfile.kind: merge(r, \.profiles, force: force)
            case WeightEntry.kind: merge(r, \.weights, force: force)
            case Vaccination.kind: merge(r, \.vaccinations, force: force)
            case Deworming.kind: merge(r, \.dewormings, force: force)
            case Medication.kind: merge(r, \.meds, force: force)
            case HealthNote.kind: merge(r, \.notes, force: force)
            case ToolSettings.kind: merge(r, \.toolSettings, force: force)
            case FavoriteFood.kind: merge(r, \.favorites, force: force)
            case TipChecks.kind: merge(r, \.tipChecks, force: force)
            case Avatar.kind: merge(r, \.avatars, force: force)
            case FriendKey.kind: merge(r, \.friendKeys, force: force)
            case CheckIn.kind: merge(r, \.checkIns, force: force)
            case Care.kind: merge(r, \.cares, force: force)
            case Handover.kind: merge(r, \.handovers, force: force)
            case HeatCycle.kind: merge(r, \.heats, force: force)
            case DogDocument.kind: merge(r, \.documents, force: force)
            case Report.kind: merge(r, \.reports, force: force)
            case EventTake.kind: merge(r, \.takes, force: force)
            case EventComment.kind: merge(r, \.comments, force: force)
            case Reaction.kind: merge(r, \.reactions, force: force)
            case Reply.kind: merge(r, \.replies, force: force)
            default: continue  // Arten, die diese Fassung noch nicht kennt, bleiben auf dem Server.
            }
        }
        rev = newRev
        persist()
    }

    /// Setzt den Zeitstempel eines Datensatzes auf den des Servers (der ihn gekappt hat, weil die Uhr hier vorging).
    private func restamp(_ key: String, to u: Double) {
        func fix<T: SyncedItem>(_ list: ReferenceWritableKeyPath<DogStore, [T]>) {
            let id = Self.split(key).1
            if let i = self[keyPath: list].firstIndex(where: { $0.id == id }) { self[keyPath: list][i].u = u }
        }
        if graves[key] != nil { graves[key] = u; return }
        switch Self.split(key).0 {
        case DogEvent.kind: fix(\.events)
        case Walk.kind: fix(\.walks)
        case DogProfile.kind: fix(\.profiles)
        case WeightEntry.kind: fix(\.weights)
        case Vaccination.kind: fix(\.vaccinations)
        case Deworming.kind: fix(\.dewormings)
        case Medication.kind: fix(\.meds)
        case HealthNote.kind: fix(\.notes)
        case ToolSettings.kind: fix(\.toolSettings)
        case FavoriteFood.kind: fix(\.favorites)
        case TipChecks.kind: fix(\.tipChecks)
        case Avatar.kind: fix(\.avatars)
        case FriendKey.kind: fix(\.friendKeys)
        case CheckIn.kind: fix(\.checkIns)
        case Care.kind: fix(\.cares)
        case Handover.kind: fix(\.handovers)
        case HeatCycle.kind: fix(\.heats)
        case DogDocument.kind: fix(\.documents)
        case Report.kind: fix(\.reports)
        case EventTake.kind: fix(\.takes)
        case EventComment.kind: fix(\.comments)
        case Reaction.kind: fix(\.reactions)
        case Reply.kind: fix(\.replies)
        default: break
        }
    }

    private func merge<T: SyncedItem>(_ r: SyncRecord, _ list: ReferenceWritableKeyPath<DogStore, [T]>, force: Bool = false) {
        let key = "\(T.kind):\(r.id)"
        let localU = stamp(of: key) ?? -1
        guard force || r.updatedAt >= localU else { return }
        // Fehlt `u` (Datensätze aus der Web-App), gilt der Zeitpunkt des Servers – sonst schlüge das Dekodieren fehl.
        var payload = r.payload
        if case .object(var o)? = payload, o["u"] == nil { o["u"] = .number(r.updatedAt); payload = .object(o) }
        if let payload, var item = try? payload.decode(T.self) {
            item.u = r.updatedAt
            if let i = self[keyPath: list].firstIndex(where: { $0.id == item.id }) { self[keyPath: list][i] = item } else { self[keyPath: list].append(item) }
            graves[key] = nil
        } else if payload != nil {
            // Inhalt da, aber nicht zu lesen (neuere Fassung, anderer Typ): Das ist keine Löschung – die Fassung hier bleibt.
            return
        } else {
            self[keyPath: list].removeAll { $0.id == r.id }
            graves[key] = r.updatedAt
        }
        dirty.remove(key)
        changedBy[key] = r.by
    }

    /// Nach dem Anmelden: Alles, was bisher nur auf dem Gerät lag, gehört ins Rudel.
    func markAllChanged() {
        dirty.formUnion(allKeys)
        persist(notify: false)
    }

    /// Wechselt das Rudel. Mit `keepLocal` wandern die Daten dieses Geräts mit hinüber (beim Beitreten),
    /// sonst bleibt das Gerät leer, bis der Abgleich das neue Rudel holt (beim Verlassen).
    func switchPack(to id: Int?, keepLocal: Bool = true) {
        packID = id
        rev = 0
        changedBy = [:]
        if keepLocal {
            dirty.formUnion(allKeys)
        } else {
            events = []
            walks = []
            profiles = []
            weights = []
            vaccinations = []
            dewormings = []
            meds = []
            notes = []
            toolSettings = []
            favorites = []
            tipChecks = []
            avatars = []
            friendKeys = []
            checkIns = []
            cares = []
            handovers = []
            heats = []
            documents = []
            reports = []
            takes = []
            comments = []
            reactions = []
            replies = []
            graves = [:]
            dirty = []
        }
        persist()
    }

    /// Beitreten: Der Hund des Rudels ist der Hund. Profil, Hundebild, Einstellungen und Abgehaktes von hier
    /// gelten nur, wenn das Rudel sie noch nicht hat – sonst überschriebe, wer beim Einrichten schnell den Namen
    /// getippt hat, das ganze Profil der anderen. Alles andere (Termine, Runden, Einträge) wandert mit.
    /// Nach dem ersten Abgleich `claimUnanswered()` aufrufen.
    func joinPack(_ id: Int) {
        switchPack(to: id, keepLocal: true)
        for i in profiles.indices { profiles[i].u = 0 }
        for i in avatars.indices where avatars[i].id == Avatar.dog { avatars[i].u = 0 }
        for i in toolSettings.indices { toolSettings[i].u = 0 }
        for i in tipChecks.indices { tipChecks[i].u = 0 }
        dirty.subtract(Self.yieldingKeys)
        // Hundefreundschaften gehören zum alten Rudel – ihre Schlüssel bekommt das neue nicht.
        dirty.subtract(friendKeys.map { "\(FriendKey.kind):\($0.id)" })
        avatarCache = [:]
        persist()
    }

    /// Was das Rudel beim Beitreten nicht hatte, gehört jetzt ihm.
    func claimUnanswered() {
        let now = Date().timeIntervalSince1970 * 1000
        for i in profiles.indices where profiles[i].u == 0 { profiles[i].u = now; dirty.insert("\(DogProfile.kind):\(profiles[i].id)") }
        for i in avatars.indices where avatars[i].id == Avatar.dog && avatars[i].u == 0 { avatars[i].u = now; dirty.insert("\(Avatar.kind):\(Avatar.dog)") }
        for i in toolSettings.indices where toolSettings[i].u == 0 { toolSettings[i].u = now; dirty.insert("\(ToolSettings.kind):\(toolSettings[i].id)") }
        for i in tipChecks.indices where tipChecks[i].u == 0 { tipChecks[i].u = now; dirty.insert("\(TipChecks.kind):\(tipChecks[i].id)") }
        persist()
    }

    /// „Derselbe Hund“: Übernimmt die Daten eines anderen Hundes auf diesem Gerät, der sich als dieser herausstellt
    /// (beim Einrichten getippt, dann ins Rudel eingeladen). Was das Rudel schon hat, gewinnt, wenn es jünger ist;
    /// Profil, Hundebild, Einstellungen und Abgehaktes des Rudels bleiben in jedem Fall. Hundefreundschaften bleiben
    /// beim anderen Rudel – ihre Schlüssel bekäme das neue nicht.
    func absorb(_ other: DogStore) {
        func take<T: SyncedItem>(_ items: [T], _ list: ReferenceWritableKeyPath<DogStore, [T]>) {
            for item in items {
                let key = "\(T.kind):\(item.id)"
                if Self.yieldingKeys.contains(key), self[keyPath: list].contains(where: { $0.id == item.id }) { continue }
                if let mine = stamp(of: key), mine >= item.u { continue }
                if let i = self[keyPath: list].firstIndex(where: { $0.id == item.id }) { self[keyPath: list][i] = item } else { self[keyPath: list].append(item) }
                graves[key] = nil
                dirty.insert(key)
                changedBy[key] = nil
            }
        }
        take(other.events, \.events)
        take(other.walks, \.walks)
        take(other.profiles, \.profiles)
        take(other.weights, \.weights)
        take(other.vaccinations, \.vaccinations)
        take(other.dewormings, \.dewormings)
        take(other.meds, \.meds)
        take(other.notes, \.notes)
        take(other.toolSettings, \.toolSettings)
        take(other.favorites, \.favorites)
        take(other.tipChecks, \.tipChecks)
        take(other.avatars, \.avatars)
        take(other.checkIns, \.checkIns)
        take(other.cares, \.cares)
        take(other.handovers, \.handovers)
        take(other.heats, \.heats)
        take(other.documents, \.documents)
        take(other.reports, \.reports)
        take(other.takes, \.takes)
        take(other.comments, \.comments)
        take(other.reactions, \.reactions)
        take(other.replies, \.replies)
        avatarCache = [:]
        imageCache = [:]
        persist()
        onLocalChange?()
    }

    /// Eine Runde, die auch dieser Hund mitgelaufen ist: dieselbe Kennung, damit die Listen sie nur einmal zeigen.
    func adopt(_ walk: Walk) {
        guard !walks.contains(where: { $0.id == walk.id }) else { return }
        save(walk)
    }

    /// Die Datei des Hundes löschen (Rudel verlassen, Hund zusammengeführt).
    func deleteFile() {
        try? FileManager.default.removeItem(at: file)
    }

    static let yieldingKeys: Set<String> = ["\(DogProfile.kind):profile", "\(Avatar.kind):\(Avatar.dog)",
                                            "\(ToolSettings.kind):settings", "\(TipChecks.kind):checks"]

    /// Beim Abmelden: Die Daten bleiben auf dem Gerät, die Verbindung zum Rudel nicht.
    func resetSync() {
        packID = nil
        rev = 0
        dirty = []
        changedBy = [:]
        persist(notify: false)
    }

    private func persist(notify: Bool = true) {
        let data = try? JSONEncoder().encode(Saved(events: events, walks: walks, profiles: profiles, weights: weights, vaccinations: vaccinations,
                                                   dewormings: dewormings, meds: meds, notes: notes, toolSettings: toolSettings, favorites: favorites, tipChecks: tipChecks, avatars: avatars, friendKeys: friendKeys, checkIns: checkIns,
                                                   cares: cares, handovers: handovers, heats: heats, documents: documents, reports: reports, takes: takes, comments: comments, reactions: reactions, replies: replies, graves: graves, packID: packID, rev: rev,
                                                   dirty: dirty, changedBy: changedBy))
        try? data?.write(to: file, options: .atomic)
        if notify { onEventsChanged?(events) }
    }
}

#if DEBUG
extension DogStore {
    /// Beispieltermine für Bildschirmfotos: Start mit `-beispiel`.
    func seedExamples() {
        guard events.isEmpty else { return }
        let t = Day.today
        let list = [
            DogEvent(title: String(localized: "Entwurmung"), start: t.adding(days: 12).adding(months: -3), repetition: .quarterly),
            DogEvent(title: String(localized: "Tierarzt: Impfung Tollwut"), start: t.adding(days: 2), time: "10:30", notes: String(localized: "Impfpass mitnehmen")),
            DogEvent(title: String(localized: "Krallen schneiden"), start: t.adding(days: -9), repetition: .monthly),
            DogEvent(title: String(localized: "Hundeschule"), start: t.adding(days: -t.weekdayFromMonday + 5), time: "09:00", repetition: .weekly),
            DogEvent(title: String(localized: "Urlaub an der Ostsee"), start: t.adding(days: 20), end: t.adding(days: 26)),
            DogEvent(title: String(localized: "Zeckenschutz"), start: t, repetition: .monthly),
        ]
        for e in list { save(e) }

        var p = DogProfile()
        p.name = String(localized: "Stella"); p.breed = String(localized: "Zwergpudel"); p.sex = "f"; p.birthdate = t.adding(months: -16).iso
        p.targetWeightKg = 6; p.vetName = String(localized: "Tierarztpraxis am Augarten"); p.vetPhone = "+43 1 234 56 78"
        p.ownerName = String(localized: "Alex"); p.ownerPhone = "+43 660 123 45 67"; p.chip = "040098100123456"
        p.allergies = String(localized: "Verträgt kein Huhn"); p.tracker = true
        // `-vermisst`: Stella ist seit zwei Stunden weg (für den Steckbrief).
        if ProcessInfo.processInfo.arguments.contains("-vermisst") {
            p.lostSince = LostDog.stamp(Date().addingTimeInterval(-2 * 3600))
            p.lostWhere = String(localized: "Augarten, beim Spielplatz")
            p.lostNote = String(localized: "Ängstlich, nicht rufen. Rotes Halsband.")
        }
        save(p)
        // Drei Runden durch den Augarten in Wien, für „Letzte Runden“ und die Woche.
        let park = (lat: 48.2236, lng: 16.3760)
        // `-ohneheute`: Heute noch keine Runde (für die Aufnahme der Startseite).
        let first = ProcessInfo.processInfo.arguments.contains("-ohneheute") ? 1 : 0
        for (back, scale, minutes) in [(first, 1.0, 38.0), (first + 1, 0.8, 31.0), (3, 1.2, 47.0)] {
            let coords = (0...40).map { i -> CLLocationCoordinate2D in
                let a = Double(i) / 40 * 2 * .pi
                return CLLocationCoordinate2D(latitude: park.lat + 0.0042 * scale * sin(a), longitude: park.lng + 0.0056 * scale * cos(a) * (1 + 0.15 * sin(3 * a)))
            }
            let meters = zip(coords, coords.dropFirst()).reduce(0) { $0 + Track.distance($1.0, $1.1) }
            let start = Date().addingTimeInterval(-Double(back) * 86400 - 3 * 3600)
            save(Walk(id: Walk.newID(), start: start.timeIntervalSince1970 * 1000, end: start.addingTimeInterval(minutes * 60).timeIntervalSince1970 * 1000,
                      seconds: minutes * 60, meters: meters, path: Polyline.encode(coords)))
        }
        // Zwergpudel: mit sechs Monaten gut 4 kg, ausgewachsen 6 kg.
        for (m, kg) in [(-10, 4.2), (-8, 4.9), (-6, 5.4), (-4, 5.7), (-2, 5.9), (0, 6.0)] {
            saveWeight(kg, on: t.adding(months: m))
        }
        save(Vaccination(id: newHealthID("vaccinations"), name: "Tollwut", date: t.adding(months: -9).iso, next: t.adding(months: 3).iso))
        save(Vaccination(id: newHealthID("vaccinations"), name: "SHPPi", date: t.adding(months: -11).iso, next: t.adding(days: 25).iso))
        save(Deworming(id: newHealthID("deworming"), product: String(localized: "Milbemax"), date: t.adding(months: -2).iso, next: t.adding(days: 12).iso))
        // Der Alltag: zwei Mahlzeiten laut Übergabe, ein Medikament mit zwei Gaben am Tag, die erste schon gegeben.
        var h = Handover()
        h.meals = [Meal(time: "07:00", amount: String(localized: "60 g Trockenfutter")), Meal(time: "18:00", amount: String(localized: "50 g Trockenfutter, etwas Karotte"))]
        h.food = String(localized: "Trockenfutter im Schrank neben der Spüle, Napf immer mit frischem Wasser.")
        h.treats = String(localized: "Kauknochen ja, Huhn nein (Allergie). Keine Trauben, keine Schokolade.")
        h.routine = String(localized: "Morgens kurz raus, mittags die große Runde, abends noch einmal um den Block. Schläft im Körbchen im Flur.")
        h.commands = String(localized: "Sitz, Platz, Bleib, „Lass es“, „Zu mir“.")
        h.quirks = String(localized: "Hat Angst vor Radfahrer:innen und bellt Skateboards an. Bei Gewitter unter die Decke.")
        h.leash = String(localized: "Im Augarten in der Hundezone frei, sonst an der Leine.")
        h.home = String(localized: "Schlüssel bei Frau Berger, 2. Stock. Leine und Sackerl an der Garderobe.")
        h.contacts = String(localized: "Mama Christine: +43 664 555 12 12")
        save(h)
        var apo = Medication(id: newHealthID("meds"), name: String(localized: "Apoquel"), dose: String(localized: "½ Tablette"),
                             from: t.adding(days: -4).iso, to: t.adding(days: 10).iso)
        apo.times = ["08:00", "20:00"]
        save(apo)
        save(Care(id: Care.medID(t, med: apo.id, slot: "08:00"), d: t.iso, what: Care.med, slot: "08:00",
                  at: Calendar.gregorianLocal.date(bySettingHour: 8, minute: 4, second: 0, of: t.date)!.timeIntervalSince1970 * 1000, medID: apo.id))
        save(HeatCycle(from: t.adding(months: -9).iso, to: t.adding(months: -9).adding(days: 20).iso))
        save(HeatCycle(from: t.adding(months: -3).iso, to: t.adding(months: -3).adding(days: 22).iso))
        var n1 = HealthNote(d: t.adding(days: -1).iso); n1.time = "07:40"; n1.tags = [String(localized: "Erbrochen")]
        n1.text = String(localized: "Morgens Gras gefressen, danach einmal erbrochen. Mittags wieder munter.")
        save(n1)
        var n2 = HealthNote(d: t.adding(days: -16).iso); n2.tags = [String(localized: "Zecke")]
        n2.text = String(localized: "Am Hals entfernt, Stelle leicht gerötet.")
        save(n2)
        // Abstimmung am Termin: Anna (Konto 2 in den Rudeln der Vorführung) übernimmt den Tierarzt und schreibt dazu,
        // Alex antwortet. Wer was geschrieben hat, setzt `Account.demoTwoDogs`.
        if let vet = events.first(where: { $0.title.hasPrefix(String(localized: "Tierarzt")) }), let day = vet.startDay {
            setTake(of: vet.id, on: day, who: 2)
            upsert(EventComment(id: "cmt_demo_anna", eventID: vet.id, day: day, text: String(localized: "Ich bring sie hin, den Impfpass hab ich schon eingepackt."),
                                at: Date().addingTimeInterval(-3 * 3600)), \.comments)
            upsert(EventComment(id: "cmt_demo_alex", eventID: vet.id, day: day, text: String(localized: "Danke dir! Danach gibt's ein Leckerli."),
                                at: Date().addingTimeInterval(-2 * 3600)), \.comments)
        }
    }
}

extension DogStore {
    /// Für Bildschirmfotos: Termine und Runden gelten als von jemand anderem im Rudel geändert.
    func demoSetAvatar(_ a: Avatar) { avatars.removeAll { $0.id == a.id }; avatars.append(a) }

    func demoSetPack(_ id: Int) { packID = id }

    func demoChangedBy(_ account: Int, keys: [String]) {
        for k in keys { changedBy[k] = account }
    }
}
#endif
