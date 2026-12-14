import Foundation
import Testing
@testable import ThisDog

/// Termin-Serien: „Nur dieser Termin“, „Dieser und alle folgenden“, „Alle Termine“ – und die gemeinsamen Beispiele,
/// die Android genauso lesen muss (`tests/gemeinsam/`). Gegenstück: SerienTest.kt.
@Suite("Serien und gemeinsame Formate")
@MainActor
struct SeriesTests {
    /// Eine Datei aus `tests/gemeinsam/` im Repo – dieselbe, die die Android-Tests lesen.
    private func shared(_ name: String) throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "tests/gemeinsam/\(name)")
        return try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    }

    private func store() -> DogStore {
        DogStore(file: URL.temporaryDirectory.appending(path: "serien-\(UUID().uuidString).json"))
    }

    private let thursday = Day(2026, 11, 5)
    private func series() -> DogEvent {
        var e = DogEvent(id: "evt_hs", title: "Hundeschule", start: thursday, time: "18:00", repetition: .weekly)
        e.endTime = "19:00"
        return e
    }
    private func days(_ s: DogStore, _ id: String? = nil) -> [String] {
        CalendarBuilder.expand(s.events, today: Day(2026, 11, 14))
            .filter { id == nil || $0.eventID == id }
            .filter { $0.start <= Day(2026, 12, 10) }
            .map(\.start.iso)
    }

    // MARK: Gemeinsame Beispiele

    @Test("Gemeinsame Beispiele: Serien mit Ausnahmen lösen sich wie auf Android auf")
    func sharedSeries() throws {
        let file = try shared("serien.json")
        let records = try JSONSerialization.data(withJSONObject: file["datensaetze"]!)
        let events = try JSONDecoder().decode([DogEvent].self, from: records)
        let today = try #require(Day(iso: file["heute"] as! String))

        let cancelled = events.filter(\.isCancelled).map(\.id).sorted()
        #expect(cancelled == (file["abgesagt"] as! [String]).sorted())
        for (id, pair) in file["ausnahmen"] as! [String: [String]] {
            let x = try #require(events.first { $0.id == id }?.exceptionOf)
            #expect(x.series == pair[0] && x.day.iso == pair[1])
        }
        #expect(events.first { $0.id == "evt_x@morgen" }?.isException == false)

        func row(_ e: CalendarEntry) -> [String] {
            [e.id, e.eventID ?? "", e.title, e.start.iso, e.end.iso, e.time, e.endTime, e.original?.iso ?? ""]
        }
        let got = CalendarBuilder.expand(events, today: today)
            .sorted { ($0.start, $0.id) < ($1.start, $1.id) }.map(row)
        let want = (file["vorkommen"] as! [[String: String]]).map {
            [$0["id"]!, $0["eventID"]!, $0["title"]!, $0["start"]!, $0["end"]!, $0["time"]!, $0["endTime"]!, $0["original"]!]
        }
        #expect(got == want)
    }

    @Test("Gemeinsame Beispiele: CSV der Abrechnung Zeichen für Zeichen wie auf Android")
    func sharedBilling() throws {
        let file = try shared("abrechnung.json")
        for fall in file["faelle"] as! [[String: Any]] {
            let blocks: [(dog: String, rows: [BillingCSV.Row])] = (fall["hunde"] as! [[String: Any]]).map { h in
                let rows = (h["zeilen"] as! [[String: Any]]).map { z in
                    BillingCSV.Row(day: Day(iso: z["tag"] as! String)!, kind: BillingCSV.Kind(rawValue: z["art"] as! String)!,
                                   minutes: (z["minuten"] as! NSNumber).intValue, meters: (z["meter"] as! NSNumber).doubleValue,
                                   amount: (z["betrag"] as! NSNumber).doubleValue)
                }
                return (dog: h["hund"] as! String, rows: rows)
            }
            let want = (fall["csv"] as! [String]).joined(separator: "\n") + "\n"
            #expect(BillingCSV.text(blocks) == want, "\(fall["name"] as! String)")
        }
    }

    // MARK: Nur dieser Termin

    @Test("Nur dieser Termin: verschoben, Übernahme und Kommentare ziehen mit, die Serie bleibt")
    func onlyThis() throws {
        let s = store()
        let ev = series()
        s.save(ev)
        let day = Day(2026, 11, 12)
        s.setTake(of: ev.id, on: day, who: 4)
        s.addComment(to: ev, on: day, text: "Ich bring sie hin")
        var moved = s.shown(ev, on: day)
        #expect(moved.start == "2026-11-12" && moved.rule == .weekly)
        moved.start = "2026-11-13"
        moved.time = "17:00"
        s.saveOccurrence(moved, of: ev, on: day)

        let x = try #require(s.event(id: "evt_hs@2026-11-12"))
        #expect(x.repetition.isEmpty && x.start == "2026-11-13" && x.exceptionOf?.series == "evt_hs")
        #expect(s.event(id: ev.id)?.rule == .weekly)
        #expect(days(s) == ["2026-11-05", "2026-11-13", "2026-11-19", "2026-11-26", "2026-12-03", "2026-12-10"])
        let entry = try #require(CalendarBuilder.expand(s.events, today: day).first { $0.start == Day(2026, 11, 13) })
        #expect(entry.eventID == ev.id && entry.occurrenceDay == day && entry.time == "17:00")
        #expect(s.take(of: ev.id, on: entry.occurrenceDay)?.who == 4)
        #expect(s.comments(of: ev, on: entry.occurrenceDay).map(\.text) == ["Ich bring sie hin"])
        // Der Editor zeigt beim nächsten Öffnen die Ausnahme.
        #expect(s.shown(ev, on: day).start == "2026-11-13")
    }

    @Test("Nur diesen Termin absagen: Vorkommen fehlt; die Absage hat keinen Beginn (ältere Fassungen sehen nichts)")
    func cancelOne() throws {
        let s = store()
        let ev = series()
        s.save(ev)
        s.cancelOccurrence(of: ev, on: Day(2026, 11, 19))
        #expect(days(s) == ["2026-11-05", "2026-11-12", "2026-11-26", "2026-12-03", "2026-12-10"])
        let x = try #require(s.event(id: "evt_hs@2026-11-19"))
        #expect(x.isCancelled && x.title == "Hundeschule")
        // Was eine ältere Fassung damit macht: ohne Beginn kein Vorkommen, kein Absturz.
        #expect(x.startDay == nil)
        let sent = s.outgoingRecords().first { $0.id == "evt_hs@2026-11-19" }
        #expect(sent?.kind == "event" && sent?.payload != nil)
    }

    // MARK: Dieser und alle folgenden

    @Test("Dieser und alle folgenden: Serie endet davor, neue Serie ab dem Tag; Übernahmen, Kommentare, Ausnahmen ziehen mit")
    func following() throws {
        let s = store()
        let ev = series()
        s.save(ev)
        let split = Day(2026, 11, 19)
        s.setTake(of: ev.id, on: Day(2026, 11, 12), who: 1)
        s.setTake(of: ev.id, on: Day(2026, 11, 26), who: 2)
        s.addComment(to: ev, on: Day(2026, 11, 26), text: "Danach Leckerli")
        s.cancelOccurrence(of: ev, on: Day(2026, 12, 3))

        var edited = s.shown(ev, on: split)
        edited.title = "Hundeschule (neu)"
        edited.time = "19:00"
        edited.endTime = "20:00"
        s.saveFollowing(edited, of: ev, from: split)

        let old = try #require(s.event(id: ev.id))
        #expect(old.repeatUntil == "2026-11-18" && old.title == "Hundeschule")
        let next = try #require(s.events.first { $0.title == "Hundeschule (neu)" })
        #expect(next.id != ev.id && next.start == "2026-11-19" && next.rule == .weekly && !next.isException)
        #expect(days(s, ev.id) == ["2026-11-05", "2026-11-12"])
        #expect(days(s, next.id) == ["2026-11-19", "2026-11-26", "2026-12-10"])
        #expect(s.take(of: ev.id, on: Day(2026, 11, 12))?.who == 1)
        #expect(s.take(of: next.id, on: Day(2026, 11, 26))?.who == 2)
        #expect(s.comments(of: next, on: Day(2026, 11, 26)).map(\.text) == ["Danach Leckerli"])
        #expect(s.event(id: "\(next.id)@2026-12-03")?.isCancelled == true)
        #expect(s.event(id: "evt_hs@2026-12-03") == nil)
    }

    @Test("Am ersten Vorkommen ist „alle folgenden“ die ganze Serie")
    func followingFromFirst() {
        let s = store()
        let ev = series()
        s.save(ev)
        var edited = s.shown(ev, on: thursday)
        edited.title = "Welpenkurs"
        s.saveFollowing(edited, of: ev, from: thursday)
        #expect(s.events.count == 1 && s.events[0].id == ev.id && s.events[0].title == "Welpenkurs")
    }

    // MARK: Alle Termine

    @Test("Alle Termine: Verschieben eines Vorkommens verschiebt die Serie; Übernahmen ziehen mit")
    func all() throws {
        let s = store()
        let ev = series()
        s.save(ev)
        s.setTake(of: ev.id, on: Day(2026, 11, 19), who: 3)
        var edited = s.shown(ev, on: Day(2026, 11, 12))
        edited.start = "2026-11-13"
        edited.title = "Hundeschule freitags"
        s.saveAll(edited, of: ev, at: Day(2026, 11, 12))
        let e = try #require(s.event(id: ev.id))
        #expect(e.start == "2026-11-06" && e.title == "Hundeschule freitags" && e.rule == .weekly)
        #expect(s.take(of: ev.id, on: Day(2026, 11, 20))?.who == 3)
        #expect(s.take(of: ev.id, on: Day(2026, 11, 19)) == nil)
    }

    // MARK: Löschen

    @Test("Löschen: dieser und alle folgenden / ganze Serie samt Ausnahmen")
    func delete() {
        let s = store()
        let ev = series()
        s.save(ev)
        s.cancelOccurrence(of: ev, on: Day(2026, 11, 12))
        s.saveOccurrence(ev.occurrence(on: Day(2026, 11, 27)), of: ev, on: Day(2026, 11, 26))
        s.deleteFollowing(of: ev, from: Day(2026, 11, 19))
        #expect(s.event(id: ev.id)?.repeatUntil == "2026-11-18")
        #expect(s.event(id: "evt_hs@2026-11-26") == nil)
        #expect(s.event(id: "evt_hs@2026-11-12")?.isCancelled == true)
        #expect(days(s) == ["2026-11-05"])
        s.deleteSeries(s.event(id: ev.id)!)
        #expect(s.events.isEmpty)
    }
}
