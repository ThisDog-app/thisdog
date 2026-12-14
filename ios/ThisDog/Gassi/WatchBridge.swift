import Foundation
import os
import UIKit
import WatchConnectivity

/// Die Verbindung zur Watch: schickt den Stand einer Runde vom iPhone, nimmt Befehle, Check-ins und fertige Runden an
/// und steuert eine Runde, die auf der Watch läuft.
@MainActor
final class WatchBridge: NSObject {
    private var dogs: Dogs?
    /// Der gewählte Hund: Name, Fälligkeiten und neue Runden gehören ihm; die Runden der Woche zählen alle Hunde.
    private var store: DogStore? { dogs?.active }
    private var recorder: WalkRecorder?
    private var account: Account?
    private var heat: HeatService?
    private var expiry: Task<Void, Never>?
    /// Schickt den Stand einer laufenden Runde regelmäßig neu – sonst hielte die Watch einen alten Stand für gültig.
    private var heartbeat: Task<Void, Never>?
    private var lastDigest: WatchLink.Digest?
    private var lastFeed: [WatchLink.Post]?
    /// Vorschaubilder der Berichte, nach Bericht und Stand – sonst rechnete jeder Stand sie neu.
    private var thumbs: [String: Data] = [:]
    /// Der letzte Stand einer Runde auf der Watch – fürs Nachholen der Live-Aktivität im Vordergrund.
    private var lastWatch: Data?
    /// Ein Befehl vom iPhone, den die Watch noch nicht umgesetzt hat. Direkt erreicht das iPhone die Watch nur, wenn
    /// ihre App vorn ist; die Watch meldet sich aber während der Runde regelmäßig, auch im Hintergrund – der Befehl geht
    /// dann mit der Antwort zurück. Liegt hinter einer Sperre, weil die Antwort sofort und nicht auf dem Main Thread entsteht.
    private nonisolated let pending = OSAllocatedUnfairLock<PendingCommand?>(initialState: nil)

    func connect(dogs: Dogs, account: Account, recorder: WalkRecorder, heat: HeatService) {
        guard WCSession.isSupported() else { return }
        self.dogs = dogs
        self.account = account
        self.recorder = recorder
        self.heat = heat
        recorder.onChange = { [weak self] in self?.send() }
        recorder.commandWatch = { [weak self] in self?.command($0) }
        PlaceFinder.onFound = { [weak self] in self?.refresh() }
        WCSession.default.delegate = self
        WCSession.default.activate()
        LiveStart.observe()
    }

    /// Die App ist wieder vorn: Läuft eine Runde auf der Watch und fehlt die Anzeige (Push kam nicht an),
    /// startet sie jetzt die App selbst.
    func becameActive() {
        refresh()
        if let lastWatch { applyWatch(lastWatch) }
    }

    /// Etwas außerhalb der Runde hat sich geändert (Runden, Gesundheit, Wetter, Ziele). Geschickt wird nur,
    /// wenn die Zusammenfassung dadurch anders aussieht.
    func refresh() {
        let d = digest(), f = feed()
        guard d != lastDigest || f != lastFeed else { return }
        // Fürs Widget auf dem iPhone, auch ohne Watch.
        if let d {
            lastDigest = d
            DigestShelf.save(d)
        }
        send()
    }

    private func send() {
        keepAlive()
        guard let recorder, let store, WCSession.default.activationState == .activated, WCSession.default.isPaired, WCSession.default.isWatchAppInstalled,
              let data = try? JSONEncoder().encode(recorder.watchStatus(dogName: store.profile.name)) else { return }
        var context: [String: Any] = [WatchLink.statusKey: data]
        if let d = digest(), let digestData = try? JSONEncoder().encode(d) {
            context[WatchLink.digestKey] = digestData
            lastDigest = d
            DigestShelf.save(d)
        }
        let f = feed()
        lastFeed = f
        if let feedData = Self.encode(f) { context[WatchLink.feedKey] = feedData }
        try? WCSession.default.updateApplicationContext(context)
        if WCSession.default.isReachable {
            WCSession.default.sendMessage(context, replyHandler: nil, errorHandler: nil)
        }
    }

    /// Läuft hier eine Runde, geht der Stand spätestens alle paar Minuten an die Watch, auch ohne Änderung
    /// (etwa in der Pause). Bleibt er aus, gibt die Watch den Start nach `PhoneStatus.validFor` wieder frei.
    private func keepAlive() {
        guard let recorder, recorder.phase != .idle else {
            heartbeat?.cancel()
            heartbeat = nil
            return
        }
        guard heartbeat == nil else { return }
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(WatchLink.PhoneStatus.resendEvery))
                guard !Task.isCancelled, let self else { return }
                self.send()
            }
        }
    }

    /// Die Zusammenfassung für die Watch.
    func digest(now: Date = Date()) -> WatchLink.Digest? {
        guard let store else { return nil }
        let today = Day(date: now)
        let monday = today.adding(days: -today.weekdayFromMonday)
        let week = (dogs?.walks ?? store.walks).filter { $0.day >= monday }
        var d = WatchLink.Digest()
        d.dogName = store.profile.name
        d.weekMeters = week.reduce(0) { $0 + $1.meters }
        d.weekWalks = week.count
        d.recent = (dogs?.walks ?? store.walks).sorted { $0.start > $1.start }.prefix(5)
            .map { .init(start: $0.startDate, meters: $0.meters, seconds: $0.seconds) }
        d.places = PlaceFinder.lastFound.prefix(10).map { p in
            .init(id: p.id, name: p.name, kind: p.label, lat: p.lat, lon: p.lon, key: CheckIn(place: p).place, type: p.kind,
                  checkedIn: CheckIns.recent(p, in: store.checkIns, now: now)?.date)
        }
        d.dues = store.dues.filter { today.days(until: $0.due) <= 30 && today.days(until: $0.due) >= -60 }.prefix(4)
            .map { .init(id: $0.id, title: $0.title, kind: $0.kind, due: $0.due.date, doneable: store.canMarkDone($0, today: today)) }
        let allWalks = dogs?.walks ?? store.walks
        d.weekDays = (0..<7).map { i in allWalks.filter { $0.day == monday.adding(days: i) }.reduce(0) { $0 + $1.meters } }
        d.today = chores(store, today: today)
        d.todayOf = today.date
        if let r = store.reports.filter({ now.timeIntervalSince($0.date) < 3 * 86400 && !$0.text.isEmpty }).max(by: { $0.date < $1.date }) {
            d.lastReport = .init(text: String(r.text.prefix(160)), by: person(store.changer(of: r), in: store), date: r.date, hasPhoto: !r.jpeg.isEmpty)
        }
        if let heat {
            d.air = heat.air
            d.daylight = heat.daylight
            d.airAt = heat.at
            d.asphalt = heat.conditions
        }
        return d
    }

    /// Die Abhakliste von heute für Widget und Komplikation: was erledigt ist, von wem und wann.
    private func chores(_ store: DogStore, today: Day) -> [WatchLink.Digest.Chore] {
        let plan = DayPlan(store: store, day: today, me: account?.me)
        let lastWalk = store.walks.filter { $0.day == today }.max { $0.start < $1.start }
        return plan.checkable.prefix(8).map { r in
            let symbol = switch r.kind {
            case .meal, .feed: "napf"
            case .dose: "tablette"
            case .walk: "gassi"
            case .due: "spritze"
            case .event: "kalender"
            }
            var by = r.care.map { person(store.changer(of: $0), in: store) }
            var at = r.care?.atDate
            if r.kind == .walk, let lastWalk {
                by = person(store.changer(of: lastWalk), in: store)
                at = lastWalk.startDate
            }
            return .init(id: r.id, title: r.title, detail: r.detail, time: r.time, done: r.done, symbol: symbol, by: by, at: at)
        }
    }

    private func person(_ id: Int?, in store: DogStore) -> String {
        account?.feedPerson(id, in: store).name ?? String(localized: "Du")
    }

    /// Die letzten Berichte und Runden für die Watch, mit Reaktionen und den letzten Kommentaren.
    func feed(now: Date = Date()) -> [WatchLink.Post] {
        guard let dogs, let account else { return [] }
        var photos = 0
        return Feed.items(dogs: dogs, account: account, now: now).filter(\.isCard).prefix(8).compactMap { item in
            guard let ref = item.ref else { return nil }
            let s = item.dog
            var p = WatchLink.Post(id: ref.key, dog: s.id, dogName: s.profile.name, by: account.feedPerson(item.by, in: s).name,
                                   date: item.date, text: "")
            switch item.kind {
            case .report(let r):
                p.text = r.text
                if photos < 6, !r.jpeg.isEmpty, let thumb = thumb(r, in: s) { p.photo = thumb; photos += 1 }
            case .walk(let w):
                p.meters = w.meters
                p.seconds = w.seconds
                let names = item.dogs.map(\.profile.name).filter { !$0.isEmpty }
                if names.count > 1 { p.dogName = names.formatted(.list(type: .and)) }
            default:
                return nil
            }
            var counts: [String: Int] = [:]
            for r in s.reactions(on: ref) { counts[r.emoji, default: 0] += 1 }
            p.reactions = counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map { .init(emoji: $0.key, count: $0.value) }
            p.mine = account.me.flatMap { s.reaction(on: ref, by: $0)?.emoji }
            let replies = s.replies(on: ref)
            p.replyCount = replies.count
            p.replies = replies.suffix(3).map { r in
                let who = account.feedPerson(s.changer(of: r), in: s)
                return .init(id: r.id, name: who.name, text: r.text, sticker: r.sticker, mine: who.isMe)
            }
            return p
        }
    }

    private func thumb(_ r: Report, in s: DogStore) -> Data? {
        let key = "\(r.id)@\(r.u)"
        if let t = thumbs[key] { return t }
        guard let image = s.image(of: r) else { return nil }
        let side: CGFloat = 180
        let scale = min(1, side / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let data = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
            .jpegData(compressionQuality: 0.5)
        thumbs[key] = data
        return data
    }

    /// Der Kontext für die Watch darf nicht beliebig groß sein: Wird der Feed zu groß, fallen zuerst die Bilder weg.
    private static func encode(_ f: [WatchLink.Post]) -> Data? {
        var f = f
        while let data = try? JSONEncoder().encode(f) {
            if data.count <= 48_000 { return data }
            guard let i = f.lastIndex(where: { $0.photo != nil }) else { return f.isEmpty ? data : encode(Array(f.dropLast())) }
            f[i].photo = nil
        }
        return nil
    }

    /// Auf der Watch reagiert oder kommentiert. Kommt eine Aktion zweimal an (Warteschlange), zählt sie einmal.
    private func postAction(_ data: Data) {
        guard let a = try? JSONDecoder().decode(WatchLink.PostAction.self, from: data), let dogs, let account,
              let s = dogs.stores.first(where: { $0.id == a.dog }), let ref = FeedRef(key: a.post) else { return }
        if let emoji = a.react, let me = account.me {
            let mine = s.reaction(on: ref, by: me)?.emoji
            // Leer heißt: zurücknehmen. Sonst setzen – ein zweites Ankommen ändert nichts mehr.
            if emoji.isEmpty, let mine { s.react(on: ref, who: me, emoji: mine) }
            if !emoji.isEmpty, mine != emoji { s.react(on: ref, who: me, emoji: emoji) }
        }
        let text = a.text ?? "", sticker = a.sticker ?? ""
        if !text.isEmpty || !sticker.isEmpty {
            let at = a.at.timeIntervalSince1970 * 1000
            let twice = s.replies(on: ref).contains { abs($0.at - at) < 1 && $0.text == text && $0.sticker == sticker }
            if !twice { s.save(Reply(on: ref, text: text, sticker: sticker, at: a.at)) }
        }
        send()
    }

    private func markDone(_ id: String) {
        guard let dogs, dogs.markDone(id) else { return }
        send()
    }

    /// Ein Befehl der Watch für die Runde auf dem iPhone – direkt (`queued: false`) oder über die Warteschlange,
    /// dann womöglich viel später und nur, wenn er noch passt.
    private func perform(_ command: WatchLink.Command, walk: Date? = nil, sentAt: Date? = nil, queued: Bool = false) {
        guard let recorder, recorder.phase != .idle,
              command.applies(walk: walk, sentAt: sentAt, queued: queued, running: recorder.startedAt) else {
            // Passt der Befehl nicht (mehr), erfährt die Watch wenigstens den richtigen Stand.
            send()
            return
        }
        switch command {
        case .pause: recorder.pause()
        case .resume: recorder.resume()
        case .discard: recorder.discard()
        // Wie beim Abschließen auf dem iPhone: bei jedem Hund aus „Wer kommt mit?“ (Markierungen hängen an der Runde).
        case .finish: if let walk = recorder.finish() { for s in along() { s.save(walk) } }
        }
    }

    /// Ein Befehl vom iPhone für die Runde auf der Watch. Direkt, wenn sie erreichbar ist, sonst (oder wenn die
    /// Nachricht verloren geht) über die Warteschlange; die Watch prüft beim Ankommen, ob er noch passt. Das iPhone
    /// zeigt den erwarteten Stand gleich an, der echte von der Watch ersetzt ihn.
    private func command(_ c: WatchLink.Command) {
        guard let lastWatch, var status = try? JSONDecoder().decode(WatchLink.WatchStatus.self, from: lastWatch) else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
        let walk = status.startedAt?.timeIntervalSince1970, at = Date().timeIntervalSince1970
        let message = Self.message(c, walk: walk, at: at)
        if session.isReachable {
            session.sendMessage(message, replyHandler: nil) { _ in
                Task { @MainActor in _ = WCSession.default.transferUserInfo(Self.message(c, walk: walk, at: at)) }
            }
        } else {
            session.transferUserInfo(message)
        }
        // Gleicher Zeitstempel: Jeder neue Stand der Watch ersetzt den erwarteten – solange der Befehl offen ist, zeigt
        // das iPhone aber weiter den erwarteten Stand (`applyWatch`).
        status.expect(c)
        if let data = try? JSONEncoder().encode(status) { applyWatch(data) }
        pending.withLock { $0 = PendingCommand(command: c, walk: walk, at: at) }
    }

    private static func message(_ c: WatchLink.Command, walk: Double?, at: Double) -> [String: Any] {
        var m: [String: Any] = [WatchLink.commandKey: c.rawValue, WatchLink.commandAtKey: at]
        if let walk { m[WatchLink.commandWalkKey] = walk }
        return m
    }

    /// Auf der Watch eingecheckt: beim gewählten Hund, wie auf dem iPhone.
    private func checkIn(_ data: Data) {
        guard let r = try? JSONDecoder().decode(WatchLink.CheckInRequest.self, from: data), let store, let account else { return }
        // Kommt er zweimal an (Warteschlange), bleibt es einer.
        let same = store.checkIns.contains { $0.place == r.key && abs($0.date.timeIntervalSince(r.at)) < 60 }
        if !same { CheckIns.perform(CheckIn(r), store: store, account: account) }
        send()
    }

    private func applyWatch(_ data: Data) {
        guard let recorder, let received = try? JSONDecoder().decode(WatchLink.WatchStatus.self, from: data) else { return }
        // Ein älterer Stand (Kontext nach Nachricht) darf einen neueren nicht überschreiben.
        if let lastWatch, let last = try? JSONDecoder().decode(WatchLink.WatchStatus.self, from: lastWatch), last.sent > received.sent { return }
        lastWatch = data
        expiry?.cancel()
        var status = received
        // Ist ein Befehl von hier noch offen, gilt der Stand, den er ergeben wird.
        if let p = pending.withLock({ p -> PendingCommand? in
            if let c = p, !c.expired, !c.reflected(by: received) { return c }
            p = nil
            return nil
        }) {
            status.expect(p.command)
        }
        let running = status.isRunning(at: Date())
        var state: WalkActivityAttributes.ContentState?
        if let meters = status.meters, let banked = status.banked {
            state = .init(meters: meters, banked: banked, runningSince: status.phase == .recording ? status.runningSince : nil)
        }
        recorder.watchWalk(running: running, state: state, startedAt: status.startedAt, status: status)
        guard running else { return }
        let left = status.sent.addingTimeInterval(WatchLink.WatchStatus.validFor).timeIntervalSinceNow
        expiry = Task { [weak recorder] in
            try? await Task.sleep(for: .seconds(max(left, 0)))
            if !Task.isCancelled { recorder?.watchWalk(running: false) }
        }
    }

    /// Kam das „vorbei“ der Watch nicht an, verschwindet die Anzeige spätestens mit der fertigen Runde –
    /// aber nur, wenn es dieselbe Runde ist und nicht schon die nächste läuft.
    private func finishedOnWatch(_ data: Data) {
        guard let w = try? JSONDecoder().decode(WatchLink.FinishedWalk.self, from: data),
              let lastWatch, let last = try? JSONDecoder().decode(WatchLink.WatchStatus.self, from: lastWatch),
              let started = last.startedAt, abs(started.timeIntervalSince1970 * 1000 - w.start) < 1000 else { return }
        expiry?.cancel()
        self.lastWatch = nil
        pending.withLock { $0 = nil }
        recorder?.watchWalk(running: false)
    }

    private func receive(_ data: Data) {
        guard let w = try? JSONDecoder().decode(WatchLink.FinishedWalk.self, from: data) else { return }
        let walk = Walk(id: w.id, start: w.start, end: w.end, seconds: w.seconds, meters: w.meters, path: w.path)
        // Dieselbe Kennung bei jedem Hund: Kommt die Runde zweimal an (Warteschlange), bleibt es eine.
        for s in along() { s.save(walk) }
    }

    /// Die Hunde, die laut „Wer kommt mit?“ dabei sind – dieselbe Wahl wie auf dem iPhone.
    private func along() -> [DogStore] {
        guard let dogs else { return [] }
        guard dogs.hasSeveral else { return [dogs.active] }
        return AlongPicker.chosen(dogs, saved: UserDefaults.standard.string(forKey: AlongPicker.savedKey) ?? "")
    }
}

extension WatchBridge: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        let context = session.receivedApplicationContext[WatchLink.watchStatusKey] as? Data
        Task { @MainActor in
            self.send()
            if let context { self.applyWatch(context) }
        }
    }
    nonisolated func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
        guard let data = context[WatchLink.watchStatusKey] as? Data else { return }
        Task { @MainActor in self.applyWatch(data) }
    }
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) { WCSession.default.activate() }
    nonisolated func sessionWatchStateDidChange(_ session: WCSession) { Task { @MainActor in self.send() } }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        if let data = message[WatchLink.watchStatusKey] as? Data {
            Task { @MainActor in self.applyWatch(data) }
        }
        guard let raw = message[WatchLink.commandKey] as? String, let command = WatchLink.Command(rawValue: raw) else { return }
        let walk = (message[WatchLink.commandWalkKey] as? Double).map { Date(timeIntervalSince1970: $0) }
        Task { @MainActor in self.perform(command, walk: walk) }
    }

    /// Der Stand der Watch mit Bitte um Antwort: Darin geht ein offener Befehl zurück.
    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        self.session(session, didReceiveMessage: message)
        guard let data = message[WatchLink.watchStatusKey] as? Data, let status = try? JSONDecoder().decode(WatchLink.WatchStatus.self, from: data) else {
            replyHandler([:])
            return
        }
        let open = pending.withLock { p -> PendingCommand? in
            if let c = p, !c.expired, !c.reflected(by: status) { return c }
            p = nil
            return nil
        }
        replyHandler(open?.message ?? [:])
    }

    /// Fertige Runden kommen über die Warteschlange des Systems: Sie erreichen das iPhone auch dann, wenn es
    /// beim Beenden nicht in der Nähe war.
    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        if let id = userInfo[WatchLink.doneKey] as? String {
            Task { @MainActor in self.markDone(id) }
        }
        if let data = userInfo[WatchLink.checkInKey] as? Data {
            Task { @MainActor in self.checkIn(data) }
        }
        if let data = userInfo[WatchLink.postActionKey] as? Data {
            Task { @MainActor in self.postAction(data) }
        }
        // Ein Befehl für die Runde hier, der direkt nicht ankam (iPhone gerade nicht erreichbar).
        if let raw = userInfo[WatchLink.commandKey] as? String, let command = WatchLink.Command(rawValue: raw) {
            let walk = (userInfo[WatchLink.commandWalkKey] as? Double).map { Date(timeIntervalSince1970: $0) }
            let at = (userInfo[WatchLink.commandAtKey] as? Double).map { Date(timeIntervalSince1970: $0) }
            Task { @MainActor in self.perform(command, walk: walk, sentAt: at, queued: true) }
        }
        guard let data = userInfo[WatchLink.walkKey] as? Data else { return }
        Task { @MainActor in
            self.receive(data)
            self.finishedOnWatch(data)
        }
    }
}

/// Ein Befehl vom iPhone für die Runde auf der Watch, bis die Watch ihn umgesetzt hat.
struct PendingCommand: Sendable {
    let command: WatchLink.Command
    /// Beginn der gemeinten Runde und wann der Befehl gegeben wurde (Sekunden seit 1970).
    let walk: Double?
    let at: Double

    /// Nach zehn Minuten gibt das iPhone auf; dann gilt wieder, was die Watch sagt.
    var expired: Bool { Date().timeIntervalSince1970 - at > 600 }

    var message: [String: Any] {
        var m: [String: Any] = [WatchLink.commandKey: command.rawValue, WatchLink.commandAtKey: at]
        if let walk { m[WatchLink.commandWalkKey] = walk }
        return m
    }

    /// Zeigt der Stand der Watch, dass der Befehl angekommen ist? (Eine andere Runde zählt auch: Die gemeinte ist vorbei.)
    func reflected(by s: WatchLink.WatchStatus) -> Bool {
        if let walk, let started = s.startedAt, abs(started.timeIntervalSince1970 - walk) > 1 { return true }
        switch command {
        case .pause: return s.phase == .paused
        case .resume: return s.phase == .recording
        case .finish, .discard: return s.phase == .idle
        }
    }
}
