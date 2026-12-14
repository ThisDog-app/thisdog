import Foundation
import Testing
@testable import ThisDog

/// Abstimmung am Termin: wer ein Vorkommen übernimmt und Kommentare – als eigene Arten im Abgleich.
@Suite("Termine abstimmen")
@MainActor
struct EventTalkTests {
    private func folder() -> URL {
        let f = URL.temporaryDirectory.appending(path: "termine-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        return f
    }

    private func store() -> DogStore { DogStore(file: folder().appending(path: "thisdog.json")) }

    private func dogs() -> Dogs { Dogs(folder: folder(), defaults: UserDefaults(suiteName: "termine-\(UUID().uuidString)")!) }

    private let day = Day(2026, 11, 20)

    private func json(_ v: some Encodable) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(v)) as! [String: Any]
    }

    // MARK: Übernahme

    @Test("Übernahme: Kennung aus Termin und Tag; zwei Geräte schreiben denselben Datensatz")
    func takeID() {
        #expect(EventTake.id(eventID: "evt_ab12", day: day) == "evt_ab12@2026-11-20")
        let a = store(), b = store()
        let ev = DogEvent(id: "evt_ab12", title: "Tierarzt", start: day)
        a.save(ev); b.save(ev)
        a.setTake(of: ev.id, on: day, who: 15)
        b.setTake(of: ev.id, on: day, who: 16)
        #expect(a.takes.map(\.id) == b.takes.map(\.id))
        // Der jüngere gewinnt: b kam später, a übernimmt ihn.
        a.applyIncoming(b.outgoingRecords(), rev: 2, sent: [])
        #expect(a.take(of: ev.id, on: day)?.who == 16)
    }

    @Test("„Niemand“ löscht die Übernahme und geht als Grabstein hinaus")
    func nobodyDeletes() {
        let s = store()
        let ev = DogEvent(id: "evt_1", title: "Tierarzt", start: day)
        s.save(ev)
        s.setTake(of: ev.id, on: day, who: 3)
        #expect(s.take(of: ev.id, on: day)?.who == 3)
        s.setTake(of: ev.id, on: day, who: nil)
        #expect(s.takes.isEmpty && s.take(of: ev.id, on: day) == nil)
        #expect(s.outgoingRecords().contains { $0.kind == "take" && $0.id == "evt_1@2026-11-20" && $0.payload == nil })
    }

    @Test("Serie: die Übernahme gilt nur für das eine Vorkommen; Waisen zeigt die App nicht")
    func takePerOccurrence() {
        let s = store()
        let ev = DogEvent(id: "evt_s", title: "Hundeschule", start: day, repetition: .weekly)
        s.save(ev)
        s.setTake(of: ev.id, on: day.adding(days: 7), who: 4)
        #expect(s.take(of: ev.id, on: day) == nil)
        #expect(s.take(of: ev.id, on: day.adding(days: 7))?.who == 4)
        s.delete(id: ev.id)
        #expect(s.take(of: ev.id, on: day.adding(days: 7)) == nil)
        #expect(s.takes.count == 1)  // Liegt als Waise, wird nicht aufgeräumt.
    }

    // MARK: Kommentare

    @Test("Kommentare: bei Serien je Vorkommen, leeres d gilt überall; bei einmaligen alle")
    func commentsFiltered() {
        let s = store()
        let series = DogEvent(id: "evt_s", title: "Hundeschule", start: day, repetition: .weekly)
        let once = DogEvent(id: "evt_o", title: "Tierarzt", start: day)
        s.save(series); s.save(once)
        let next = day.adding(days: 7)
        s.addComment(to: series, on: day, text: "Heute nicht", at: Date(timeIntervalSince1970: 100))
        s.addComment(to: series, on: next, text: "Nächste Woche schon", at: Date(timeIntervalSince1970: 200))
        var all = EventComment(eventID: series.id, day: nil, text: "Immer Leckerli mitnehmen", at: Date(timeIntervalSince1970: 50))
        all.u = 1
        s.applyIncoming([SyncRecord(kind: "comment", id: all.id, updatedAt: 1, by: 7, payload: try? JSONValue.from(all))], rev: 1, sent: [])
        s.addComment(to: once, on: day.adding(days: -1), text: "Vor dem Verschieben", at: Date(timeIntervalSince1970: 300))

        #expect(s.comments(of: series, on: day).map(\.text) == ["Immer Leckerli mitnehmen", "Heute nicht"])
        #expect(s.comments(of: series, on: next).map(\.text) == ["Immer Leckerli mitnehmen", "Nächste Woche schon"])
        #expect(s.comments(of: once, on: day).map(\.text) == ["Vor dem Verschieben"])
        // Autor: wer es geschrieben hat; eigene haben keinen.
        #expect(s.changer(of: s.comments(of: series, on: day)[0]) == 7)
        #expect(s.changer(of: s.comments(of: series, on: day)[1]) == nil)
    }

    @Test("Kommentar: getrimmt, höchstens 1000 Zeichen, leer wird nicht geschrieben; löschen als Grabstein")
    func commentLimits() {
        let s = store()
        let ev = DogEvent(id: "evt_1", title: "Tierarzt", start: day)
        s.save(ev)
        #expect(s.addComment(to: ev, on: day, text: "  \n ") == nil)
        let long = s.addComment(to: ev, on: day, text: " " + String(repeating: "a", count: 1200))
        #expect(long?.text.count == 1000)
        #expect(long?.id.hasPrefix("cmt_") == true)
        s.deleteComment(id: long!.id)
        #expect(s.comments.isEmpty)
        #expect(s.outgoingRecords().contains { $0.kind == "comment" && $0.id == long!.id && $0.payload == nil })
    }

    // MARK: Format

    @Test("JSON hin und zurück im vereinbarten Format")
    func jsonRoundTrip() throws {
        var t = EventTake(eventID: "evt_ab12", day: day, who: 15)
        t.u = 5
        let tj = try json(t)
        #expect(tj["id"] as? String == "evt_ab12@2026-11-20" && tj["eventID"] as? String == "evt_ab12")
        #expect(tj["d"] as? String == "2026-11-20" && tj["who"] as? Int == 15)
        #expect(try JSONDecoder().decode(EventTake.self, from: JSONEncoder().encode(t)) == t)

        let c = EventComment(id: "cmt_ab12cd", eventID: "evt_ab12", day: day, text: "Ich kann erst ab 11.", at: Date(timeIntervalSince1970: 1_731_391_200))
        let cj = try json(c)
        #expect(cj["text"] as? String == "Ich kann erst ab 11." && cj["at"] as? Double == 1_731_391_200_000 && cj["d"] as? String == "2026-11-20")
        #expect(try JSONDecoder().decode(EventComment.self, from: JSONEncoder().encode(c)) == c)

        // Fehlende Felder (andere App, ältere Fassung) scheitern nicht.
        let bare = try JSONDecoder().decode(EventComment.self, from: Data(#"{"id":"cmt_x"}"#.utf8))
        #expect(bare.text.isEmpty && bare.d.isEmpty && bare.at == 0)
    }

    @Test("Alte App-Daten ohne die neuen Listen bleiben lesbar")
    func oldFile() throws {
        let f = folder().appending(path: "thisdog.json")
        try Data(#"{"events":[{"id":"evt_1","title":"Tierarzt","start":"2026-11-20"}],"graves":{}}"#.utf8).write(to: f)
        let s = DogStore(file: f)
        #expect(s.events.map(\.id) == ["evt_1"])
        #expect(s.takes.isEmpty && s.comments.isEmpty)
        s.setTake(of: "evt_1", on: day, who: 2)
        #expect(DogStore(file: f).takes.count == 1)  // Gespeichert und wieder gelesen.
    }

    // MARK: Abgleich

    @Test("Neue Arten im Abgleich: hinaus, herein, leer, beim Wechsel geleert, derselbe Hund")
    func sync() {
        let s = store()
        let ev = DogEvent(id: "evt_1", title: "Tierarzt", start: day)
        s.save(ev)
        s.setTake(of: ev.id, on: day, who: 2)
        s.addComment(to: ev, on: day, text: "Ich kann erst ab 11.")
        #expect(Set(s.outgoingRecords().map(\.kind)).isSuperset(of: ["take", "comment"]))

        let other = store()
        other.applyIncoming(s.outgoingRecords(), rev: 4, sent: [])
        #expect(other.takes.map(\.who) == [2] && other.comments.map(\.text) == ["Ich kann erst ab 11."])
        // Nur Abstimmung, ohne Termin: gilt weiter als leer (wie auf Android).
        let talkOnly = store()
        talkOnly.applyIncoming(s.outgoingRecords().filter { $0.kind != "event" }, rev: 1, sent: [])
        #expect(talkOnly.isEmpty && talkOnly.takes.count == 1)
        other.switchPack(to: 9, keepLocal: false)
        #expect(other.takes.isEmpty && other.comments.isEmpty && other.isEmpty)

        let d = dogs()
        let here = d.active
        here.save(ev)
        here.setTake(of: ev.id, on: day, who: 5)
        here.addComment(to: ev, on: day, text: "Hallo")
        let pack = d.add(pack: 4)
        pack.absorb(here)
        #expect(pack.takes.count == 1 && pack.comments.count == 1)
        #expect(pack.outgoingRecords().contains { $0.kind == "take" && $0.id == "evt_1@2026-11-20" })
        #expect(pack.outgoingRecords().contains { $0.kind == "comment" })
    }

    // MARK: Anzeige

    @Test("Texte: Meta-Zeile, Tagesplan, Neu im Rudel, Erinnerung, Zeit")
    func texts() {
        #expect(EventTalk.takeLine(name: "Andreas", isMe: false) == "übernimmt Andreas")
        #expect(EventTalk.takeLine(name: "Du", isMe: true) == "übernimmst du")
        #expect(EventTalk.planTitle("Tierarzt", time: "10:00") == "Tierarzt 10:00 – du übernimmst")
        #expect(EventTalk.newsTake(name: "Andreas", title: "Tierarzt") == "Andreas: übernimmt Tierarzt")
        #expect(EventTalk.newsTake(name: "Andreas", title: "Tierarzt", taker: "Anna") == "Andreas: Anna übernimmt Tierarzt")
        #expect(EventTalk.newsTake(name: "Andreas", title: "Tierarzt", takerIsMe: true) == "Andreas: du übernimmst Tierarzt")
        #expect(EventTalk.newsComment(name: "Anna", text: "Ich kann erst ab 11.") == "Anna: „Ich kann erst ab 11.“")
        #expect(EventTalk.occurrence(day) == "Fr 20.11.")
        let now = Calendar.gregorianLocal.date(bySettingHour: 16, minute: 0, second: 0, of: day.date)!
        let at = Calendar.gregorianLocal.date(bySettingHour: 14, minute: 10, second: 0, of: day.date)!
        #expect(EventTalk.when(at, now: now) == "heute 14:10")
        #expect(EventTalk.when(at.addingTimeInterval(-86400), now: now) == "gestern 14:10")
        #expect(EventTalk.when(at.addingTimeInterval(-3 * 86400), now: now) == "Di 17.11., 14:10")
        #expect(EventTalk.when(Calendar.gregorianLocal.date(bySettingHour: 8, minute: 0, second: 0, of: Day(2026, 11, 16).date)!, now: now) == "Mo 16.11., 8:00")

        let entry = CalendarBuilder.occurrences(of: DogEvent(title: "Tierarzt", start: day, time: "10:00"))[0]
        #expect(Reminders.body(entry) == "Um 10:00 Uhr")
        #expect(Reminders.body(entry, taker: "Andreas") == "Um 10:00 Uhr · Übernimmt Andreas")
    }

    @Test("Tagesplan: heutige Termine, die ich übernehme, als Hinweis – zählen nicht mit")
    func planRow() {
        let s = store()
        let ev = DogEvent(id: "evt_1", title: "Tierarzt", start: day, time: "10:00")
        let other = DogEvent(id: "evt_2", title: "Friseur", start: day, time: "12:00")
        s.save(ev); s.save(other)
        s.setTake(of: ev.id, on: day, who: 1)
        s.setTake(of: other.id, on: day, who: 2)
        let plan = DayPlan(store: s, day: day, me: 1)
        let hints = plan.rows.filter(\.isHint)
        #expect(hints.map(\.title) == ["Tierarzt 10:00 – du übernimmst"])
        #expect(hints.first?.kind == .event("evt_1", day: day))
        #expect(plan.checkable.count == plan.rows.count - 1)
        #expect(plan.openCount == plan.checkable.filter { !$0.done }.count)
        #expect(DayPlan(store: s, day: day).rows.filter(\.isHint).isEmpty)
    }

    @Test("Erinnerungen: wer ein Vorkommen übernimmt, mit der Kennung wie im Systemkalender")
    func takersForReminders() {
        let d = dogs()
        let ev = DogEvent(id: "evt_1", title: "Tierarzt", start: day)
        d.active.save(ev)
        d.active.setTake(of: ev.id, on: day, who: 2)
        let names = d.takersForSystem { _, who in who == 2 ? "Andreas" : nil }
        #expect(names == ["evt_1@2026-11-20": "Andreas"])
        let luna = d.add(pack: 5)
        luna.save(DogEvent(id: "evt_9", title: "Abholen", start: day))
        luna.setTake(of: "evt_9", on: day, who: 2)
        #expect(d.takersForSystem { _, _ in "Maria" }["\(luna.id)~evt_9@2026-11-20"] == "Maria")
        // Ich selbst (kein Name): keine Zeile.
        #expect(d.takersForSystem { _, _ in nil }.isEmpty)
    }
}
