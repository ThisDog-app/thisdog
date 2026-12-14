import CoreLocation
import Foundation

/// Eine Gassirunde. Gespeichert und abgeglichen wie ein Termin (Art „walk“); die Strecke steht
/// geglättet und als „Encoded Polyline“ darin, damit eine lange Runde in einen Datensatz passt.
struct Walk: Codable, Identifiable, Hashable, Sendable {
    var id: String
    /// Beginn und Ende in Millisekunden seit 1970, wie alle Zeitstempel im Abgleich.
    var start: Double
    var end: Double
    /// Gelaufene Zeit ohne Pausen, in Sekunden.
    var seconds: Double
    var meters: Double
    /// Strecke, kodiert nach dem Polyline-Verfahren (5 Nachkommastellen, etwa 1 m genau).
    var path: String
    var notes: String = ""
    /// Pipi, Kot, Erbrochen, Durchfall unterwegs.
    var marks: [WalkMark] = []
    /// Nachgetragen statt aufgezeichnet: ohne Strecke auf der Karte.
    var manual = false
    var u: Double = 0

    var startDate: Date { Date(timeIntervalSince1970: start / 1000) }
    var day: Day { Day(date: startDate) }
    var coordinates: [CLLocationCoordinate2D] { Polyline.decode(path) }

    /// Minuten je Kilometer, wenn genug gelaufen wurde, um es zu sagen.
    var pace: Double? { meters >= 100 ? seconds / 60 / (meters / 1000) : nil }

    /// Wie oft welche Markierung vorkam, in der Reihenfolge der Buttons – mit den Uhrzeiten.
    var markSummary: [(key: String, title: String, times: [Date])] {
        WalkMark.kinds.compactMap { k in
            let times = marks.filter { $0.k == k.key }.map(\.date).sorted()
            return times.isEmpty ? nil : (k.key, k.title, times)
        }
    }

    static func newID() -> String {
        DogEvent.newID().replacingOccurrences(of: "evt_", with: "walk_")
    }
}

extension Walk {
    enum CodingKeys: String, CodingKey { case id, start, end, seconds, meters, path, notes, marks, manual, u }

    /// Ältere Runden kennen Markierungen und „nachgetragen“ noch nicht – und manche nicht einmal die Notiz.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        start = c.or(.start, 0)
        end = c.or(.end, start)
        seconds = c.or(.seconds, 0)
        meters = c.or(.meters, 0)
        path = c.or(.path, "")
        notes = c.or(.notes, "")
        marks = c.or(.marks, [])
        manual = c.or(.manual, false)
        u = c.or(.u, 0)
    }
}
