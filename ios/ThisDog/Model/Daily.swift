import Foundation
import UIKit

// Der Alltag mit dem Hund: Füttern, Medikamente, Übergabe an Hundesitter:innen, Läufigkeit, Dokumente und Berichte.
// Alles läuft wie Termine und Runden durch den Abgleich des Rudels, in dem der Hund ist (Arten siehe `kind`).

extension KeyedDecodingContainer {
    /// Ein Feld mit Vorgabe: fehlt es oder hat es den falschen Typ, gilt die Vorgabe. Ältere Fassungen und die
    /// andere App kennen nicht jedes Feld – ein Datensatz soll daran nicht scheitern.
    func or<T: Decodable>(_ key: Key, _ fallback: T) -> T {
        ((try? decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
    }
}

/// Eine Versorgung: eine Mahlzeit oder eine Gabe eines Medikaments. Erledigt heißt: Der Datensatz existiert;
/// rückgängig heißt löschen. Die Kennungen sind festgelegt, damit zwei Geräte, die gleichzeitig abhaken,
/// denselben Datensatz schreiben statt zwei.
struct Care: SyncedItem, Hashable {
    static let kind = "care"
    static let feed = "futter"
    static let med = "med"

    var id: String
    /// „JJJJ-MM-TT“
    var d: String
    /// „futter“ oder „med“
    var what: String
    /// „HH:mm“ laut Plan, leer bei zusätzlichem Füttern.
    var slot = ""
    /// Wann erledigt, in ms.
    var at: Double = 0
    var medID = ""
    var note = ""
    var u: Double = 0

    enum CodingKeys: String, CodingKey { case id, d, what, slot, at, medID, note, u }

    init(id: String, d: String, what: String, slot: String = "", at: Double = Date().timeIntervalSince1970 * 1000, medID: String = "") {
        self.id = id; self.d = d; self.what = what; self.slot = slot; self.at = at; self.medID = medID
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        d = c.or(.d, ""); what = c.or(.what, Care.feed); slot = c.or(.slot, ""); at = c.or(.at, 0)
        medID = c.or(.medID, ""); note = c.or(.note, ""); u = c.or(.u, 0)
    }

    var day: Day? { Day(iso: d) }
    var atDate: Date { Date(timeIntervalSince1970: at / 1000) }

    /// Die Mahlzeit des Plans um `time` („2026-11-14_futter_0800“) – an der Uhrzeit, nicht an der Stelle im Plan: Löscht
    /// oder verschiebt jemand eine Mahlzeit, rutscht „erledigt“ sonst auf die nächste. Steht dieselbe Uhrzeit mehrmals im
    /// Plan, heißt die zweite „…_0800_2“, die dritte „…_3“. Dasselbe Schema auf Android.
    static func mealID(_ day: Day, time: String, occurrence: Int = 1) -> String {
        let hhmm = normalizedClock(time)
        return "\(day.iso)_futter_\(hhmm)" + (occurrence > 1 ? "_\(occurrence)" : "")
    }

    /// Ältere Fassungen (und Altbestand): die Mahlzeit an Stelle `index` des Plans. Nur noch gelesen.
    static func legacyMealID(_ day: Day, _ index: Int) -> String { "\(day.iso)_futter_\(index)" }

    /// „8:00“, „08:00“, „0800“ → „0800“. Ohne lesbare Uhrzeit „0000“.
    static func normalizedClock(_ time: String) -> String {
        let parts = time.split(separator: ":").map { String($0).trimmingCharacters(in: .whitespaces) }
        if parts.count >= 2, let h = Int(parts[0]), let m = Int(parts[1]), (0..<24).contains(h), (0..<60).contains(m) {
            return String(format: "%02d%02d", h, m)
        }
        let digits = time.filter(\.isNumber)
        if digits.count == 4, let h = Int(digits.prefix(2)), let m = Int(digits.suffix(2)), (0..<24).contains(h), (0..<60).contains(m) {
            return digits
        }
        return "0000"
    }
    /// Füttern ohne Plan oder zusätzlich: Jedes Mal ist ein eigener Datensatz.
    static func extraFeedID(_ day: Day) -> String {
        "\(day.iso)_futter_x" + String((0..<6).map { _ in "abcdefghijklmnopqrstuvwxyz0123456789".randomElement()! })
    }
    /// Eine Gabe: Tag, Medikament und Uhrzeit ohne Doppelpunkt („2026-11-12_med_meds_abc_0800“).
    static func medID(_ day: Day, med: String, slot: String) -> String {
        "\(day.iso)_med_\(med)_\(slot.replacingOccurrences(of: ":", with: ""))"
    }
}

/// Eine Mahlzeit im Plan der Übergabe.
struct Meal: Codable, Hashable, Sendable {
    /// „HH:mm“
    var time = ""
    var amount = ""

    enum CodingKeys: String, CodingKey { case time, amount }
    init(time: String = "", amount: String = "") { self.time = time; self.amount = amount }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        time = c.or(.time, ""); amount = c.or(.amount, "")
    }
}

/// Der Übergabe-Steckbrief: Was Hundesitter:innen wissen müssen. Ein einziger Datensatz je Hund.
/// Die Mahlzeiten steuern zugleich die Abhakliste „Heute“.
struct Handover: SyncedItem, Hashable {
    static let kind = "handover"
    var id = "handover"
    var meals: [Meal] = []
    var food = ""
    var treats = ""
    var routine = ""
    var commands = ""
    var quirks = ""
    var leash = ""
    var home = ""
    var contacts = ""
    var notes = ""
    var u: Double = 0

    enum CodingKeys: String, CodingKey { case id, meals, food, treats, routine, commands, quirks, leash, home, contacts, notes, u }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.or(.id, "handover"); meals = c.or(.meals, [])
        food = c.or(.food, ""); treats = c.or(.treats, ""); routine = c.or(.routine, ""); commands = c.or(.commands, "")
        quirks = c.or(.quirks, ""); leash = c.or(.leash, ""); home = c.or(.home, ""); contacts = c.or(.contacts, "")
        notes = c.or(.notes, ""); u = c.or(.u, 0)
    }

    /// Die Textfelder in der Reihenfolge der App, mit Beschriftung.
    static var fields: [(key: WritableKeyPath<Handover, String>, title: String, prompt: String)] { [
        (\.food, String(localized: "Futter"), String(localized: "Sorte, wo es steht, wie viel Wasser")),
        (\.treats, String(localized: "Leckerli und Verbotenes"), String(localized: "Was erlaubt ist und was nicht")),
        (\.routine, String(localized: "Tagesablauf"), String(localized: "Wann raus, wann Ruhe, wo geschlafen wird")),
        (\.commands, String(localized: "Kommandos"), String(localized: "Welche Wörter der Hund kennt")),
        (\.quirks, String(localized: "Eigenheiten und Ängste"), String(localized: "Gewitter, andere Hunde, Radfahrer:innen …")),
        (\.leash, String(localized: "Leine und Freilauf"), String(localized: "Wo frei laufen geht, wo nicht")),
        (\.home, String(localized: "Wohnung und Schlüssel"), String(localized: "Schlüssel, Alarmanlage, wo die Leine hängt")),
        (\.contacts, String(localized: "Weitere Kontakte"), String(localized: "Nachbar:innen, Familie, Notfallnummer")),
        (\.notes, String(localized: "Sonstiges"), String(localized: "Was sonst noch wichtig ist")),
    ] }

    var isEmpty: Bool { meals.isEmpty && Self.fields.allSatisfy { self[keyPath: $0.key].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }
}

/// Eine Läufigkeit. `to` leer: läuft noch.
struct HeatCycle: SyncedItem, Hashable {
    static let kind = "heat"
    var id: String
    var from: String
    var to = ""
    var notes = ""
    var u: Double = 0

    enum CodingKeys: String, CodingKey { case id, from, to, notes, u }

    init(id: String = newHealthID("heat"), from: String, to: String = "", notes: String = "") {
        self.id = id; self.from = from; self.to = to; self.notes = notes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        from = c.or(.from, ""); to = c.or(.to, ""); notes = c.or(.notes, ""); u = c.or(.u, 0)
    }

    var fromDay: Day? { Day(iso: from) }
    var toDay: Day? { Day(iso: to) }
    var isRunning: Bool { to.isEmpty }
}

/// Wann die nächste Läufigkeit zu erwarten ist: Der Abstand ist das Mittel der Abstände zwischen den bisherigen
/// Beginnen (ab zwei Einträgen), sonst ein halbes Jahr; die Dauer das Mittel der abgeschlossenen, sonst drei Wochen.
enum HeatForecast {
    static let defaultInterval = 182
    static let defaultDuration = 21

    static func next(_ cycles: [HeatCycle]) -> (from: Day, to: Day)? {
        let starts = cycles.compactMap(\.fromDay).sorted()
        guard let last = starts.last else { return nil }
        let gaps = zip(starts, starts.dropFirst()).map { $0.days(until: $1) }.filter { $0 > 0 }
        let interval = gaps.isEmpty ? defaultInterval : Int((Double(gaps.reduce(0, +)) / Double(gaps.count)).rounded())
        let from = last.adding(days: interval)
        return (from, from.adding(days: duration(cycles)))
    }

    static func duration(_ cycles: [HeatCycle]) -> Int {
        let done = cycles.compactMap { c -> Int? in
            guard let a = c.fromDay, let b = c.toDay, a <= b else { return nil }
            return a.days(until: b)
        }
        return done.isEmpty ? defaultDuration : Int((Double(done.reduce(0, +)) / Double(done.count)).rounded())
    }

    /// Kalender: jede Läufigkeit als Zeitraum, dazu die erwartete, wenn sie noch kommt oder gerade läuft.
    static func entries(_ cycles: [HeatCycle], today: Day = .today) -> [CalendarEntry] {
        var out: [CalendarEntry] = []
        for c in cycles {
            guard let a = c.fromDay else { continue }
            // Läuft sie noch, steht sie bis zum erwarteten Ende im Kalender, mindestens bis heute.
            let b = c.toDay ?? max(a.adding(days: duration(cycles)), today)
            out.append(CalendarEntry(id: "heat_\(c.id)", eventID: nil, title: String(localized: "Läufigkeit"), start: a, end: max(a, b),
                                     time: "", notes: c.notes, kind: .health, repetition: nil, tipSlug: ""))
        }
        // Läuft gerade eine, ist die erwartete die übernächste – die steht ohnehin noch in der Zukunft.
        if let n = next(cycles), today <= n.to {
            out.append(CalendarEntry(id: "heat_expected", eventID: nil, title: String(localized: "Läufigkeit erwartet"), start: n.from, end: n.to,
                                     time: "", notes: "", kind: .health, repetition: nil, tipSlug: ""))
        }
        return out
    }
}

/// Ein Dokument des Hundes als Bild: Impfpass, Versicherung, Befund …
struct DogDocument: SyncedItem, Hashable {
    static let kind = "doc"
    var id: String
    var title = ""
    var category = "sonstiges"
    var d = ""
    var jpeg = ""
    var u: Double = 0

    enum CodingKeys: String, CodingKey { case id, title, category, d, jpeg, u }

    init(id: String = newHealthID("doc"), title: String, category: String, d: String = Day.today.iso, jpeg: String) {
        self.id = id; self.title = title; self.category = category; self.d = d; self.jpeg = jpeg
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = c.or(.title, ""); category = c.or(.category, "sonstiges"); d = c.or(.d, ""); jpeg = c.or(.jpeg, ""); u = c.or(.u, 0)
    }

    static let categories: [(String, String)] = [
        ("impfpass", String(localized: "Impfpass")), ("versicherung", String(localized: "Versicherung")),
        ("befund", String(localized: "Befund")), ("vertrag", String(localized: "Vertrag")), ("sonstiges", String(localized: "Sonstiges")),
    ]

    var categoryLabel: String { Self.categories.first { $0.0 == category }?.1 ?? String(localized: "Sonstiges") }
    var displayTitle: String { title.isEmpty ? categoryLabel : title }

    /// Lange Seite 1600 px, damit Text auf einem Befund lesbar bleibt; der Server nimmt 420 000 Zeichen.
    static let maxSide: CGFloat = 1600
    static let maxLength = 280_000
}

/// Ein Bericht: ein paar Zeilen, auf Wunsch mit Foto – meist von Hundesitter:innen an die Besitzer:innen.
struct Report: SyncedItem, Hashable {
    static let kind = "report"
    var id: String
    var d: String
    /// „HH:mm“
    var time = ""
    var text = ""
    var jpeg = ""
    var u: Double = 0

    enum CodingKeys: String, CodingKey { case id, d, time, text, jpeg, u }

    init(id: String = newHealthID("rep"), at date: Date = Date(), text: String, jpeg: String = "") {
        self.id = id
        d = Day(date: date).iso
        let c = Calendar.gregorianLocal.dateComponents([.hour, .minute], from: date)
        time = String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
        self.text = text
        self.jpeg = jpeg
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        d = c.or(.d, ""); time = c.or(.time, ""); text = c.or(.text, ""); jpeg = c.or(.jpeg, ""); u = c.or(.u, 0)
    }

    /// Wann geschrieben – aus Tag und Uhrzeit, sonst aus dem Stand.
    var date: Date {
        guard let day = Day(iso: d) else { return Date(timeIntervalSince1970: u / 1000) }
        let parts = time.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2 else { return day.date }
        return Calendar.gregorianLocal.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: day.date) ?? day.date
    }

    static let maxSide: CGFloat = 1200
    static let maxLength = 150_000
}

/// Was unterwegs passiert ist: Pipi, Kot, Erbrochen, Durchfall – mit Zeit und, wenn bekannt, Ort.
struct WalkMark: Codable, Hashable, Sendable {
    /// ms seit 1970
    var t: Double
    var k: String
    var lat: Double?
    var lng: Double?

    static let kinds: [(key: String, title: String)] = [
        ("pipi", String(localized: "Pipi")), ("kot", String(localized: "Kot")),
        ("erbrochen", String(localized: "Erbrochen")), ("durchfall", String(localized: "Durchfall")),
    ]
    /// Was ins Gesundheitstagebuch gehört.
    static let health: Set<String> = ["erbrochen", "durchfall"]

    static func title(_ k: String) -> String { kinds.first { $0.key == k }?.title ?? k }

    var date: Date { Date(timeIntervalSince1970: t / 1000) }
}

/// Bilder für den Abgleich: lange Seite höchstens `side`, JPEG-Qualität 0,6; passt es nicht unter `maxLength`
/// Zeichen Base64, wird das Bild kleiner – die Qualität bleibt, damit Schrift auf einem Dokument lesbar bleibt.
enum SyncImage {
    static let quality = 0.6

    static func prepare(_ data: Data, side: CGFloat, maxLength: Int) -> String? {
        guard let image = PickedPhoto.image(data, maxPixel: side) else { return nil }
        return prepare(image, side: side, maxLength: maxLength)
    }

    static func prepare(_ image: UIImage, side: CGFloat, maxLength: Int) -> String? {
        let longest = max(image.size.width, image.size.height)
        guard longest > 0 else { return nil }
        var target = min(side, longest)
        while target >= 160 {
            let k = target / longest
            let size = CGSize(width: max(1, (image.size.width * k).rounded()), height: max(1, (image.size.height * k).rounded()))
            let small = UIGraphicsImageRenderer(size: size, format: .photo).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
            if let s = small.jpegData(compressionQuality: quality)?.base64EncodedString(), s.count <= maxLength { return s }
            target *= 0.8
        }
        return nil
    }
}
