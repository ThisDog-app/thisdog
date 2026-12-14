import Foundation
import Testing
@testable import ThisDog

/// Wohin das Antippen einer Mitteilung führt: Nutzdaten des Servers, Erinnerungen dieses Geräts und ältere Server
/// (nur Text). Dieselben Fälle prüft Android in `ZielTest.kt`.
@Suite("Ziel einer Mitteilung")
@MainActor
struct NoticeTargetTests {
    private func target(_ info: [AnyHashable: Any], body: String = "") -> NoticeTarget? { NoticeTarget.from(info, body: body) }

    @Test("Aus dem Rudel: Alles landet im Feed, beim genannten Eintrag")
    func fromServer() {
        let feed = { (focus: String?, thread: Bool) in NoticeTarget.Show.feed(focus: focus, thread: thread) }
        #expect(target(["aps": [:], "pack": NSNumber(value: 7), "by": NSNumber(value: 2), "kind": "termine", "ref": "evt_9"])
                == NoticeTarget(tab: .neues, show: feed("event/evt_9", false), pack: 7))
        #expect(target(["pack": NSNumber(value: 7), "kind": "termine"]) == NoticeTarget(tab: .neues, show: feed(nil, false), pack: 7))
        #expect(target(["pack": NSNumber(value: 7), "kind": "tagebuch"]) == NoticeTarget(tab: .neues, show: feed(nil, false), pack: 7))
        #expect(target(["pack": NSNumber(value: 7), "kind": "gesundheit"]) == NoticeTarget(tab: .neues, show: feed(nil, false), pack: 7))
        #expect(target(["pack": NSNumber(value: 7), "kind": "bericht", "ref": "rep_1"]) == NoticeTarget(tab: .neues, show: feed("report/rep_1", false), pack: 7))
        #expect(target(["pack": NSNumber(value: 7), "kind": "bericht", "ref": "rep_1", "item": "report/rep_1", "say": "reply_report"])
                == NoticeTarget(tab: .neues, show: feed("report/rep_1", true), pack: 7))
        #expect(target(["pack": NSNumber(value: 7), "kind": "alltag", "item": "walk/walk_3", "say": "walk"]) == NoticeTarget(tab: .neues, show: feed("walk/walk_3", false), pack: 7))
        #expect(target(["pack": NSNumber(value: 7), "kind": "alltag"]) == NoticeTarget(tab: .neues, show: feed(nil, false), pack: 7))
        #expect(target(["pack": NSNumber(value: 7), "kind": "entlaufen"]) == NoticeTarget(tab: .hund, show: .emergency, pack: 7))
        #expect(target(["pack": NSNumber(value: 7), "kind": "notfallpass"]) == NoticeTarget(tab: .hund, show: .emergency, pack: 7))
    }

    @Test("Unbekannte Art (neuerer Server) und ältere Server: Der Text entscheidet")
    func fallback() {
        let feed = NoticeTarget.Show.feed(focus: nil, thread: false)
        #expect(target(["pack": NSNumber(value: 7), "kind": "etwas-neues"], body: "hat einen Termin eingetragen.") == NoticeTarget(tab: .neues, show: feed, pack: 7))
        #expect(target(["pack": NSNumber(value: 7), "by": NSNumber(value: 2)], body: "hat einen Bericht geschickt.") == NoticeTarget(tab: .neues, show: feed, pack: 7))
        #expect(target(["pack": NSNumber(value: 7)], body: "hat Gesundheitsdaten eingetragen.") == NoticeTarget(tab: .neues, show: feed, pack: 7))
        #expect(target(["aps": [:]], body: "Stella ist entlaufen. Zuletzt gesehen: Prater.") == NoticeTarget(tab: .hund, show: .emergency))
        #expect(target(["aps": [:]], body: "Gerade hat jemand den Notfallpass von Stella aufgerufen.") == NoticeTarget(tab: .hund, show: .emergency))
        #expect(target(["pack": NSNumber(value: 7)], body: "war mit dem Hund unterwegs.") == NoticeTarget(tab: .neues, show: feed, pack: 7))
        #expect(target([:], body: "Irgendetwas") == nil)
    }

    @Test("Mitteilungen mit dem Namen des Hundes")
    func pushText() {
        #expect(PushText.body(["say": "walk"], original: "war mit dem Hund unterwegs.", dog: "Stella") == "war mit Stella unterwegs.")
        #expect(PushText.body(["say": "feed"], original: "hat gefüttert.", dog: "Stella") == "hat Stella gefüttert.")
        #expect(PushText.body(["say": "events", "n": NSNumber(value: 3)], original: "", dog: "Stella") == "hat 3 Termine für Stella geändert.")
        // Ältere Server ohne `say`: wenigstens „dem Hund“ ersetzen.
        #expect(PushText.body([:], original: "war mit dem Hund unterwegs.", dog: "Luna") == "war mit Luna unterwegs.")
        #expect(PushText.body([:], original: "hat gefüttert.", dog: "Luna") == nil)
        // Ohne Namen bleibt der Text des Servers; unbekannte Codes auch.
        #expect(PushText.body(["say": "walk"], original: "x", dog: nil) == nil)
        #expect(PushText.body(["say": "etwas-neues"], original: "x", dog: "Stella") == nil)
    }

    @Test("Erinnerungen dieses Geräts: Termin, Fälligkeit, Gabe, Freund:in")
    func local() {
        let entry = CalendarEntry(id: "evt_hs#3", eventID: "evt_hs", title: "Hundeschule", start: Day(2026, 11, 19), end: Day(2026, 11, 19),
                                  time: "18:00", notes: "", kind: .personal, repetition: .weekly, tipSlug: "")
        #expect(target(Reminders.target(entry)) == NoticeTarget(tab: .kalender, show: .event(id: "evt_hs", day: Day(2026, 11, 19))))
        var due = CalendarEntry(id: "due_v1", eventID: nil, title: "Impfung fällig", start: Day(2026, 11, 19), end: Day(2026, 11, 19),
                                time: "", notes: "", kind: .health, repetition: nil, tipSlug: "")
        due.dog = "hund-2"
        var info: [AnyHashable: Any] = Reminders.target(due)
        info[Reminders.dueKey] = "due_v1"
        #expect(target(info) == NoticeTarget(tab: .hund, show: .health, dog: "hund-2"))
        let dose = MedDose(dog: "hund-2", dogName: "", med: "m1", title: "Apoquel", dose: "", day: Day(2026, 11, 19), slot: "08:00",
                           at: Date())
        #expect(target(Reminders.request(dose).content.userInfo) == NoticeTarget(tab: .heute, dog: "hund-2"))
        #expect(target(["friendNearby": NSNumber(value: 9001), "kind": "freund"]) == NoticeTarget(tab: .gassi, show: .friends))
        // Bis Build 22 geplant, ohne `kind`.
        #expect(target(["due": "due_v1"]) == NoticeTarget(tab: .hund, show: .health))
        #expect(target(["hund": "hund-2", "medikament": "m1", "uhrzeit": "08:00", "tag": "2026-11-19"]) == NoticeTarget(tab: .heute, dog: "hund-2"))
        #expect(target(["friendNearby": NSNumber(value: 9001)]) == NoticeTarget(tab: .gassi, show: .friends))
    }

    @Test("Der Termin einer Mitteilung: genannter Tag, sonst das nächste Vorkommen, auch „<Hund>~<Termin>“")
    func eventEntry() {
        let dir = URL.temporaryDirectory.appending(path: "ziel-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dogs = Dogs(folder: dir, defaults: UserDefaults(suiteName: "ziel-\(UUID().uuidString)")!)
        let today = Day.today
        dogs.active.save(DogEvent(id: "evt_hs", title: "Hundeschule", start: today.adding(days: -14), time: "18:00", repetition: .weekly))
        let second = dogs.add(pack: 2)
        second.save(DogEvent(id: "evt_vet", title: "Tierarzt", start: today.adding(days: 3)))

        #expect(dogs.entry(event: "evt_hs")?.start == today)
        #expect(dogs.entry(event: "evt_hs", day: today.adding(days: 7))?.start == today.adding(days: 7))
        #expect(dogs.entry(event: "evt_hs@\(today.adding(days: 14).iso)")?.start == today.adding(days: 14))
        let vet = dogs.entry(event: "\(second.id)~evt_vet")
        #expect(vet?.start == today.adding(days: 3))
        #expect(vet.flatMap { dogs.event(of: $0) }?.store === second)
        #expect(dogs.entry(event: "evt_vet", dog: dogs.stores[0].id) == nil)
        #expect(dogs.entry(event: "gibt-es-nicht") == nil)
    }
}
