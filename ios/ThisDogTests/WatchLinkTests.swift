import Foundation
import Testing
@testable import ThisDog

@Suite("Watch: Steuern, Einchecken, Neues")
struct WatchLinkTests {
    @Test func auswahlWieInDerApp() {
        // Die Watch kennt die Listen nicht aus der App: Sie müssen gleich bleiben.
        #expect(WatchLink.reactionChoices == Reaction.choices)
        #expect(WatchLink.stickers == Sticker.all)
        #expect(WatchLink.checkInReach == CheckIns.reach)
    }

    @Test func erwarteterStandNachBefehl() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        var s = WatchLink.WatchStatus(phase: .recording, sent: start, meters: 900, banked: 60, runningSince: start, startedAt: start)
        s.expect(.pause, at: start.addingTimeInterval(120))
        #expect(s.phase == .paused)
        #expect(s.runningSince == nil)
        #expect(s.banked == 180)
        s.expect(.resume, at: start.addingTimeInterval(200))
        #expect(s.phase == .recording)
        #expect(s.seconds(at: start.addingTimeInterval(210)) == 190)
        s.expect(.finish)
        #expect(!s.isRunning(at: start))
    }

    @Test func befehlNurFuerDieGemeinteRunde() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        #expect(WatchLink.Command.finish.applies(walk: start, sentAt: nil, queued: false, running: start))
        #expect(!WatchLink.Command.finish.applies(walk: start.addingTimeInterval(-600), sentAt: nil, queued: false, running: start))
        // Pause aus der Warteschlange gilt nur frisch.
        let now = start.addingTimeInterval(3600)
        #expect(!WatchLink.Command.pause.applies(walk: start, sentAt: now.addingTimeInterval(-900), queued: true, running: start, now: now))
        #expect(WatchLink.Command.discard.applies(walk: start, sentAt: now.addingTimeInterval(-900), queued: true, running: start, now: now))
    }

    @Test func offenerBefehlBisDieWatchIhnUmsetzt() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let p = PendingCommand(command: .finish, walk: start.timeIntervalSince1970, at: Date().timeIntervalSince1970)
        var s = WatchLink.WatchStatus(phase: .recording, sent: Date(), meters: 900, banked: 60, runningSince: start, startedAt: start)
        #expect(!p.reflected(by: s))
        #expect(p.message[WatchLink.commandKey] as? String == "finish")
        s.phase = .idle
        #expect(p.reflected(by: s))
        // Läuft schon die nächste Runde, ist die gemeinte vorbei.
        let next = WatchLink.WatchStatus(phase: .recording, sent: Date(), startedAt: start.addingTimeInterval(3600))
        #expect(p.reflected(by: next))
        #expect(PendingCommand(command: .pause, walk: nil, at: Date().timeIntervalSince1970 - 700).expired)
    }

    @Test func checkInVonDerWatchWieVomIPhone() {
        let p = Place(name: "Hundezone Augarten", kind: "dog_park", label: "Hundezone", rank: 0, lat: 48.2265, lon: 16.3755, serverID: "way/7")
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        let here = CheckIn(place: p, at: at)
        let r = WatchLink.CheckInRequest(key: here.place, name: p.name, type: p.kind, lat: p.lat, lon: p.lon, at: at)
        let watch = CheckIn(r)
        #expect(watch.place == here.place)
        #expect(watch.type == here.type)
        #expect(watch.at == here.at)
        // Zählt als Besuch desselben Ortes.
        #expect(CheckIns.visits(to: p, in: [watch]).count == 1)
    }

    @Test func postUeberlebtDieReise() throws {
        let p = WatchLink.Post(id: "report/a", dog: "hund.json", dogName: "Stella", by: "Anna", date: Date(timeIntervalSince1970: 1_800_000_000),
                               text: "Schläft.", reactions: [.init(emoji: "❤️", count: 2)], mine: "❤️",
                               replies: [.init(id: "r", name: "Du", text: "", sticker: "icon:herz", mine: true)], replyCount: 4)
        let back = try JSONDecoder().decode([WatchLink.Post].self, from: JSONEncoder().encode([p]))
        #expect(back == [p])
    }
}
