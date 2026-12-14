import Foundation

/// Wie oft sich ein Termin wiederholt. Die Schlüssel sind dieselben wie in der Web-App und im Abgleich.
enum Repetition: String, Codable, CaseIterable, Sendable {
    case weekly, biweekly, monthly, quarterly, halfyearly, yearly

    var label: String {
        switch self {
        case .weekly: String(localized: "Jede Woche")
        case .biweekly: String(localized: "Alle zwei Wochen")
        case .monthly: String(localized: "Jeden Monat")
        case .quarterly: String(localized: "Alle drei Monate")
        case .halfyearly: String(localized: "Alle sechs Monate")
        case .yearly: String(localized: "Jedes Jahr")
        }
    }

    /// Der n-te Termin der Serie, immer vom Beginn aus gerechnet: So wandert der 31. nicht
    /// nach einem Februar dauerhaft auf den 28.
    func step(_ start: Day, _ n: Int) -> Day {
        switch self {
        case .weekly: start.adding(days: 7 * n)
        case .biweekly: start.adding(days: 14 * n)
        case .monthly: start.adding(months: n)
        case .quarterly: start.adding(months: 3 * n)
        case .halfyearly: start.adding(months: 6 * n)
        case .yearly: start.adding(years: n)
        }
    }
}

/// Ein eigener Termin, wie ihn die Web-App gespeichert hat und `api/sync.php` abgleicht
/// (Art „event“). Leere Zeichenketten statt `nil`, damit die Nutzlast gleich aussieht.
///
/// Ausnahmen einer Serie („nur dieser Termin“) sind ebenfalls Termine, mit fester Kennung `<Serie>@<JJJJ-MM-TT>`
/// (der Tag, an dem das Vorkommen laut Regel läge). Leerer `start`: Das Vorkommen ist abgesagt. Sonst ersetzt die
/// Ausnahme das Vorkommen mit eigenem Titel, Tag, Uhrzeit und Notiz. Ältere Fassungen sehen eine verschobene Ausnahme
/// als zusätzlichen einmaligen Termin und eine Absage gar nicht (ohne Beginn kein Vorkommen) – nichts geht verloren.
/// Gleiches Format auf Android; Beispiele in `tests/gemeinsam/serien.json`.
struct DogEvent: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    /// Erster Tag, „JJJJ-MM-TT“.
    var start: String
    /// Letzter Tag (einschließlich) bei mehrtägigen Terminen, sonst leer.
    var end: String = ""
    /// Uhrzeit „HH:mm“, leer für ganztägige Termine. Neu in der App; die Web-App kannte nur Tage.
    var time: String = ""
    /// Uhrzeit des Endes „HH:mm“ (am Tag `end`, sonst am ersten Tag); leer: eine Stunde nach Beginn bzw. ganztägig.
    var endTime: String = ""
    var notes: String = ""
    var kind: String = "personal"
    var repetition: String = ""
    var repeatUntil: String = ""
    /// Zeitpunkt der letzten Änderung in Millisekunden – entscheidet beim Abgleich.
    var u: Double = 0

    enum CodingKeys: String, CodingKey {
        case id, title, start, end, time, endTime, notes, kind, repeatUntil, u
        case repetition = "repeat"
    }

    init(id: String = DogEvent.newID(), title: String, start: Day, end: Day? = nil, time: String = "",
         notes: String = "", repetition: Repetition? = nil, repeatUntil: Day? = nil) {
        self.id = id
        self.title = title
        self.start = start.iso
        self.end = end?.iso ?? ""
        self.time = time
        self.notes = notes
        self.repetition = repetition?.rawValue ?? ""
        self.repeatUntil = repeatUntil?.iso ?? ""
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        start = try c.decodeIfPresent(String.self, forKey: .start) ?? ""
        end = try c.decodeIfPresent(String.self, forKey: .end) ?? ""
        time = try c.decodeIfPresent(String.self, forKey: .time) ?? ""
        endTime = try c.decodeIfPresent(String.self, forKey: .endTime) ?? ""
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "personal"
        repetition = try c.decodeIfPresent(String.self, forKey: .repetition) ?? ""
        repeatUntil = try c.decodeIfPresent(String.self, forKey: .repeatUntil) ?? ""
        u = try c.decodeIfPresent(Double.self, forKey: .u) ?? 0
    }

    var startDay: Day? { Day(iso: start) }
    var endDay: Day? { Day(iso: end) }
    var untilDay: Day? { Day(iso: repeatUntil) }
    var rule: Repetition? { Repetition(rawValue: repetition) }

    // MARK: Ausnahmen einer Serie

    /// Die Kennung der Ausnahme für das Vorkommen der Serie `series` am Tag `day`.
    static func exceptionID(series: String, day: Day) -> String { "\(series)@\(day.iso)" }

    /// Bei einer Ausnahme: zu welcher Serie sie gehört und welches Vorkommen (Tag laut Regel) sie ersetzt.
    var exceptionOf: (series: String, day: Day)? {
        guard let at = id.lastIndex(of: "@") else { return nil }
        let series = String(id[..<at])
        let rest = String(id[id.index(after: at)...])
        // Streng „JJJJ-MM-TT“, wie auf Android.
        guard !series.isEmpty, rest.count == 10, let day = Day(iso: rest), day.iso == rest else { return nil }
        return (series, day)
    }

    var isException: Bool { exceptionOf != nil }
    /// Eine Ausnahme ohne Beginn: Das Vorkommen fällt aus.
    var isCancelled: Bool { isException && start.isEmpty }

    /// Das Vorkommen am Tag `day` als einzelner Termin: Beginn `day`, gleiche Dauer, gleiche Regel (für die Anzeige).
    func occurrence(on day: Day) -> DogEvent {
        var e = self
        e.start = day.iso
        if let s = startDay, let last = endDay, last > s { e.end = day.adding(days: s.days(until: last)).iso } else { e.end = "" }
        return e
    }

    /// Die Absage des Vorkommens `day` dieser Serie. Der Titel bleibt, damit „Neu im Rudel“ sagen kann, worum es geht.
    func cancellation(on day: Day) -> DogEvent {
        var e = DogEvent(id: DogEvent.exceptionID(series: id, day: day), title: title, start: day)
        e.start = ""
        return e
    }

    /// Kennung im Format der Web-App: `evt_<Zeit base36><5 Zeichen>`.
    static func newID() -> String {
        let t = String(Int(Date().timeIntervalSince1970 * 1000), radix: 36)
        let r = String((0..<5).map { _ in "abcdefghijklmnopqrstuvwxyz0123456789".randomElement()! })
        return "evt_\(t)\(r)"
    }
}
