import Foundation

/// Was heute für einen Hund zu tun ist, als Abhakliste: Mahlzeiten laut Übergabe, Gaben der Medikamente,
/// die Runde und was an Impfung oder Entwurmung fällig ist. Rein berechnet aus den Daten des Hundes – so sieht
/// jeder im Rudel dieselbe Liste, und was einer abhakt, ist bei allen erledigt.
@MainActor
struct DayPlan {
    enum Kind: Hashable {
        /// Die Mahlzeit an dieser Stelle von `handover.meals`.
        case meal(Int)
        /// Kein Mahlzeiten-Plan: eine Zeile, die zählt, wie oft gefüttert wurde.
        case feed
        case dose(med: String, slot: String)
        case walk
        case due(String)
        /// Ein Termin von heute, den ich übernehme – nur ein Hinweis, abhaken lässt er sich nicht. `day`: das
        /// Vorkommen (Tag laut Regel), an dem die Übernahme hängt.
        case event(String, day: Day)
    }

    struct Row: Identifiable, Hashable {
        let kind: Kind
        let title: String
        /// Menge, Dosis, „2 Runden, 64 Min.“
        let detail: String
        /// „HH:mm“ oder leer
        let time: String
        let done: Bool
        /// Der Datensatz, der die Zeile erledigt (wer, wann) – beim Füttern ohne Plan das letzte Mal.
        let care: Care?
        /// Füttern ohne Plan: wie oft heute; Runde: wie viele Runden.
        var count = 0

        var id: String {
            switch kind {
            case .meal(let i): "meal_\(i)"
            case .feed: "feed"
            case .dose(let m, let s): "dose_\(m)_\(s)"
            case .walk: "walk"
            case .due(let d): d
            case .event(let e, let d): "event_\(e)_\(d.iso)"
            }
        }

        /// Hinweise zählen nicht mit („2 von 5“), sie lassen sich nicht abhaken.
        var isHint: Bool { if case .event = kind { true } else { false } }
    }

    let day: Day
    let rows: [Row]
    /// Gibt es einen Mahlzeiten-Plan?
    let hasMeals: Bool

    /// `me`: mein Konto – dann stehen heutige Termine, die ich übernehme, mit im Plan.
    init(store: DogStore, day: Day = .today, me: Int? = nil) {
        self.day = day
        var timed: [Row] = []
        let meals = store.handover.meals
        hasMeals = !meals.isEmpty
        for (i, m) in meals.enumerated() {
            let c = store.mealCare(i, on: day)
            timed.append(Row(kind: .meal(i), title: String(localized: "Füttern"), detail: m.amount, time: m.time, done: c != nil, care: c))
        }
        for med in store.meds where !med.times.isEmpty && med.runs(on: day) {
            for slot in Set(med.times).sorted() {
                let c = store.care(id: Care.medID(day, med: med.id, slot: slot))
                timed.append(Row(kind: .dose(med: med.id, slot: slot), title: med.label, detail: "", time: slot, done: c != nil, care: c))
            }
        }
        if let me {
            // An jedem Tag, den das Vorkommen abdeckt (wie Android) – die Übernahme hängt am Tag des Vorkommens
            // (bei einzeln verschobenen am Tag laut Regel).
            for e in CalendarBuilder.expand(store.events, today: day) where e.start <= day && day <= e.end {
                guard let id = e.eventID, store.take(of: id, on: e.occurrenceDay)?.who == me else { continue }
                timed.append(Row(kind: .event(id, day: e.occurrenceDay), title: EventTalk.planTitle(e.plainTitle, time: e.time), detail: "",
                                 time: e.time, done: false, care: nil))
            }
        }
        // Nach Uhrzeit, bei gleicher Zeit die Mahlzeit zuerst – so liest man den Tag von oben nach unten.
        var out = timed.enumerated().sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }.map(\.element)
        if meals.isEmpty {
            let fed = store.cares.filter { $0.d == day.iso && $0.what == Care.feed }.sorted { $0.at < $1.at }
            let detail = fed.isEmpty ? String(localized: "Noch nicht gefüttert") : fed.count == 1 ? String(localized: "Einmal gefüttert") : String(localized: "\(fed.count)-mal gefüttert")
            out.insert(Row(kind: .feed, title: String(localized: "Füttern"), detail: detail, time: "", done: !fed.isEmpty, care: fed.last, count: fed.count), at: 0)
        }
        let walks = store.walks.filter { $0.day == day }
        let minutes = Int((walks.reduce(0) { $0 + $1.seconds } / 60).rounded())
        let walkDetail = walks.isEmpty ? String(localized: "Noch keine Runde")
            : walks.count == 1 ? String(localized: "Eine Runde, \(minutes) Min.") : String(localized: "\(walks.count) Runden, \(minutes) Min.")
        out.append(Row(kind: .walk, title: String(localized: "Runde"), detail: walkDetail, time: "", done: !walks.isEmpty, care: nil, count: walks.count))
        // Was bis heute fällig ist und sich abhaken lässt (Impfung, Entwurmung).
        for d in store.dues where d.due <= day && store.markableDueIDs.contains(d.id) {
            let n = d.due.days(until: day)
            let line = n == 0 ? String(localized: "\(d.kind), heute fällig") : n == 1 ? String(localized: "\(d.kind), seit gestern fällig") : String(localized: "\(d.kind), seit \(n) Tagen fällig")
            out.append(Row(kind: .due(d.id), title: d.title, detail: line, time: "", done: false, care: nil))
        }
        rows = out
    }

    /// Was sich abhaken lässt – ohne die Hinweise auf übernommene Termine.
    var checkable: [Row] { rows.filter { !$0.isHint } }
    var doneCount: Int { checkable.filter(\.done).count }
    var openCount: Int { checkable.count - doneCount }

    /// Eine Zeile für „Alle Hunde heute“: „1 von 2 Mahlzeiten · 1 Runde · Medikament offen“.
    var summary: String {
        var parts: [String] = []
        let meals = rows.filter { if case .meal = $0.kind { true } else { false } }
        if !meals.isEmpty {
            parts.append(meals.count == 1 ? String(localized: "\(meals.filter(\.done).count) von 1 Mahlzeit")
                                          : String(localized: "\(meals.filter(\.done).count) von \(meals.count) Mahlzeiten"))
        } else if let feed = rows.first(where: { $0.kind == .feed }) {
            parts.append(feed.count == 0 ? String(localized: "Nicht gefüttert") : feed.count == 1 ? String(localized: "Einmal gefüttert") : String(localized: "\(feed.count)-mal gefüttert"))
        }
        if let walk = rows.first(where: { $0.kind == .walk }) {
            parts.append(walk.count == 0 ? String(localized: "Keine Runde") : walk.count == 1 ? String(localized: "1 Runde") : String(localized: "\(walk.count) Runden"))
        }
        let doses = rows.filter { if case .dose = $0.kind { true } else { false } }
        if !doses.isEmpty {
            parts.append(doses.allSatisfy(\.done) ? String(localized: "Medikament gegeben") : String(localized: "Medikament offen"))
        }
        let dues = rows.filter { if case .due = $0.kind { true } else { false } }.count
        if dues > 0 { parts.append(dues == 1 ? String(localized: "1 fällig") : String(localized: "\(dues) fällig")) }
        return parts.joined(separator: " · ")
    }
}

/// Gaben der nächsten Tage für die Erinnerungen, je Hund.
struct MedDose: Hashable, Sendable {
    let dog: String
    let dogName: String
    let med: String
    let title: String
    let dose: String
    let day: Day
    let slot: String
    let at: Date

    /// Die noch offenen Gaben ab `now` für `days` Tage, aufsteigend.
    @MainActor
    static func upcoming(_ store: DogStore, dogName: String = "", now: Date = Date(), days: Int = 7) -> [MedDose] {
        let today = Day(date: now)
        var out: [MedDose] = []
        for offset in 0..<days {
            let day = today.adding(days: offset)
            for med in store.meds where !med.times.isEmpty && med.runs(on: day) {
                for slot in Set(med.times) {
                    guard let (h, m) = SystemCalendar.clock(slot),
                          let at = Calendar.gregorianLocal.date(bySettingHour: h, minute: m, second: 0, of: day.date), at > now,
                          store.care(id: Care.medID(day, med: med.id, slot: slot)) == nil else { continue }
                    out.append(MedDose(dog: store.id, dogName: dogName, med: med.id, title: med.name.isEmpty ? String(localized: "Medikament") : med.name,
                                       dose: med.dose, day: day, slot: slot, at: at))
                }
            }
        }
        return out.sorted { $0.at < $1.at }
    }
}
