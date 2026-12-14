import Foundation
import Testing
import UIKit
@testable import ThisDog

/// Der Alltag: Tagesplan, Versorgung, Läufigkeit, Abrechnung, Markierungen an Runden und die neuen Arten im Abgleich.
@Suite("Alltag")
@MainActor
struct DailyTests {
    private func folder() -> URL {
        let f = URL.temporaryDirectory.appending(path: "alltag-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        return f
    }

    private func store() -> DogStore { DogStore(file: folder().appending(path: "thisdog.json")) }

    private func dogs() -> Dogs { Dogs(folder: folder(), defaults: UserDefaults(suiteName: "alltag-\(UUID().uuidString)")!) }

    private let day = Day(2026, 11, 12)

    // MARK: Kennungen

    @Test("Versorgung: feste Kennungen für Mahlzeiten und Gaben, Zufall nur beim zusätzlichen Füttern")
    func careIDs() {
        #expect(Care.mealID(day, time: "8:00") == "2026-11-12_futter_0800")
        #expect(Care.mealID(day, time: "08:00", occurrence: 2) == "2026-11-12_futter_0800_2")
        #expect(Care.legacyMealID(day, 0) == "2026-11-12_futter_0")
        #expect(Care.medID(day, med: "meds_abc", slot: "08:00") == "2026-11-12_med_meds_abc_0800")
        let x = Care.extraFeedID(day)
        #expect(x.hasPrefix("2026-11-12_futter_x") && x.count == "2026-11-12_futter_x".count + 6)
        #expect(Care.extraFeedID(day) != x)
    }

    @Test("Zweimal abhaken auf zwei Geräten ergibt denselben Datensatz")
    func sameMealTwice() {
        let a = store(), b = store()
        var h = Handover(); h.meals = [Meal(time: "07:00", amount: "120 g")]
        a.save(h); b.save(h)
        a.toggleMeal(0, on: day); b.toggleMeal(0, on: day)
        #expect(a.cares.map(\.id) == b.cares.map(\.id))
        // Zweiter Tipp am selben Gerät: zurückgenommen, als Grabstein für den Abgleich.
        a.toggleMeal(0, on: day)
        #expect(a.cares.isEmpty)
        #expect(a.outgoingRecords().contains { $0.kind == "care" && $0.payload == nil })
    }

    // MARK: Tagesplan

    @Test("Tagesplan: je Mahlzeit eine Zeile, erledigt mit dem Datensatz; nach Uhrzeit")
    func planMeals() {
        let s = store()
        var h = Handover(); h.meals = [Meal(time: "18:00", amount: "100 g"), Meal(time: "07:00", amount: "120 g")]
        s.save(h)
        s.toggleMeal(1, on: day)
        let plan = DayPlan(store: s, day: day)
        let meals = plan.rows.filter { if case .meal = $0.kind { true } else { false } }
        #expect(meals.map(\.time) == ["07:00", "18:00"])
        #expect(meals.map(\.done) == [true, false])
        #expect(meals[0].kind == .meal(1) && meals[0].care?.id == "2026-11-12_futter_0700")
        #expect(plan.hasMeals)
        #expect(!plan.rows.contains { $0.kind == .feed })
        #expect(plan.summary.hasPrefix("1 von 2 Mahlzeiten"))
    }

    @Test("Tagesplan ohne Mahlzeiten: eine Zeile Füttern, die zählt")
    func planWithoutMeals() {
        let s = store()
        #expect(DayPlan(store: s, day: day).rows.first?.kind == .feed)
        #expect(DayPlan(store: s, day: day).rows.first?.done == false)
        s.feed(on: day); s.feed(on: day)
        s.feed(on: day.adding(days: -1))
        let feed = DayPlan(store: s, day: day).rows.first { $0.kind == .feed }
        #expect(feed?.count == 2 && feed?.done == true)
    }

    @Test("Medikament: Gaben je Uhrzeit nur zwischen Beginn und Ende; leeres Ende heißt laufend")
    func planDoses() {
        let s = store()
        var m = Medication(id: "meds_a", name: "Apoquel", dose: "½ Tablette", from: "2026-11-10", to: "2026-11-14")
        m.times = ["20:00", "08:00"]
        s.save(m)
        var open = Medication(id: "meds_b", name: "Tropfen", from: "", to: "")
        open.times = ["12:00"]
        s.save(open)
        s.save(Medication(id: "meds_c", name: "Ohne Uhrzeit", from: "2026-11-01"))
        func doses(_ d: Day) -> [DayPlan.Row] { DayPlan(store: s, day: d).rows.filter { if case .dose = $0.kind { true } else { false } } }
        #expect(doses(day).map(\.time) == ["08:00", "12:00", "20:00"])
        #expect(doses(day).first?.title == "Apoquel ½ Tablette")
        #expect(doses(Day(2026, 11, 9)).map(\.time) == ["12:00"])
        #expect(doses(Day(2026, 11, 15)).map(\.time) == ["12:00"])
        #expect(doses(Day(2026, 11, 14)).count == 3)
        s.toggleDose("meds_a", slot: "08:00", on: day)
        #expect(doses(day).first?.done == true)
        #expect(s.care(id: "2026-11-12_med_meds_a_0800")?.what == "med")
        // „Gegeben“ aus der Mitteilung nimmt nie zurück.
        s.toggleDose("meds_a", slot: "08:00", on: day, given: true)
        #expect(doses(day).first?.done == true)
        #expect(DayPlan(store: s, day: day).summary.contains("Medikament offen"))
    }

    @Test("Tagesplan: Runde erledigt ab einer Runde, Fälligkeiten bis heute")
    func planWalkAndDues() {
        let s = store()
        #expect(DayPlan(store: s, day: day).rows.first { $0.kind == .walk }?.done == false)
        let start = Calendar.gregorianLocal.date(bySettingHour: 9, minute: 0, second: 0, of: day.date)!.timeIntervalSince1970 * 1000
        s.save(Walk(id: "walk_1", start: start, end: start + 1_800_000, seconds: 1800, meters: 2000, path: ""))
        let walk = DayPlan(store: s, day: day).rows.first { $0.kind == .walk }
        #expect(walk?.done == true && walk?.count == 1)
        s.save(Vaccination(id: "vac_1", name: "Tollwut", date: "2025-11-01", next: "2026-11-10"))
        s.save(Vaccination(id: "vac_2", name: "SHPPi", date: "2025-11-01", next: "2026-12-10"))
        let dues = DayPlan(store: s, day: day).rows.filter { if case .due = $0.kind { true } else { false } }
        #expect(dues.map(\.title) == ["Tollwut"])
    }

    // MARK: Läufigkeit

    @Test("Läufigkeit: Abstand aus den bisherigen, sonst ein halbes Jahr; Dauer aus den abgeschlossenen, sonst drei Wochen")
    func heatForecast() throws {
        #expect(HeatForecast.next([]) == nil)
        let one = [HeatCycle(id: "h1", from: "2026-03-02", to: "2026-03-23")]
        let n1 = try #require(HeatForecast.next(one))
        #expect(n1.from == Day(2026, 3, 2).adding(days: 182))
        #expect(n1.from.days(until: n1.to) == 21)
        let two = one + [HeatCycle(id: "h2", from: "2026-09-02", to: "2026-09-20")]
        let n2 = try #require(HeatForecast.next(two))
        #expect(n2.from == Day(2026, 9, 2).adding(days: Day(2026, 3, 2).days(until: Day(2026, 9, 2))))
        #expect(HeatForecast.duration(two) == 20)  // (21 + 18) / 2, gerundet
        // Läuft noch: zählt für den Abstand, nicht für die Dauer.
        let running = two + [HeatCycle(id: "h3", from: "2027-03-01")]
        #expect(HeatForecast.duration(running) == 20)
    }

    @Test("Läufigkeit im Kalender: jede als Zeitraum, die erwartete nur, wenn sie noch kommt")
    func heatCalendar() {
        let cycles = [HeatCycle(id: "h1", from: "2026-03-02", to: "2026-03-23")]
        let soon = HeatForecast.entries(cycles, today: Day(2026, 5, 1))
        #expect(soon.map(\.title) == ["Läufigkeit", "Läufigkeit erwartet"])
        #expect(soon.allSatisfy { $0.kind == .health && $0.eventID == nil })
        let late = HeatForecast.entries(cycles, today: Day(2027, 1, 1))
        #expect(late.map(\.title) == ["Läufigkeit"])
        // Nur bei Hündinnen.
        let s = store()
        s.save(cycles[0])
        #expect(s.heatEntries.isEmpty)
        var p = DogProfile(); p.name = "Stella"; p.sex = "f"
        s.save(p)
        #expect(!s.heatEntries.isEmpty)
    }

    // MARK: Abrechnung

    @Test("Abrechnung: nur der Monat, nur eigene Runden und Versorgungen; Tage aus dem Zeitraum")
    func billing() {
        func walk(_ id: String, _ d: Day, minutes: Double) -> Walk {
            let s = Calendar.gregorianLocal.date(bySettingHour: 10, minute: 0, second: 0, of: d.date)!.timeIntervalSince1970 * 1000
            return Walk(id: id, start: s, end: s + minutes * 60_000, seconds: minutes * 60, meters: 2500, path: "")
        }
        let walks = [walk("w1", Day(2026, 11, 3), minutes: 30), walk("w2", Day(2026, 11, 4), minutes: 60),
                     walk("w3", Day(2026, 10, 31), minutes: 45), walk("w_anna", Day(2026, 11, 5), minutes: 90)]
        let cares = [Care(id: Care.mealID(Day(2026, 11, 4), time: "07:00"), d: "2026-11-04", what: "futter"),
                     Care(id: Care.mealID(Day(2026, 11, 6), time: "07:00"), d: "2026-11-06", what: "futter")]
        let mine: (any SyncedItem) -> Bool = { $0.id != "w_anna" }
        let rates = Billing.Rates(hourly: 20, perVisit: 5)
        let b = Billing.make(dogName: "Luna", walks: walks, cares: cares, mine: mine, month: Day(2026, 11, 20), span: nil, rates: rates)
        #expect(b.walks == 2 && b.minutes == 90 && b.cares == 2)
        // Ohne Zeitraum: Tage mit eigener Runde oder Versorgung (3., 4., 6.).
        #expect(b.days == 3)
        #expect(abs(b.total - (30 + 15)) < 0.001)
        let spanned = Billing.make(dogName: "Luna", walks: walks, cares: cares, mine: mine, month: Day(2026, 11, 1),
                                   span: (from: Day(2026, 10, 28), until: Day(2026, 11, 7)), rates: rates, today: Day(2026, 11, 30))
        #expect(spanned.days == 7)
        // Ohne Ende zählen nur Tage bis heute, nicht der Rest des Monats.
        let open = Billing.make(dogName: "Luna", walks: walks, cares: cares, mine: mine, month: Day(2026, 11, 1),
                                span: (from: Day(2026, 11, 3), until: nil), rates: rates, today: Day(2026, 11, 14))
        #expect(open.days == 12)
        let csv = Billing.csv([b])
        let lines = csv.split(separator: "\n")
        #expect(lines.first == "Datum;Hund;Art;Minuten;km;Betrag")
        #expect(lines.contains("03.11.2026;Luna;Runde;30;2,50;10,00"))
        #expect(lines.last == "Summe;;;90;5,00;45,00")
    }

    // MARK: Runden

    @Test("Runde mit Markierungen und nachgetragen hin und zurück; alte Runden ohne die Felder bleiben lesbar")
    func walkJSON() throws {
        var w = Walk(id: "walk_x", start: 1_000, end: 2_000, seconds: 60, meters: 100, path: "", manual: true)
        w.marks = [WalkMark(t: 1_500, k: "pipi", lat: 48.1, lng: 16.3), WalkMark(t: 1_600, k: "erbrochen")]
        let back = try JSONDecoder().decode(Walk.self, from: JSONEncoder().encode(w))
        #expect(back == w)
        let json = try #require(String(data: JSONEncoder().encode(w), encoding: .utf8))
        #expect(json.contains("\"manual\":true") && json.contains("\"k\":\"pipi\""))
        let old = #"{"id":"walk_old","start":1000,"end":2000,"seconds":60,"meters":100,"path":"abc","u":5}"#
        let o = try JSONDecoder().decode(Walk.self, from: Data(old.utf8))
        #expect(o.marks.isEmpty && !o.manual && o.notes.isEmpty && o.path == "abc")
        #expect(w.markSummary.map(\.key) == ["pipi", "erbrochen"])
    }

    @Test("Medikament ohne Uhrzeiten (älterer Datensatz) bleibt lesbar")
    func oldMedication() throws {
        let m = try JSONDecoder().decode(Medication.self, from: Data(#"{"id":"meds_1","name":"A","dose":"","from":"","to":"","u":1}"#.utf8))
        #expect(m.times.isEmpty)
        let h = try JSONDecoder().decode(Handover.self, from: Data(#"{"id":"handover","meals":[{"time":"07:00"}],"neu":1}"#.utf8))
        #expect(h.meals == [Meal(time: "07:00", amount: "")] && h.food.isEmpty)
    }

    @Test("Nachgetragene Runde: ohne Strecke, Dauer und Kilometer aus dem Formular")
    func manualWalk() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let w = ManualWalkSheet.walk(start: start, minutes: 45, km: "3,2", notes: " Regen ")
        #expect(w.manual && w.path.isEmpty && w.seconds == 2700 && abs(w.meters - 3200) < 0.001 && w.notes == "Regen")
        #expect(w.end - w.start == 2_700_000)
    }

    // MARK: Abgleich

    @Test("Neue Arten: hinaus, herein, leer, beim Wechsel geleert")
    func syncNewKinds() throws {
        let s = store()
        #expect(s.isEmpty)
        s.save(Handover())
        #expect(s.isEmpty)  // Eine leere Übergabe macht noch keinen Hund.
        s.save(Report(id: "rep_1", text: "Alles gut"))
        #expect(!s.isEmpty)
        s.save(HeatCycle(id: "heat_1", from: "2026-03-02"))
        s.save(DogDocument(id: "doc_1", title: "Impfpass", category: "impfpass", jpeg: ""))
        s.feed(on: day)
        let kinds = Set(s.outgoingRecords().map(\.kind))
        #expect(kinds.isSuperset(of: ["care", "handover", "heat", "doc", "report"]))

        let other = store()
        other.applyIncoming(s.outgoingRecords(), rev: 3, sent: [])
        #expect(other.reports.map(\.text) == ["Alles gut"] && other.heats.count == 1 && other.documents.count == 1 && other.cares.count == 1)
        #expect(other.handovers.count == 1)

        other.switchPack(to: 9, keepLocal: false)
        #expect(other.cares.isEmpty && other.reports.isEmpty && other.heats.isEmpty && other.documents.isEmpty && other.handovers.isEmpty)
        #expect(other.isEmpty)
    }

    @Test("Derselbe Hund: Berichte, Versorgung und Dokumente wandern mit")
    func absorbNewKinds() {
        let d = dogs()
        let here = d.active
        here.save(Report(id: "rep_hier", text: "Hallo"))
        here.feed(on: day)
        here.save(DogDocument(id: "doc_hier", title: "Pass", category: "impfpass", jpeg: ""))
        let pack = d.add(pack: 4)
        pack.absorb(here)
        #expect(pack.reports.map(\.id) == ["rep_hier"] && pack.cares.count == 1 && pack.documents.count == 1)
        #expect(pack.outgoingRecords().contains { $0.kind == "report" && $0.id == "rep_hier" })
    }

    // MARK: Erinnerungen

    @Test("Gaben: nur offene, nach Zeit; die der nächsten zwei Tage kommen zuerst")
    func doses() {
        let s = store()
        var m = Medication(id: "meds_a", name: "Apoquel", dose: "½ Tablette", from: "", to: "")
        m.times = ["08:00", "20:00"]
        s.save(m)
        let now = Calendar.gregorianLocal.date(bySettingHour: 9, minute: 0, second: 0, of: day.date)!
        let list = MedDose.upcoming(s, now: now, days: 4)
        #expect(list.first?.slot == "20:00" && list.first?.day == day)
        #expect(list.count == 7)
        s.toggleDose("meds_a", slot: "20:00", on: day)
        #expect(MedDose.upcoming(s, now: now, days: 4).first?.day == day.adding(days: 1))
        let (soon, later) = Reminders.split(list, now: now)
        #expect(soon.count == 4 && later.count == 3)
        #expect(soon.allSatisfy { $0.at.timeIntervalSince(now) <= 2 * 86400 })
    }

    @Test("Betreuungszeiträume stehen im Kalender, nicht bearbeitbar")
    func spansInCalendar() {
        let d = dogs()
        var p = DogProfile(); p.name = "Stella"
        d.active.save(p)
        let luna = d.add(pack: 2)
        var q = DogProfile(); q.name = "Luna"
        luna.save(q)
        d.sitterSpans = [SitterSpan(dog: luna.id, member: 1, name: "Alex", from: Day(2026, 11, 10), until: Day(2026, 11, 18), isMe: true),
                         SitterSpan(dog: d.active.id, member: 2, name: "Anna", from: nil, until: Day(2026, 12, 1), isMe: false),
                         // Ohne Ende kein Eintrag.
                         SitterSpan(dog: d.active.id, member: 3, name: "Ben", from: Day(2026, 11, 1), until: nil, isMe: false)]
        let spans = d.entries.filter { $0.id.hasPrefix("span_") }
        #expect(Set(spans.map(\.title)) == ["Du betreust Luna", "Betreuung: Anna"])
        #expect(spans.allSatisfy { !$0.isEditable && $0.kind == .personal })
        #expect(spans.first { $0.title == "Du betreust Luna" }?.spanDays == 9)
        #expect(d.mySpan(of: luna)?.until == Day(2026, 11, 18))
    }

    // MARK: Bilder

    @Test("Bilder für Dokumente und Berichte: verkleinert, bis sie unter die Grenze passen")
    func imageUnderLimit() throws {
        // Rauschen lässt sich schlecht packen – der schwerste Fall für die Grenze.
        let size = CGSize(width: 2400, height: 1800)
        let noisy = UIGraphicsImageRenderer(size: size, format: .photo).image { ctx in
            var rng = SystemRandomNumberGenerator()
            for x in stride(from: 0, to: Int(size.width), by: 6) {
                for y in stride(from: 0, to: Int(size.height), by: 6) {
                    UIColor(red: .random(in: 0...1, using: &rng), green: .random(in: 0...1, using: &rng), blue: .random(in: 0...1, using: &rng), alpha: 1).setFill()
                    ctx.fill(CGRect(x: x, y: y, width: 6, height: 6))
                }
            }
        }
        let doc = try #require(SyncImage.prepare(noisy, side: DogDocument.maxSide, maxLength: DogDocument.maxLength))
        #expect(doc.count <= DogDocument.maxLength)
        let docData = try #require(Data(base64Encoded: doc))
        let docImage = try #require(UIImage(data: docData))
        #expect(max(docImage.size.width, docImage.size.height) <= DogDocument.maxSide)
        let rep = try #require(SyncImage.prepare(noisy, side: Report.maxSide, maxLength: Report.maxLength))
        #expect(rep.count <= Report.maxLength)
        // Ein ruhiges Bild bleibt in voller Größe.
        let calm = UIGraphicsImageRenderer(size: size, format: .photo).image { ctx in UIColor.orange.setFill(); ctx.fill(CGRect(origin: .zero, size: size)) }
        let c = try #require(SyncImage.prepare(calm, side: Report.maxSide, maxLength: Report.maxLength))
        #expect(UIImage(data: Data(base64Encoded: c)!)?.size.width == Report.maxSide)
    }

    @Test("Mahlzeit gelöscht: „erledigt“ rutscht nicht auf die nächste")
    func mealRemoved() {
        let s = store()
        var h = Handover(); h.meals = [Meal(time: "08:00"), Meal(time: "18:00")]
        s.save(h)
        s.toggleMeal(0, on: day)
        h.meals = [Meal(time: "18:00")]
        s.save(h)
        #expect(s.mealCare(0, on: day) == nil)
        s.toggleMeal(0, on: day)
        #expect(s.mealCare(0, on: day)?.id == "2026-11-12_futter_1800")
    }

    @Test("Altbestand: der Eintrag an der Stelle im Plan zählt, Rückgängig löscht ihn")
    func legacyMeal() {
        let s = store()
        var h = Handover(); h.meals = [Meal(time: "08:00"), Meal(time: "08:00")]
        s.save(h)
        s.save(Care(id: Care.legacyMealID(day, 1), d: day.iso, what: Care.feed, slot: "08:00"))
        #expect(s.mealCare(1, on: day)?.id == "2026-11-12_futter_1")
        #expect(s.mealID(1, on: day) == "2026-11-12_futter_0800_2")
        s.toggleMeal(1, on: day)
        #expect(s.mealCare(1, on: day) == nil)
    }

    @Test("Datum nur streng „JJJJ-MM-TT“")
    func strictDay() {
        #expect(Day(iso: "2026-01-05") == Day(2026, 1, 5))
        #expect(Day(iso: "2026-1-5") == nil)
        #expect(Day(iso: "+2026-01-05") == nil)
    }
}
