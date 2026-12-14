import Foundation

// Der Feed („Neues“): Was im Rudel passiert ist, über alle Hunde – Berichte, Runden, Versorgung, Termine, Tagebuch –,
// und was das Rudel dazu sagt: Reaktionen (ein Emoji je Person) und Kommentare (Text oder Sticker). Beides sind eigene
// Datensätze wie am Termin: Niemand überschreibt beim Kommentieren den Bericht eines anderen, und Hundesitter:innen dürfen
// beides auch bei „nur das Nötige“. Wird der Eintrag gelöscht, bleiben sie als Waisen liegen und werden nicht gezeigt.
// Android benutzt dieselben Arten, Felder und Kennungen (`model/Feed.kt`).

/// Ein Eintrag, auf den man reagieren und den man kommentieren kann: „report/<id>“, „walk/<id>“, „care/<id>“.
/// Der Server liest daraus nur, worum es in der Mitteilung geht – die Kennung kennt er ohnehin.
struct FeedRef: Hashable, Sendable {
    enum Kind: String, Sendable { case report, walk, care }
    let kind: Kind
    let id: String

    var key: String { "\(kind.rawValue)/\(id)" }

    init(_ kind: Kind, _ id: String) { self.kind = kind; self.id = id }

    /// Aus „report/<id>“ (Nutzdaten einer Mitteilung, Feld `on` eines Datensatzes).
    init?(key: String) {
        guard let slash = key.firstIndex(of: "/"), let kind = Kind(rawValue: String(key[..<slash])) else { return nil }
        let id = String(key[key.index(after: slash)...])
        guard !id.isEmpty else { return nil }
        self.kind = kind; self.id = id
    }
}

/// Eine Reaktion: ein Emoji je Person und Eintrag. Die Kennung ist festgelegt (`<Eintrag>@<Konto>`), damit ein zweites
/// Gerät derselben Person dieselbe Reaktion schreibt statt einer zweiten.
struct Reaction: SyncedItem, Hashable {
    static let kind = "reaction"
    /// Die Auswahl beim langen Drücken; das Herz ist der schnelle Tipp.
    static let choices = ["❤️", "😂", "😍", "🐾", "👏", "🥹"]
    static let like = "❤️"

    var id: String
    var on: String
    var who: Int
    var emoji: String
    var u: Double = 0

    enum CodingKeys: String, CodingKey { case id, on, who, emoji, u }

    init(on item: FeedRef, who: Int, emoji: String) {
        id = Self.id(on: item, who: who); on = item.key; self.who = who; self.emoji = String(emoji.prefix(8))
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        on = c.or(.on, ""); who = c.or(.who, 0); emoji = c.or(.emoji, Self.like); u = c.or(.u, 0)
    }

    static func id(on item: FeedRef, who: Int) -> String { "\(item.key)@\(who)" }
}

/// Ein Kommentar im Feed: Text, ein Sticker oder beides. Der Autor ist, wer ihn zuletzt geschrieben hat (`changedBy`; nichts
/// heißt: ich). Bearbeiten ist nicht vorgesehen, löschen nur für den Autor. Kennung `<Eintrag>#<Zufall>`.
struct Reply: SyncedItem, Hashable {
    static let kind = "reply"
    static let maxLength = 1000

    var id: String
    var on: String
    var text: String
    /// Ein Emoji oder „icon:<Name>“ für eines der Icons im Stil des Logos; leer ohne Sticker.
    var sticker: String
    /// Wann geschrieben, in ms.
    var at: Double
    var u: Double = 0

    enum CodingKeys: String, CodingKey { case id, on, text, sticker, at, u }

    init(on item: FeedRef, text: String, sticker: String = "", at: Date = Date()) {
        let random = String((0..<8).map { _ in "abcdefghijklmnopqrstuvwxyz0123456789".randomElement()! })
        id = "\(item.key)#\(random)"; on = item.key
        self.text = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxLength))
        self.sticker = sticker
        self.at = at.timeIntervalSince1970 * 1000
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        on = c.or(.on, ""); text = c.or(.text, ""); sticker = c.or(.sticker, ""); at = c.or(.at, 0); u = c.or(.u, 0)
    }

    var atDate: Date { Date(timeIntervalSince1970: at / 1000) }
}

/// Die Sticker zum Kommentieren: Icons im Stil des Logos und ein paar Emojis. Dieselbe Liste auf Android.
enum Sticker {
    static let icons = ["herz", "hund", "napf", "gassi", "park", "sonne", "haken-kreis", "pfeife"]
    static let emojis = ["🐶", "🦴", "🎾", "💩", "😴", "🥰", "🎉", "👍"]
    static var all: [String] { icons.map { "icon:\($0)" } + emojis }

    /// Der Name des Icons bei „icon:<Name>“, sonst `nil` (dann ist es ein Emoji).
    static func icon(_ sticker: String) -> String? {
        sticker.hasPrefix("icon:") ? String(sticker.dropFirst(5)) : nil
    }
}

/// Wann zuletzt in den Feed geschaut wurde – daraus der Punkt am Tab. Auf dem Gerät, nicht im Rudel.
enum FeedSeen {
    static let key = "feedGesehen"

    static var last: Date {
        get {
            let t = UserDefaults.standard.double(forKey: key)
            return t > 0 ? Date(timeIntervalSince1970: t) : .distantPast
        }
        set { UserDefaults.standard.set(newValue.timeIntervalSince1970, forKey: key) }
    }
}

/// Die Texte rund um Reaktionen – an einer Stelle, damit sie sich prüfen lassen.
enum FeedText {
    /// „Anna und 2 weitere“, „Anna, Ben“, „du“
    static func reactors(_ names: [String]) -> String {
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        case 2: return String(localized: "\(names[0]) und \(names[1])")
        default: return String(localized: "\(names[0]) und \(names.count - 1) weitere")
        }
    }

    /// „1 Kommentar“, „3 Kommentare“
    static func replies(_ n: Int) -> String {
        n == 1 ? String(localized: "1 Kommentar") : String(localized: "\(n) Kommentare")
    }

    /// Überschrift eines Tages im Feed.
    static func day(_ d: Day, today: Day = .today) -> String {
        switch d.days(until: today) {
        case 0: return String(localized: "Heute")
        case 1: return String(localized: "Gestern")
        default: return d.longText
        }
    }
}
