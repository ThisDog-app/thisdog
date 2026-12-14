import Foundation

// Abstimmung am Termin: wer ein Vorkommen übernimmt und was das Rudel dazu schreibt. Beides sind eigene Datensätze,
// keine Felder am Termin – so überschreibt niemand beim Kommentieren den Termin eines anderen (der Abgleich gewinnt je
// Datensatz), und Hundesitter:innen dürfen beides auch bei „nur das Nötige“. Wird der Termin gelöscht, bleiben sie als Waisen
// liegen; angezeigt wird nur, was zu einem bestehenden Termin gehört.

/// Wer ein Vorkommen eines Termins übernimmt („Andreas bringt Luna am Do zum Tierarzt“). „Niemand“ heißt: Es gibt
/// keinen Datensatz. Die Kennung ist festgelegt (`<Termin>@<Tag>`), damit zwei Geräte, die gleichzeitig „Ich übernehme“
/// tippen, denselben Datensatz schreiben – der jüngere gewinnt.
struct EventTake: SyncedItem, Hashable {
    static let kind = "take"

    var id: String
    var eventID: String
    /// Der Tag des Vorkommens, „JJJJ-MM-TT“; bei einmaligen Terminen der Beginn.
    var d: String
    /// Konto im Rudel.
    var who: Int
    var u: Double = 0

    enum CodingKeys: String, CodingKey { case id, eventID, d, who, u }

    init(eventID: String, day: Day, who: Int) {
        id = Self.id(eventID: eventID, day: day)
        self.eventID = eventID; d = day.iso; self.who = who
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        eventID = c.or(.eventID, ""); d = c.or(.d, ""); who = c.or(.who, 0); u = c.or(.u, 0)
    }

    static func id(eventID: String, day: Day) -> String { "\(eventID)@\(day.iso)" }
}

/// Ein Kommentar am Termin. Der Autor ist, wer ihn zuletzt geschrieben hat (`changedBy` im Abgleich; nichts heißt: ich).
/// Bearbeiten ist nicht vorgesehen, löschen nur für den Autor.
struct EventComment: SyncedItem, Hashable {
    static let kind = "comment"
    static let maxLength = 1000

    var id: String
    var eventID: String
    /// Das Vorkommen, an dem kommentiert wurde; leer: für die ganze Serie.
    var d: String
    var text: String
    /// Wann geschrieben, in ms.
    var at: Double
    var u: Double = 0

    enum CodingKeys: String, CodingKey { case id, eventID, d, text, at, u }

    init(id: String = newHealthID("cmt"), eventID: String, day: Day?, text: String, at: Date = Date()) {
        self.id = id; self.eventID = eventID; d = day?.iso ?? ""
        self.text = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxLength))
        self.at = at.timeIntervalSince1970 * 1000
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        eventID = c.or(.eventID, ""); d = c.or(.d, ""); text = c.or(.text, ""); at = c.or(.at, 0); u = c.or(.u, 0)
    }

    var atDate: Date { Date(timeIntervalSince1970: at / 1000) }

    /// Gehört der Kommentar zu diesem Vorkommen? Bei einmaligen Terminen gilt jeder – ihr Tag kann sich verschoben
    /// haben. Bei Serien nur die des Tages und die für die ganze Serie (leeres `d`).
    func belongs(to event: DogEvent, on day: Day) -> Bool {
        guard eventID == event.id else { return false }
        return event.rule == nil || d.isEmpty || d == day.iso
    }
}

/// Die Texte rund um Übernahmen und Kommentare – an einer Stelle, damit Kalender, Startseite und Erinnerung gleich
/// sprechen und es sich prüfen lässt.
enum EventTalk {
    /// Meta-Zeile im Kalender: „übernimmt Andreas“ bzw. „übernimmst du“.
    static func takeLine(name: String, isMe: Bool) -> String {
        isMe ? String(localized: "übernimmst du") : String(localized: "übernimmt \(name)")
    }

    /// Tagesplan: „Tierarzt 10:00 – du übernimmst“.
    static func planTitle(_ title: String, time: String) -> String {
        time.isEmpty ? String(localized: "\(title) – du übernimmst") : String(localized: "\(title) \(time) – du übernimmst")
    }

    /// „Neu im Rudel“: „Andreas: übernimmt Tierarzt“, wenn er selbst übernimmt; teilt er jemand anderem zu,
    /// „Andreas: Anna übernimmt Tierarzt“ bzw. „Andreas: du übernimmst Tierarzt“.
    static func newsTake(name: String, title: String, taker: String? = nil, takerIsMe: Bool = false) -> String {
        if takerIsMe { return String(localized: "\(name): du übernimmst \(title)") }
        if let taker { return String(localized: "\(name): \(taker) übernimmt \(title)") }
        return String(localized: "\(name): übernimmt \(title)")
    }
    /// „Neu im Rudel“: „Anna: „Ich kann erst ab 11.““.
    /// Nur die erste Zeile – wie auf Android.
    static func newsComment(name: String, text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        return String(localized: "\(name): „\(line)“")
    }

    /// Erinnerung: „Übernimmt Andreas“.
    static func reminderLine(name: String) -> String { String(localized: "Übernimmt \(name)") }

    /// Das Vorkommen einer Serie: „Do 20.11.“.
    static func occurrence(_ d: Day) -> String { "\(Day.weekdayShort[d.weekdayFromMonday]) \(d.day).\(d.month)." }

    /// Ein angefangener Kommentar, der beim Schließen verloren ginge (nur Leerzeichen zählen nicht).
    static func isPending(_ draft: String) -> Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Die Rückfrage im Termin-Editor: nur Termin geändert „Erst sichern?“, nur Kommentar „Erst senden?“,
    /// beides „Sichern und senden“ – so sagt der Button, was er tut.
    static func wording(eventChanged: Bool, commentPending: Bool) -> DraftWording {
        switch (eventChanged, commentPending) {
        case (true, true): .saveAndComment
        case (false, true): .comment
        default: .save
        }
    }

    /// Wann ein Kommentar geschrieben wurde: „heute 14:10“, „gestern 9:05“, sonst „Mo 10.11., 14:10“.
    static func when(_ date: Date, now: Date = Date()) -> String {
        let day = Day(date: date)
        let c = Calendar.gregorianLocal.dateComponents([.hour, .minute], from: date)
        let time = String(format: "%d:%02d", c.hour ?? 0, c.minute ?? 0)
        switch day.days(until: Day(date: now)) {
        case 0: return String(localized: "heute \(time)")
        case 1: return String(localized: "gestern \(time)")
        default: return "\(occurrence(day)), \(time)"
        }
    }
}
