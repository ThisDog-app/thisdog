import Foundation
import Testing
@testable import ThisDog

/// Versorgung (ALLTAG2.md, Abschnitte 2 und 3): Rückfragen bei unwahrscheinlichen Einträgen, wer ändern darf, der
/// Verlauf nach Tagen und „Rückgängig“.
@Suite("Versorgung: Rückfragen, Rechte, Verlauf")
@MainActor
struct CareCheckTests {
    private let day = Day(2026, 11, 12)

    private func at(_ h: Int, _ m: Int, on d: Day? = nil) -> Date {
        Calendar.gregorianLocal.date(bySettingHour: h, minute: m, second: 0, of: (d ?? day).date)!
    }

    private func feed(_ id: String, _ h: Int, _ m: Int, on d: Day? = nil, slot: String = "") -> Care {
        let d = d ?? day
        return Care(id: id, d: d.iso, what: Care.feed, slot: slot, at: at(h, m, on: d).timeIntervalSince1970 * 1000)
    }

    // MARK: Rückfragen

    @Test("Mahlzeit oder Gabe mehr als 3 Stunden vor der Uhrzeit: nachfragen, mit gerundeten Stunden")
    func early() {
        let now = at(8, 0)
        #expect(CareCheck.early(slot: "18:00", day: day, now: now) == 10)
        #expect(CareCheck.early(slot: "11:30", day: day, now: now) == 4)
        #expect(CareCheck.early(slot: "11:00", day: day, now: now) == nil)  // genau 3 Std.: noch keine Rückfrage
        #expect(CareCheck.early(slot: "10:00", day: day, now: now) == nil)
        #expect(CareCheck.early(slot: "07:00", day: day, now: now) == nil)  // vorbei
        #expect(CareCheck.early(slot: "", day: day, now: now) == nil)
        #expect(CareCheck.text(.early(slot: "18:00", hours: 10, med: nil), dog: "Stella") == "Die Mahlzeit um 18:00 ist erst in 10 Stunden dran. Schon jetzt eintragen?")
        #expect(CareCheck.text(.early(slot: "20:00", hours: 12, med: "Apoquel"), dog: "Stella") == "Apoquel um 20:00 ist erst in 12 Stunden dran. Schon jetzt eintragen?")
    }

    @Test("Füttern: letzte Fütterung vor weniger als 2 Stunden – nachfragen, mit Zeit und Person")
    func recent() {
        let fed = [feed("a", 7, 12)]
        let q = CareCheck.extraFeed(fed, meals: 0, now: at(8, 30)) { _ in .other("Andreas") }
        #expect(q == .recent(at: at(7, 12), by: .other("Andreas")))
        let t = CareCheck.time(at(7, 12))
        #expect(CareCheck.text(q!, dog: "Stella") == "Stella wurde schon um \(t) von Andreas gefüttert. Noch einmal?")
        #expect(CareCheck.text(.recent(at: at(7, 12), by: .me), dog: "Stella") == "Stella wurde schon um \(t) von dir gefüttert. Noch einmal?")
        // Zwei Stunden und mehr: keine Rückfrage.
        #expect(CareCheck.extraFeed(fed, meals: 0, now: at(9, 12)) == nil)
        // Ein Eintrag mit Uhrzeit nach jetzt (nachträglich verschoben) zählt nicht als „gerade eben“.
        #expect(CareCheck.extraFeed([feed("b", 9, 0)], meals: 0, now: at(8, 30)) == nil)
    }

    @Test("Füttern: so oft wie Mahlzeiten im Plan (ohne Plan 3) – nachfragen")
    func many() {
        let three = [feed("a", 6, 0), feed("b", 10, 0), feed("c", 13, 0)]
        #expect(CareCheck.extraFeed(three, meals: 0, now: at(19, 0)) == .many(count: 3))
        #expect(CareCheck.extraFeed(Array(three.prefix(2)), meals: 0, now: at(19, 0)) == nil)
        #expect(CareCheck.extraFeed(three, meals: 4, now: at(19, 0)) == nil)
        #expect(CareCheck.extraFeed(Array(three.prefix(2)), meals: 2, now: at(19, 0)) == .many(count: 2))
        #expect(CareCheck.text(.many(count: 3), dog: "Stella") == "Heute schon 3× gefüttert. Wirklich noch einmal?")
        // Beides trifft zu: die genauere Frage (wer, wann) zuerst.
        #expect(CareCheck.extraFeed(three, meals: 0, now: at(13, 30)) == .recent(at: at(13, 0), by: .nobody))
    }

    // MARK: Rechte

    @Test("Ändern und löschen: eigene immer, fremde nur Besitzer:innen")
    func rights() {
        #expect(CareCheck.canEdit(changer: nil, me: 1, isOwner: false))  // auf diesem Gerät eingetragen
        #expect(CareCheck.canEdit(changer: 1, me: 1, isOwner: false))
        #expect(!CareCheck.canEdit(changer: 2, me: 1, isOwner: false))  // Hundesitter:in, Eintrag von Anna
        #expect(CareCheck.canEdit(changer: 2, me: 1, isOwner: true))
        #expect(CareCheck.canEdit(changer: nil, me: nil, isOwner: true))  // ohne Konto
    }

    @Test("Kopf des Detailblatts: Gefüttert/Gegeben um … von …")
    func headline() {
        let c = feed("a", 7, 12)
        let t = CareCheck.time(at(7, 12))
        #expect(CareCheck.headline(c, who: .other("Andreas")) == "Gefüttert um \(t) von Andreas")
        #expect(CareCheck.headline(c, who: .nobody) == "Gefüttert um \(t)")
        let m = Care(id: "m", d: day.iso, what: Care.med, slot: "08:00", at: c.at, medID: "x")
        #expect(CareCheck.headline(m, who: .me) == "Gegeben um \(t) von dir")
    }

    // MARK: Verlauf

    @Test("Verlauf: 14 Tage bis heute, neuester Tag zuerst, im Tag nach Uhrzeit")
    func history() {
        let today = day
        let cares = [
            feed("heute-spaet", 18, 0, on: today), feed("heute-frueh", 7, 0, on: today),
            Care(id: "gabe", d: today.adding(days: -1).iso, what: Care.med, slot: "08:00", at: at(8, 4, on: today.adding(days: -1)).timeIntervalSince1970 * 1000, medID: "x"),
            feed("vor13", 9, 0, on: today.adding(days: -13)),
            feed("vor14", 9, 0, on: today.adding(days: -14)),  // 15. Tag: fällt heraus
            feed("morgen", 9, 0, on: today.adding(days: 1)),
        ]
        let g = CareLog.grouped(cares, today: today)
        #expect(g.map(\.day) == [today, today.adding(days: -1), today.adding(days: -13)])
        #expect(g[0].cares.map(\.id) == ["heute-frueh", "heute-spaet"])
        #expect(g[1].cares.map(\.id) == ["gabe"])
        // Nur Fütterungen von heute (Zeile „Füttern“ ohne Plan).
        let feeds = CareLog.grouped(cares, today: today, days: 1, what: Care.feed)
        #expect(feeds.count == 1 && feeds[0].cares.count == 2)
    }

    // MARK: Rückgängig und Abgleich

    @Test("Rückgängig löscht den Eintrag sofort – als Löschung für den Abgleich")
    func undo() {
        let folder = URL.temporaryDirectory.appending(path: "versorgung-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let dogs = Dogs(folder: folder, defaults: UserDefaults(suiteName: "versorgung-\(UUID().uuidString)")!)
        let s = dogs.active
        let id = s.feed(on: day)
        #expect(s.feeds(on: day).count == 1)
        CareUndo(dog: s.id, care: id, text: "Gefüttert").apply(in: dogs)
        #expect(s.cares.isEmpty)
        #expect(s.outgoingRecords().contains { $0.kind == "care" && $0.id == id && $0.payload == nil })
    }

    @Test("Abgleich wartet bei Versorgung 6 Sekunden (so lange wie „Rückgängig“), sonst 2")
    func syncDelay() {
        #expect(Account.syncDelay([]) == 2)
        #expect(Account.syncDelay(["event:abc", "walk:x"]) == 2)
        #expect(Account.syncDelay(["event:abc", "care:2026-11-12_futter_0"]) == CareUndo.seconds)
        #expect(CareUndo.seconds == 6)
    }
}
