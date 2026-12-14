import Foundation
import Testing
@testable import ThisDog

/// Der Feed „Neues“: Kennungen von Reaktionen und Kommentaren, Reagieren, Nachtragen und Verschieben von Versorgung,
/// Abgleich der neuen Arten. Dieselben Fälle prüft Android in `FeedTest.kt`.
@Suite("Feed")
@MainActor
struct FeedTests {
    private func store() -> DogStore {
        let f = URL.temporaryDirectory.appending(path: "feed-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        return DogStore(file: f.appending(path: "thisdog.json"))
    }

    private func at(_ d: Day, _ h: Int, _ m: Int) -> Date {
        Calendar.gregorianLocal.date(bySettingHour: h, minute: m, second: 0, of: d.date)!
    }

    @Test("Kennungen: Eintrag, Reaktion je Person, Kommentar mit Zufall – wie der Server sie liest")
    func ids() {
        let ref = FeedRef(.report, "rep_1")
        #expect(ref.key == "report/rep_1")
        #expect(FeedRef(key: "walk/walk_9") == FeedRef(.walk, "walk_9"))
        #expect(FeedRef(key: "care/2026-11-12_futter_0800") == FeedRef(.care, "2026-11-12_futter_0800"))
        #expect(FeedRef(key: "event/x") == nil)
        #expect(FeedRef(key: "report/") == nil)
        #expect(Reaction(on: ref, who: 5, emoji: "❤️").id == "report/rep_1@5")
        let r = Reply(on: ref, text: "  Süß!  ")
        #expect(r.id.hasPrefix("report/rep_1#") && r.id.count == "report/rep_1#".count + 8)
        #expect(r.text == "Süß!")
        #expect(Reply(on: ref, text: "x").id != r.id)
    }

    @Test("Reagieren: ein Emoji je Person; dasselbe noch einmal nimmt es zurück, ein anderes ersetzt es")
    func react() {
        let s = store(), ref = FeedRef(.walk, "walk_1")
        s.react(on: ref, who: 2, emoji: "❤️")
        s.react(on: ref, who: 3, emoji: "😂")
        #expect(s.reactions(on: ref).count == 2)
        s.react(on: ref, who: 2, emoji: "🐾")
        #expect(s.reaction(on: ref, by: 2)?.emoji == "🐾")
        #expect(s.reactions(on: ref).count == 2)
        s.react(on: ref, who: 2, emoji: "🐾")
        #expect(s.reaction(on: ref, by: 2) == nil)
        #expect(s.outgoingRecords().contains { $0.kind == Reaction.kind && $0.id == "walk/walk_1@2" && $0.payload == nil })
        #expect(s.reactions(on: FeedRef(.walk, "walk_2")).isEmpty)
    }

    @Test("Kommentare gehen als eigene Art hinaus und kommen sortiert zurück")
    func replies() throws {
        let s = store(), ref = FeedRef(.report, "rep_1")
        s.save(Reply(on: ref, text: "zweiter", at: Date(timeIntervalSince1970: 200)))
        s.save(Reply(on: ref, text: "", sticker: "icon:herz", at: Date(timeIntervalSince1970: 100)))
        #expect(s.replies(on: ref).map(\.text) == ["", "zweiter"])
        #expect(s.replies(on: ref).first?.sticker == "icon:herz")
        let out = s.outgoingRecords().filter { $0.kind == Reply.kind }
        #expect(out.count == 2)
        // Ein anderes Gerät bekommt sie über den Abgleich.
        let other = store()
        other.applyIncoming(out, rev: 3, sent: [])
        #expect(other.replies(on: ref).count == 2)
        other.deleteReply(id: s.replies(on: ref)[1].id)
        #expect(other.replies(on: ref).map(\.text) == [""])
    }

    @Test("Füttern nachtragen: Mahlzeit laut Plan, und wenn die schon abgehakt ist, zusätzlich")
    func addCare() {
        let s = store(), day = Day.today.adding(days: -1)
        var h = Handover(); h.meals = [Meal(time: "08:00", amount: "120 g")]
        s.save(h)
        let a = s.addCare(at: at(day, 8, 20), what: Care.feed, meal: "08:00", note: "alles")
        #expect(a == Care.mealID(day, time: "08:00"))
        #expect(s.care(id: a)?.note == "alles")
        let b = s.addCare(at: at(day, 8, 40), what: Care.feed, meal: "08:00")
        #expect(b != a && b.hasPrefix("\(day.iso)_futter_x"))
        let c = s.addCare(at: at(day, 9, 0), what: Care.med, med: "meds_1", slot: "09:00")
        #expect(c == Care.medID(day, med: "meds_1", slot: "09:00"))
        #expect(s.cares.count == 3)
    }

    @Test("Versorgung verschieben: gleicher Tag behält die Kennung, ein anderer Tag ist ein neuer Datensatz")
    func move() {
        let s = store(), today = Day.today, yesterday = Day.today.adding(days: -1)
        var h = Handover(); h.meals = [Meal(time: "08:00", amount: "")]
        s.save(h)
        s.toggleMeal(0, on: today)
        let id = Care.mealID(today, time: "08:00")
        let c = s.care(id: id)!
        #expect(s.move(c, to: at(today, 7, 45), note: "") == id)
        #expect(Day(date: s.care(id: id)!.atDate) == today)
        // Gestern vergessen, heute aus Versehen abgehakt: auf gestern schieben.
        let moved = s.move(s.care(id: id)!, to: at(yesterday, 8, 5), note: "nachgetragen")
        #expect(moved == Care.mealID(yesterday, time: "08:00"))
        #expect(s.care(id: id) == nil)
        #expect(s.care(id: moved)?.d == yesterday.iso)
        #expect(s.care(id: moved)?.note == "nachgetragen")
        // Gibt es die Mahlzeit am Zieltag schon, wird es zusätzliches Füttern.
        s.toggleMeal(0, on: today)
        let again = s.move(s.care(id: id)!, to: at(yesterday, 8, 10), note: "")
        #expect(again.hasPrefix("\(yesterday.iso)_futter_x"))
        #expect(s.care(id: again)?.slot == "")
    }

    @Test("Feed: nach Tagen, das Neueste zuerst; Texte zu Reaktionen")
    func grouping() {
        #expect(FeedText.reactors(["Anna"]) == "Anna")
        #expect(FeedText.reactors(["Anna", "du"]) == "Anna und du")
        #expect(FeedText.reactors(["Anna", "Ben", "du"]) == "Anna und 2 weitere")
        #expect(FeedText.day(.today) == "Heute")
        #expect(FeedText.day(Day.today.adding(days: -1)) == "Gestern")
    }
}
