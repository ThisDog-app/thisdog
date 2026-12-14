import Foundation

/// Die Abrechnung für Hundesitter:innen, je Monat – nur auf diesem Gerät, nur mit dem, was man selbst
/// gelaufen und versorgt hat. Ein Besuch ist ein Betreuungstag: Wer zweimal am Tag kommt, rechnet ihn trotzdem
/// einmal ab; die Runden zählen dazu nach Zeit.
struct Billing: Sendable {
    /// Sätze je Hund, lokal gemerkt.
    struct Rates: Codable, Hashable, Sendable {
        var hourly: Double?
        var perVisit: Double?

        static func load(_ dog: String, defaults: UserDefaults = .standard) -> Rates {
            defaults.data(forKey: "abrechnung.\(dog)").flatMap { try? JSONDecoder().decode(Rates.self, from: $0) } ?? Rates()
        }

        func save(_ dog: String, defaults: UserDefaults = .standard) {
            defaults.set(try? JSONEncoder().encode(self), forKey: "abrechnung.\(dog)")
        }
    }

    struct Line: Hashable, Sendable {
        typealias Kind = BillingCSV.Kind
        let day: Day
        let kind: Kind
        let minutes: Int
        let meters: Double
        let amount: Double
    }

    let dogName: String
    let month: Day
    let lines: [Line]

    var walks: Int { lines.filter { $0.kind == .walk }.count }
    var minutes: Int { lines.filter { $0.kind == .walk }.reduce(0) { $0 + $1.minutes } }
    var meters: Double { lines.filter { $0.kind == .walk }.reduce(0) { $0 + $1.meters } }
    var cares: Int { lines.filter { $0.kind == .feed || $0.kind == .med }.count }
    var days: Int { lines.filter { $0.kind == .day }.count }
    var total: Double { lines.reduce(0) { $0 + $1.amount } }

    /// `mine`: ob ein Datensatz von mir ist (in der App: keiner aus dem Rudel hat ihn geändert, oder ich selbst).
    /// `span`: der Betreuungszeitraum; ohne ihn zählen die Tage, an denen ich gelaufen bin oder versorgt habe.
    /// Betreuungstage zählen höchstens bis `today` – künftige Tage sind noch nicht geleistet.
    static func make(dogName: String, walks: [Walk], cares: [Care], mine: (any SyncedItem) -> Bool,
                     month: Day, span: (from: Day?, until: Day?)?, rates: Rates, today: Day = .today) -> Billing {
        let first = month.firstOfMonth
        let last = Day(first.year, first.month, Day.daysIn(year: first.year, month: first.month))
        func inMonth(_ d: Day) -> Bool { first <= d && d <= last }
        var lines: [Line] = []
        for w in walks.sorted(by: { $0.start < $1.start }) where inMonth(w.day) && mine(w) {
            let minutes = Int((w.seconds / 60).rounded())
            lines.append(Line(day: w.day, kind: .walk, minutes: minutes, meters: w.meters, amount: (rates.hourly ?? 0) * Double(minutes) / 60))
        }
        for c in cares.sorted(by: { $0.at < $1.at }) {
            guard let d = c.day, inMonth(d), mine(c) else { continue }
            lines.append(Line(day: d, kind: c.what == Care.med ? .med : .feed, minutes: 0, meters: 0, amount: 0))
        }
        var days: Set<Day> = []
        if let span, span.from != nil || span.until != nil {
            var d = max(first, span.from ?? first)
            let end = min(last, span.until ?? last, today)
            while d <= end { days.insert(d); d = d.adding(days: 1) }
        } else {
            days = Set(lines.map(\.day))
        }
        for d in days {
            lines.append(Line(day: d, kind: .day, minutes: 0, meters: 0, amount: rates.perVisit ?? 0))
        }
        return Billing(dogName: dogName, month: first, lines: BillingCSV.sorted(lines.map(\.row)).map(Line.init))
    }

    // MARK: CSV

    /// Deutsche Zahlen ohne Tausenderpunkt, damit eine Tabelle sie als Zahl liest.
    static func number(_ v: Double, digits: Int = 2) -> String {
        v.formatted(.number.precision(.fractionLength(digits)).grouping(.never).locale(Locale(identifier: "de_DE")))
    }

    static let csvHeader = BillingCSV.header

    /// Die Abrechnung aller Hunde als eine Tabelle (Format: `BillingCSV`).
    static func csv(_ list: [Billing]) -> String {
        BillingCSV.text(list.map { (dog: $0.dogName, rows: $0.lines.map(\.row)) })
    }
}

extension Billing.Line {
    var row: BillingCSV.Row { BillingCSV.Row(day: day, kind: kind, minutes: minutes, meters: meters, amount: amount) }
    init(_ r: BillingCSV.Row) { self.init(day: r.day, kind: r.kind, minutes: r.minutes, meters: r.meters, amount: r.amount) }
}

/// Das gemeinsame CSV-Format der Abrechnung – Zeichen für Zeichen gleich auf Android (`BillingCSV` in Billing.kt),
/// geprüft auf beiden mit denselben Beispielen (`tests/gemeinsam/abrechnung.json`):
///
///     Datum;Hund;Art;Minuten;km;Betrag
///     03.11.2026;Luna;Runde;30;1,50;6,00
///     03.11.2026;Luna;Füttern;;;0,00
///     03.11.2026;Luna;Betreuungstag;;;5,00
///     Summe;;;30;1,50;11,00
///
/// - Eine Zeile je Runde, Mahlzeit („Füttern“), Gabe („Medikament“) und Betreuungstag; je Hund ein Block, darin nach
///   Tag, dann in dieser Reihenfolge der Arten, dann wie erfasst.
/// - Kopfzeile und Arten sind fest deutsch, Zahlen mit Komma und ohne Tausenderpunkt – unabhängig von der Sprache des
///   Telefons, damit eine Tabellenvorlage immer passt.
/// - Minuten und km nur bei Runden, dort immer (auch „0“ und „0,00“ ohne aufgezeichnete Strecke); sonst leer.
/// - Gerundet wird jede Zeile auf zwei Stellen; die Summenzeile am Ende (für alle Hunde zusammen) addiert die
///   gerundeten Werte, damit sie zur Summe der Spalte in der Tabelle passt.
/// - „;“ im Hundenamen wird zu „,“. Zeilenende „\n“, auch nach der letzten Zeile. Die Datei bekommt vorn ein BOM
///   (`fileText`), damit Excel die Umlaute erkennt.
enum BillingCSV {
    static let header = "Datum;Hund;Art;Minuten;km;Betrag"
    static let sumLabel = "Summe"
    /// Vor der Datei: das BOM für UTF-8.
    static let bom = "\u{FEFF}"

    /// Die Arten in der Reihenfolge, in der sie an einem Tag stehen. Die Rohwerte sind die Schlüssel der Beispiele.
    enum Kind: String, CaseIterable, Sendable {
        case walk, feed, med, day

        /// In der Tabelle: fest deutsch.
        var csvLabel: String {
            switch self {
            case .walk: "Runde"
            case .feed: "Füttern"
            case .med: "Medikament"
            case .day: "Betreuungstag"
            }
        }

        var order: Int { Kind.allCases.firstIndex(of: self)! }
    }

    struct Row: Hashable, Sendable {
        var day: Day
        var kind: Kind
        var minutes: Int
        var meters: Double
        var amount: Double
    }

    /// Nach Tag und Art; Gleiches bleibt in der Reihenfolge, in der es kam.
    static func sorted(_ rows: [Row]) -> [Row] {
        rows.enumerated().sorted { a, b in
            (a.element.day, a.element.kind.order, a.offset) < (b.element.day, b.element.kind.order, b.offset)
        }.map(\.element)
    }

    /// Auf Hundertstel gerundet, halbe aufwärts (wie `Math.round` auf Android).
    static func hundredths(_ v: Double) -> Int { Int((v * 100).rounded(.toNearestOrAwayFromZero)) }

    /// 1234 → „12,34“.
    static func number(hundredths h: Int) -> String { "\(h / 100)," + String(format: "%02d", h % 100) }

    static func date(_ d: Day) -> String { String(format: "%02d.%02d.%04d", d.day, d.month, d.year) }

    static func text(_ blocks: [(dog: String, rows: [Row])]) -> String {
        var out = [header]
        var minutes = 0, km = 0, amount = 0
        for b in blocks {
            let name = b.dog.replacingOccurrences(of: ";", with: ",")
            for r in sorted(b.rows) {
                let walk = r.kind == .walk
                let k = walk ? Int((r.meters / 10).rounded(.toNearestOrAwayFromZero)) : 0
                let a = hundredths(r.amount)
                if walk { minutes += r.minutes; km += k }
                amount += a
                out.append([date(r.day), name, r.kind.csvLabel, walk ? String(r.minutes) : "", walk ? number(hundredths: k) : "",
                            number(hundredths: a)].joined(separator: ";"))
            }
        }
        out.append([sumLabel, "", "", String(minutes), number(hundredths: km), number(hundredths: amount)].joined(separator: ";"))
        return out.joined(separator: "\n") + "\n"
    }
}
