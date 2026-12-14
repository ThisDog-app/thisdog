import Foundation

/// Rückfragen beim Eintragen der Versorgung. Anlass: Beim Hundesitten hat jemand zum Testen immer wieder „gefüttert“ angetippt –
/// jedes Mal ging eine Mitteilung ans Rudel, und der Tagesplan stimmte nicht mehr. Die App fragt deshalb nach, wenn ein
/// Eintrag unwahrscheinlich ist, verbietet aber nichts: Wer wirklich früher füttert, tippt „Eintragen“.
/// Reine Funktionen, damit sich die Regeln ohne Oberfläche prüfen lassen.
enum CareCheck {
    /// Mahlzeit oder Gabe mehr als so weit vor ihrer Uhrzeit: nachfragen.
    static let earlyLimit: TimeInterval = 3 * 3600
    /// Zusätzliches Füttern so kurz nach dem letzten: nachfragen.
    static let recentLimit: TimeInterval = 2 * 3600
    /// Ohne Mahlzeiten-Plan gelten drei Fütterungen am Tag als üblich.
    static let usualFeeds = 3

    enum Question: Equatable {
        /// Die Mahlzeit bzw. Gabe um `slot` liegt noch `hours` Stunden in der Zukunft. `med`: Name des Medikaments.
        case early(slot: String, hours: Int, med: String?)
        /// Zuletzt gefüttert um `at` von `by`.
        case recent(at: Date, by: Who)
        /// Heute schon `count`-mal gefüttert.
        case many(count: Int)
    }

    /// Wer einen Eintrag gemacht hat, so wie die Rückfrage und das Detailblatt es sagen.
    enum Who: Equatable {
        case me
        case other(String)
        /// Allein ohne Rudel – dann ist das „von dir“ überflüssig.
        case nobody
    }

    // MARK: Regeln

    /// Wie viele Stunden die Uhrzeit `slot` („HH:mm“) am Tag `day` noch entfernt ist – nur, wenn es mehr als
    /// `earlyLimit` sind; sonst `nil` (keine Rückfrage).
    static func early(slot: String, day: Day = .today, now: Date = Date()) -> Int? {
        guard let (h, m) = SystemCalendar.clock(slot),
              let at = Calendar.gregorianLocal.date(bySettingHour: h, minute: m, second: 0, of: day.date) else { return nil }
        let ahead = at.timeIntervalSince(now)
        guard ahead > earlyLimit else { return nil }
        return Int((ahead / 3600).rounded())
    }

    /// Füttern ohne Plan oder zusätzlich: `feeds` sind die heutigen Fütterungen (laut Plan und zusätzlich), `meals` die
    /// Zahl der Mahlzeiten im Plan (0: kein Plan). Kurz nach dem letzten Mal fragt die App danach, sonst, ob es nicht
    /// schon genug war; `nil`: einfach eintragen.
    static func extraFeed(_ feeds: [Care], meals: Int, now: Date = Date(), who: (Care) -> Who = { _ in .nobody }) -> Question? {
        let past = feeds.filter { $0.at > 0 && $0.atDate <= now }
        if let last = past.max(by: { $0.at < $1.at }), now.timeIntervalSince(last.atDate) < recentLimit {
            return .recent(at: last.atDate, by: who(last))
        }
        let usual = meals > 0 ? meals : usualFeeds
        if feeds.count >= usual { return .many(count: feeds.count) }
        return nil
    }

    /// Ändern und löschen: eigene Einträge immer, die anderer nur als Besitzer:in. Hundesitter:innen sehen fremde nur lesend.
    /// `changer`: wer den Eintrag zuletzt geschrieben hat (`nil`: auf diesem Gerät bzw. noch von niemand anderem).
    static func canEdit(changer: Int?, me: Int?, isOwner: Bool) -> Bool {
        changer == nil || changer == me || isOwner
    }

    // MARK: Texte

    static func time(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }

    static func text(_ q: Question, dog: String) -> String {
        switch q {
        case let .early(slot, hours, med):
            if let med {
                return String(localized: "\(med) um \(slot) ist erst in \(Wording.count(hours, "Stunde", "Stunden")) dran. Schon jetzt eintragen?")
            }
            return String(localized: "Die Mahlzeit um \(slot) ist erst in \(Wording.count(hours, "Stunde", "Stunden")) dran. Schon jetzt eintragen?")
        case let .recent(at, by):
            switch by {
            case .other(let name): return String(localized: "\(dog) wurde schon um \(time(at)) von \(name) gefüttert. Noch einmal?")
            case .me: return String(localized: "\(dog) wurde schon um \(time(at)) von dir gefüttert. Noch einmal?")
            case .nobody: return String(localized: "\(dog) wurde schon um \(time(at)) gefüttert. Noch einmal?")
            }
        case .many(let count):
            return String(localized: "Heute schon \(count)× gefüttert. Wirklich noch einmal?")
        }
    }

    /// Kopf des Detailblatts: „Gefüttert um 7:12 von Andreas“, „Gegeben um 8:04 von dir“.
    static func headline(_ c: Care, who: Who) -> String {
        let t = time(c.atDate)
        let fed = c.what != Care.med
        switch who {
        case .other(let name): return fed ? String(localized: "Gefüttert um \(t) von \(name)") : String(localized: "Gegeben um \(t) von \(name)")
        case .me: return fed ? String(localized: "Gefüttert um \(t) von dir") : String(localized: "Gegeben um \(t) von dir")
        case .nobody: return fed ? String(localized: "Gefüttert um \(t)") : String(localized: "Gegeben um \(t)")
        }
    }
}

/// Der Verlauf der Versorgung: Fütterungen und Gaben der letzten Tage, nach Tagen gruppiert.
enum CareLog {
    static let days = 14

    /// Die Tage mit Einträgen, neuester Tag zuerst; innerhalb eines Tages nach Uhrzeit – so liest man ihn wie den Plan.
    /// Nur die letzten `days` Tage bis heute (einschließlich); Einträge mit Datum in der Zukunft fallen heraus.
    static func grouped(_ cares: [Care], today: Day = .today, days: Int = days, what: String? = nil) -> [(day: Day, cares: [Care])] {
        let first = today.adding(days: -(days - 1))
        var byDay: [Day: [Care]] = [:]
        for c in cares where what == nil || c.what == what {
            guard let d = c.day, d >= first, d <= today else { continue }
            byDay[d, default: []].append(c)
        }
        return byDay.keys.sorted(by: >).map { d in (d, byDay[d]!.sorted { ($0.at, $0.id) < ($1.at, $1.id) }) }
    }
}

/// „Gefüttert · Rückgängig“: Nach jedem Abhaken bleibt der Eintrag sechs Sekunden lang zurücknehmbar. So lange wartet
/// auch der Abgleich (`Account.syncDelay`) – ein schnelles Rückgängig kommt gar nicht erst beim Rudel an.
struct CareUndo: Identifiable, Equatable {
    static let seconds: Double = 6

    let id = UUID()
    /// Der Hund (`DogStore.id`) und der Datensatz.
    let dog: String
    let care: String
    /// „Gefüttert“, „Gegeben“
    let text: String

    /// Löscht den Eintrag sofort – aber nur, solange er noch der eigene ist: Hat inzwischen jemand anderes dieselbe
    /// Mahlzeit abgehakt (feste Kennung), bleibt dessen Eintrag stehen.
    @MainActor func apply(in dogs: Dogs) {
        guard let s = dogs.stores.first(where: { $0.id == dog }), let c = s.care(id: care), s.changer(of: c) == nil else { return }
        s.deleteCare(id: care)
    }
}
