import CoreLocation
import SwiftUI
import WatchConnectivity
import WatchKit

@main
struct ThisDogWatchApp: App {
    @State private var model = WatchModel()

    var body: some Scene {
        WindowGroup {
            WalkView().environment(model).tint(Mandarine.color)
        }
    }
}

enum Mandarine {
    static let color = Color(red: 0xFF / 255, green: 0x87 / 255, blue: 0x46 / 255)
}

/// Nimmt die Runde auf der Watch auf (eigenes GPS, auch ohne iPhone) und kennt den Stand einer Runde vom iPhone.
/// Beide Runden lassen sich auf beiden Geräten steuern.
@MainActor
@Observable
final class WatchModel: NSObject {
    private(set) var phase: WatchLink.Phase = .idle
    private(set) var meters: Double = 0
    private(set) var phone = WatchLink.PhoneStatus()
    private(set) var denied = false
    /// Die eben beendete (und schon ans iPhone geschickte) Runde, solange die Zusammenfassung offen ist.
    private(set) var finished: WatchLink.FinishedWalk?
    /// Woche, Ziele, Fälligkeiten und Wetter vom iPhone; bleibt gespeichert, auch für die Komplikation.
    private(set) var digest = DigestShelf.load()
    /// Ein Befehl für die Runde auf dem iPhone kam nicht direkt an und wartet in der Warteschlange.
    private(set) var queuedNote: String?
    /// Wo die Watch gerade ist (während einer Runde hier), fürs Einchecken.
    private(set) var here: CLLocation?
    /// Hier eingecheckt, solange das iPhone es noch nicht bestätigt hat (Kennung des Ortes: Zeitpunkt).
    private(set) var checkedIn: [String: Date] = [:]
    /// Die letzten Berichte und Runden aus „Neues“ vom iPhone; bleiben gespeichert.
    private(set) var feed: [WatchLink.Post] = WatchModel.loadFeed()
    /// Reaktionen und Kommentare von hier, die das iPhone noch nicht zurückgemeldet hat – sie bleiben sichtbar,
    /// auch wenn inzwischen ein älterer Feed kommt.
    @ObservationIgnored private var pendingPosts: [WatchLink.PostAction] = []

    private var banked: Double = 0
    private var runningSince: Date?
    private var startedAt: Date?
    private var coordinates: [CLLocationCoordinate2D] = []

    @ObservationIgnored private let manager = CLLocationManager()
    @ObservationIgnored private var last: CLLocation?
    @ObservationIgnored private var reportedAt = Date.distantPast
    @ObservationIgnored private let file = URL.applicationSupportDirectory.appending(path: "laufende-runde.json")
    /// Läuft der Stand vom iPhone ab, gibt die Watch den Start wieder frei.
    @ObservationIgnored private var phoneExpiry: Task<Void, Never>?
    @ObservationIgnored private var noteExpiry: Task<Void, Never>?
    /// Meldet sich während einer Runde alle halbe Minute beim iPhone, auch in der Pause – so kommen Befehle von dort an.
    @ObservationIgnored private var heartbeat: Task<Void, Never>?

    override init() {
        super.init()
        manager.delegate = self
        manager.activityType = .fitness
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = 3
        restore()
        if WCSession.isSupported() {
            WCSession.default.delegate = self
            WCSession.default.activate()
        }
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard let self else { return }
                if self.phase != .idle { self.report() }
            }
        }
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-runde"), phase == .idle { start() }
        if args.contains("-pause") { pause() }
        if args.contains("-telefon") {
            phone = .init(dogName: String(localized: "Stella"), phase: .recording, meters: 1840, banked: 1421, runningSince: Date())
        }
        if args.contains("-name") { phone.dogName = String(localized: "Stella") }
        // Zusammenfassung wie vom iPhone, ohne iPhone: `-beispiel`.
        if args.contains("-beispiel") {
            var d = WatchLink.Digest()
            d.dogName = String(localized: "Stella")
            d.weekMeters = 12_400
            d.weekWalks = 6
            d.recent = [.init(start: Date().addingTimeInterval(-7200), meters: 2300, seconds: 1820),
                        .init(start: Date().addingTimeInterval(-86400), meters: 3100, seconds: 2400)]
            d.places = [.init(id: "a", name: "Hundezone Augarten", kind: "Hundezone", lat: 48.2265, lon: 16.3755, key: "way/1", type: "dog_park"),
                        .init(id: "b", name: "Englische Wiese", kind: "Park", lat: 48.2235, lon: 16.3700, key: "way/2", type: "park")]
            d.dues = [.init(id: "due_x", title: "Milbemax", kind: "Entwurmung", due: Date().addingTimeInterval(3 * 86400), doneable: true)]
            d.air = 33
            d.airAt = Date()
            digest = d
        }
        if args.contains("-beispiel") {
            let photo = args.firstIndex(of: "-foto").flatMap { $0 + 1 < args.count ? try? Data(contentsOf: URL(fileURLWithPath: args[$0 + 1])) : nil }
            feed = [
                .init(id: "report/a", dog: "d", dogName: String(localized: "Stella"), by: "Anna", date: Date().addingTimeInterval(-1800),
                      text: String(localized: "Hat im Park mit Balu getobt und danach brav gefressen. Jetzt schläft sie."), photo: photo,
                      reactions: [.init(emoji: "❤️", count: 2), .init(emoji: "😍", count: 1)],
                      replies: [.init(id: "r1", name: "Anna", text: String(localized: "Sie war so lieb heute!"), sticker: "", mine: false),
                                .init(id: "r2", name: "Ben", text: "", sticker: "icon:herz", mine: false)], replyCount: 2),
                .init(id: "walk/b", dog: "d", dogName: String(localized: "Stella"), by: String(localized: "Du"), date: Date().addingTimeInterval(-7200),
                      text: "", meters: 2300, seconds: 1820, mine: "❤️"),
            ]
        }
        if args.contains("-dort") { here = CLLocation(latitude: 48.2263, longitude: 16.3757) }
        if args.contains("-fertig") {
            finished = .init(id: "walk_probe", start: 0, end: 1, seconds: 1421, meters: 1840, path: "")
        }
        #endif
    }

    /// Läuft eine Runde auf dem iPhone? Dann zeigt und steuert die Watch nur.
    /// Ein alter Stand (das iPhone schickt nichts mehr) blockiert den Start auf der Watch nicht.
    var followsPhone: Bool { phase == .idle && phone.isRunning(at: Date()) }
    var shownPhase: WatchLink.Phase { followsPhone ? phone.phase : phase }
    var shownMeters: Double { followsPhone ? phone.meters : meters }
    func shownSeconds(at now: Date) -> Double {
        followsPhone ? phone.seconds(at: now) : banked + (runningSince.map { now.timeIntervalSince($0) } ?? 0)
    }

    func start() {
        guard !followsPhone else { return }
        #if DEBUG
        // Aufnahmen im Simulator: Die Rückfrage nach dem Standort ließe sich dort nicht wegtippen.
        let asks = !ProcessInfo.processInfo.arguments.contains("-dort")
        #else
        let asks = true
        #endif
        if asks, manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        denied = manager.authorizationStatus == .denied || manager.authorizationStatus == .restricted
        guard !denied else { return }
        coordinates = []
        meters = 0
        banked = 0
        last = nil
        startedAt = Date()
        runningSince = Date()
        phase = .recording
        begin()
        persist()
        report()
        WKInterfaceDevice.current().play(.start)
    }

    func togglePause() {
        if followsPhone { send(phone.phase == .paused ? .resume : .pause); return }
        phase == .paused ? resume() : pause()
    }

    private func pause() {
        guard phase == .recording else { return }
        banked += runningSince.map { Date().timeIntervalSince($0) } ?? 0
        runningSince = nil
        phase = .paused
        last = nil
        persist()
        report()
    }

    private func resume() {
        guard phase == .paused else { return }
        runningSince = Date()
        phase = .recording
        begin()
        persist()
        report()
    }

    func end() {
        if followsPhone { send(.finish); return }
        let total = shownSeconds(at: Date())
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        if let startedAt, meters >= 20 || total >= 60 {
            finished = .init(id: "walk_w" + UUID().uuidString.lowercased(), start: startedAt.timeIntervalSince1970 * 1000,
                             end: Date().timeIntervalSince1970 * 1000, seconds: total, meters: meters,
                             path: Polyline.encode(Track.simplify(coordinates)))
        }
        reset()
        // Abschließen heißt Behalten: Die Runde geht gleich ans iPhone. Wer sie nicht will, bricht sie ab.
        if let finished { transfer(finished) }
        WKInterfaceDevice.current().play(.stop)
    }

    /// Bricht die laufende Runde ab, ohne sie zu speichern – hier oder, wenn sie dort läuft, auf dem iPhone.
    func discardRunning() {
        if followsPhone { send(.discard); return }
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        reset()
        WKInterfaceDevice.current().play(.failure)
    }

    /// Geht in die Warteschlange des Systems und kommt auch an, wenn das iPhone gerade weit weg ist.
    private func transfer(_ walk: WatchLink.FinishedWalk) {
        guard let data = try? JSONEncoder().encode(walk) else { return }
        WCSession.default.transferUserInfo([WatchLink.walkKey: data])
    }

    /// Schließt die Zusammenfassung der eben gespeicherten Runde.
    func closeFinished() { finished = nil }

    private func begin() {
        manager.allowsBackgroundLocationUpdates = true
        manager.startUpdatingLocation()
    }

    private func reset() {
        phase = .idle
        coordinates = []
        meters = 0
        banked = 0
        runningSince = nil
        startedAt = nil
        last = nil
        try? FileManager.default.removeItem(at: file)
        report()
    }

    /// Sagt dem iPhone, ob und wie weit hier eine Runde läuft: Dort gibt es dann keine zweite, und der
    /// Sperrbildschirm zeigt sie als Live-Aktivität. Die Nachricht weckt die App auf dem iPhone auch im
    /// Hintergrund; der Kontext kommt an, sobald sie das nächste Mal läuft.
    fileprivate func report() {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        let status = WatchLink.WatchStatus(phase: phase, meters: meters, banked: banked, runningSince: runningSince, startedAt: startedAt)
        guard let data = try? JSONEncoder().encode(status) else { return }
        reportedAt = Date()
        try? WCSession.default.updateApplicationContext([WatchLink.watchStatusKey: data])
        if WCSession.default.isReachable {
            // Mit Bitte um Antwort: Hat jemand die Runde am iPhone pausiert oder beendet, kommt der Befehl so an – auch
            // wenn die App hier im Hintergrund läuft und das iPhone sie selbst nicht erreicht.
            WCSession.default.sendMessage([WatchLink.watchStatusKey: data], replyHandler: { @Sendable [weak self] reply in
                self?.command(reply, queued: true)
            }, errorHandler: nil)
        }
    }

    /// Ein Befehl für die Runde auf dem iPhone. Ist es nicht erreichbar oder geht die Nachricht verloren, wartet der
    /// Befehl in der Warteschlange des Systems; das iPhone prüft beim Ankommen, ob er noch passt. Die Watch zeigt den
    /// erwarteten Stand gleich an – der echte vom iPhone ersetzt ihn, sobald er kommt.
    private func send(_ c: WatchLink.Command) {
        let walk = phone.startedAt?.timeIntervalSince1970
        let at = Date().timeIntervalSince1970
        let session = WCSession.default
        // Ohne aktive Verbindung kommt der Befehl nirgends hin – dann bleibt auch die Anzeige, wie sie ist.
        guard session.activationState == .activated else {
            WKInterfaceDevice.current().play(.failure)
            show(String(localized: "Keine Verbindung zum iPhone."))
            return
        }
        if session.isReachable {
            session.sendMessage(Self.message(c, walk: walk, at: at), replyHandler: nil) { [weak self] _ in
                Task { @MainActor in self?.queue(c, walk: walk, at: at) }
            }
            WKInterfaceDevice.current().play(.click)
        } else {
            queue(c, walk: walk, at: at)
        }
        expect(c)
    }

    private static func message(_ c: WatchLink.Command, walk: Double?, at: Double) -> [String: Any] {
        var m: [String: Any] = [WatchLink.commandKey: c.rawValue, WatchLink.commandAtKey: at]
        if let walk { m[WatchLink.commandWalkKey] = walk }
        return m
    }

    private func queue(_ c: WatchLink.Command, walk: Double?, at: Double) {
        WCSession.default.transferUserInfo(Self.message(c, walk: walk, at: at))
        WKInterfaceDevice.current().play(.retry)
        show(String(localized: "Geht ans iPhone, sobald es in der Nähe ist."))
    }

    private func show(_ note: String) {
        queuedNote = note
        noteExpiry?.cancel()
        noteExpiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { self?.queuedNote = nil }
        }
    }

    /// Der Stand, den das iPhone nach dem Befehl haben wird.
    private func expect(_ c: WatchLink.Command) {
        let now = Date()
        switch c {
        case .pause:
            phone.banked = phone.seconds(at: now)
            phone.runningSince = nil
            phone.phase = .paused
        case .resume:
            phone.runningSince = now
            phone.phase = .recording
        case .finish, .discard:
            phone.phase = .idle
            phone.runningSince = nil
        }
    }

    fileprivate func take(_ loc: CLLocation) {
        if loc.horizontalAccuracy >= 0, loc.horizontalAccuracy <= 60 { here = loc }
        guard phase == .recording, loc.horizontalAccuracy >= 0, loc.horizontalAccuracy <= Track.maxAccuracy else { return }
        if let last {
            guard let d = Track.step(from: last, to: loc) else { return }
            meters += d
        }
        last = loc
        coordinates.append(loc.coordinate)
        if coordinates.count % 10 == 0 { persist() }
        if Date().timeIntervalSince(reportedAt) >= 60 { report() }
    }

    fileprivate func apply(_ status: WatchLink.PhoneStatus) {
        // Ein älterer Stand (Kontext nach Nachricht) überschreibt keinen neueren.
        if let new = status.sent, let old = phone.sent, new < old { return }
        phone = status
        phoneExpiry?.cancel()
        guard status.phase != .idle, let sent = status.sent else { return }
        // `followsPhone` hängt an der Uhrzeit: Läuft der Stand ab, muss die Ansicht es auch erfahren.
        let left = sent.addingTimeInterval(WatchLink.PhoneStatus.validFor).timeIntervalSinceNow
        phoneExpiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(left, 0)))
            guard !Task.isCancelled, let self, self.phone.sent == sent else { return }
            self.phone.phase = .idle
            self.phone.runningSince = nil
        }
    }

    fileprivate func apply(_ d: WatchLink.Digest) {
        guard d != digest else { return }
        digest = d
        DigestShelf.save(d)
        // Was das iPhone kennt, braucht die Watch nicht mehr selbst zu merken.
        for p in d.places where p.checkedIn != nil { checkedIn[p.id] = nil }
    }

    // MARK: Neues

    private static let feedFile = URL.applicationSupportDirectory.appending(path: "neues.json")

    private static func loadFeed() -> [WatchLink.Post] {
        (try? Data(contentsOf: feedFile)).flatMap { try? JSONDecoder().decode([WatchLink.Post].self, from: $0) } ?? []
    }

    fileprivate func apply(_ f: [WatchLink.Post]) {
        // Was das iPhone schon kennt, ist nicht mehr offen; älter als zehn Minuten auch nicht.
        pendingPosts.removeAll { a in Date().timeIntervalSince(a.at) > 600 || Self.reflected(a, in: f) }
        var f = f
        for a in pendingPosts { Self.apply(a, to: &f) }
        guard f != feed else { return }
        feed = f
        try? FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(f).write(to: Self.feedFile, options: .atomic)
    }

    private static func reflected(_ a: WatchLink.PostAction, in f: [WatchLink.Post]) -> Bool {
        guard let p = f.first(where: { $0.id == a.post }) else { return false }
        if let e = a.react { return (p.mine ?? "") == e }
        return p.replies.contains { $0.mine && $0.text == (a.text ?? "") && $0.sticker == (a.sticker ?? "") }
    }

    /// Wie es nach der Aktion aussieht – bis das iPhone den echten Stand schickt.
    private static func apply(_ a: WatchLink.PostAction, to f: inout [WatchLink.Post]) {
        guard let i = f.firstIndex(where: { $0.id == a.post }) else { return }
        if let e = a.react {
            if let old = f[i].mine, let j = f[i].reactions.firstIndex(where: { $0.emoji == old }) {
                f[i].reactions[j].count -= 1
                if f[i].reactions[j].count <= 0 { f[i].reactions.remove(at: j) }
            }
            f[i].mine = e.isEmpty ? nil : e
            if !e.isEmpty {
                if let j = f[i].reactions.firstIndex(where: { $0.emoji == e }) { f[i].reactions[j].count += 1 } else { f[i].reactions.append(.init(emoji: e, count: 1)) }
            }
        } else if !reflected(a, in: f) {
            f[i].replies.append(.init(id: "local-\(a.at.timeIntervalSince1970)", name: String(localized: "Du"), text: a.text ?? "", sticker: a.sticker ?? "", mine: true))
            f[i].replyCount += 1
        }
    }

    /// Reagieren: dasselbe Emoji noch einmal nimmt die Reaktion zurück.
    func react(_ p: WatchLink.Post, _ emoji: String) {
        let e = p.mine == emoji ? "" : emoji
        act(.init(post: p.id, dog: p.dog, react: e, at: Date()))
        WKInterfaceDevice.current().play(e.isEmpty ? .click : .success)
    }

    func reply(_ p: WatchLink.Post, text: String = "", sticker: String = "") {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !sticker.isEmpty else { return }
        act(.init(post: p.id, dog: p.dog, text: text, sticker: sticker, at: Date()))
        WKInterfaceDevice.current().play(.success)
    }

    /// Geht über die Warteschlange des Systems und kommt auch an, wenn das iPhone gerade weit weg ist.
    private func act(_ a: WatchLink.PostAction) {
        guard let data = try? JSONEncoder().encode(a) else { return }
        WCSession.default.transferUserInfo([WatchLink.postActionKey: data])
        pendingPosts.append(a)
        var f = feed
        Self.apply(a, to: &f)
        feed = f
    }

    /// Ein Befehl vom iPhone für die Runde hier – direkt oder über die Warteschlange, dann nur, wenn er noch passt.
    fileprivate func perform(_ c: WatchLink.Command, walk: Date?, sentAt: Date?, queued: Bool) {
        guard phase != .idle, c.applies(walk: walk, sentAt: sentAt, queued: queued, running: startedAt) else {
            // Passt er nicht (mehr), erfährt das iPhone wenigstens den richtigen Stand.
            report()
            return
        }
        switch c {
        case .pause: pause(); WKInterfaceDevice.current().play(.stop)
        case .resume: resume(); WKInterfaceDevice.current().play(.start)
        case .finish: end()
        case .discard: discardRunning()
        }
    }

    // MARK: Einchecken

    /// Orte in Reichweite, die nächsten zuerst (ohne Kennung kann das iPhone nicht einchecken).
    func reachable() -> [WatchLink.Digest.Place] {
        guard let here else { return [] }
        return digest.places
            .filter { $0.key != nil }
            .map { ($0, here.distance(from: CLLocation(latitude: $0.lat, longitude: $0.lon))) }
            .filter { $0.1 <= WatchLink.checkInReach }
            .sorted { $0.1 < $1.1 }
            .map(\.0)
    }

    /// Wann hier zuletzt eingecheckt wurde, wenn es jünger als zwei Stunden ist.
    func lastCheckIn(_ p: WatchLink.Digest.Place, now: Date = Date()) -> Date? {
        [checkedIn[p.id], p.checkedIn].compactMap { $0 }.filter { now.timeIntervalSince($0) < 2 * 3600 }.max()
    }

    /// Geht über die Warteschlange des Systems und kommt auch an, wenn das iPhone gerade weit weg ist.
    func checkIn(_ p: WatchLink.Digest.Place) {
        guard let key = p.key else { return }
        let r = WatchLink.CheckInRequest(key: key, name: p.name, type: p.type ?? "", lat: p.lat, lon: p.lon, at: Date())
        guard let data = try? JSONEncoder().encode(r) else { return }
        WCSession.default.transferUserInfo([WatchLink.checkInKey: data])
        checkedIn[p.id] = r.at
        WKInterfaceDevice.current().play(.success)
        show(String(localized: "Eingecheckt: \(p.name)"))
    }

    /// Abhaken auf der Watch: Geht über die Warteschlange des Systems und kommt auch an, wenn das iPhone weit weg ist.
    func markDone(_ id: String) {
        WCSession.default.transferUserInfo([WatchLink.doneKey: id])
        digest.dues.removeAll { $0.id == id }
        DigestShelf.save(digest)
        WKInterfaceDevice.current().play(.success)
    }


    fileprivate func changed(_ status: CLAuthorizationStatus) {
        denied = status == .denied || status == .restricted
        if phase == .recording, !denied { begin() }
    }

    // MARK: Sichern

    private struct Saved: Codable {
        var phase: WatchLink.Phase
        var lat: [Double]
        var lon: [Double]
        var meters: Double
        var banked: Double
        var runningSince: Date?
        var startedAt: Date?
    }

    private func persist() {
        let s = Saved(phase: phase, lat: coordinates.map(\.latitude), lon: coordinates.map(\.longitude), meters: meters,
                      banked: banked, runningSince: runningSince, startedAt: startedAt)
        try? FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(s).write(to: file, options: .atomic)
    }

    private func restore() {
        guard let data = try? Data(contentsOf: file), let s = try? JSONDecoder().decode(Saved.self, from: data), s.phase != .idle else { return }
        phase = s.phase
        coordinates = zip(s.lat, s.lon).map { CLLocationCoordinate2D(latitude: $0, longitude: $1) }
        meters = s.meters
        banked = s.banked
        runningSince = s.runningSince
        startedAt = s.startedAt
        if phase == .recording { begin() }
    }
}

extension WatchModel: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor in for l in locations { self.take(l) } }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in self.changed(status) }
    }
}

extension WatchModel: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        Task { @MainActor in self.report() }
        take(session.receivedApplicationContext)
    }
    nonisolated func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) { take(context) }
    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        take(message)
        command(message, queued: false)
    }
    /// Ein Befehl vom iPhone, der direkt nicht ankam (Watch gerade nicht erreichbar).
    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        command(userInfo, queued: true)
    }

    private nonisolated func command(_ dict: [String: Any], queued: Bool) {
        guard let raw = dict[WatchLink.commandKey] as? String, let c = WatchLink.Command(rawValue: raw) else { return }
        let walk = (dict[WatchLink.commandWalkKey] as? Double).map { Date(timeIntervalSince1970: $0) }
        let at = (dict[WatchLink.commandAtKey] as? Double).map { Date(timeIntervalSince1970: $0) }
        Task { @MainActor in self.perform(c, walk: walk, sentAt: at, queued: queued) }
    }

    /// Stand der Runde und Zusammenfassung, wie sie vom iPhone kommen.
    private nonisolated func take(_ dict: [String: Any]) {
        if let data = dict[WatchLink.statusKey] as? Data, let status = try? JSONDecoder().decode(WatchLink.PhoneStatus.self, from: data) {
            Task { @MainActor in self.apply(status) }
        }
        if let data = dict[WatchLink.digestKey] as? Data, let d = try? JSONDecoder().decode(WatchLink.Digest.self, from: data) {
            Task { @MainActor in self.apply(d) }
        }
        if let data = dict[WatchLink.feedKey] as? Data, let f = try? JSONDecoder().decode([WatchLink.Post].self, from: data) {
            Task { @MainActor in self.apply(f) }
        }
    }
}

// MARK: Ansichten

struct WalkView: View {
    @Environment(WatchModel.self) private var model

    var body: some View {
        #if DEBUG
        // Aufnahmen: `-neues` zeigt die Liste, `-bericht` den ersten Eintrag.
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-neues") || args.contains("-bericht") {
            NavigationStack {
                if args.contains("-bericht"), let p = model.feed.first { PostView(id: p.id) } else { FeedListView() }
            }
        } else {
            walkBody
        }
        #else
        walkBody
        #endif
    }

    @ViewBuilder
    private var walkBody: some View {
        if let walk = model.finished {
            FinishedView(walk: walk)
        } else if model.shownPhase == .idle {
            StartView()
        } else {
            RunningView()
        }
    }
}

private struct StartView: View {
    @Environment(WatchModel.self) private var model

    var body: some View {
        let d = model.digest
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        let name = model.phone.dogName.isEmpty ? d.dogName : model.phone.dogName
                        Text(name.isEmpty ? String(localized: "Gassi") : String(localized: "Gassi mit \(name)"))
                            .font(.system(.title3, design: .rounded, weight: .semibold))
                            .minimumScaleFactor(0.7)
                        if let paws = d.heat(), let air = d.air, let surface = d.surface() { HeatLine(paws: paws, air: air, surface: surface) }
                        if let note = model.queuedNote {
                            Text(note).font(.footnote).foregroundStyle(.secondary)
                        }
                        if model.denied {
                            Text("Erlaube den Standort in den Einstellungen der Watch.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Button { model.start() } label: {
                            Text("Runde starten")
                        }
                        .buttonStyle(WatchButtonStyle(level: .accent))
                    }
                    .listRowBackground(Color.clear)
                }
                Section {
                    if !model.feed.isEmpty {
                        NavigationLink { FeedListView() } label: { row("Neues", "", symbol: "bubble.left.and.text.bubble.right") }
                    }
                    if !d.places.isEmpty {
                        NavigationLink { PlacesView() } label: { row("Ziele", "\(d.places.count)", symbol: "location.north.circle") }
                    }
                    NavigationLink { WeekView() } label: {
                        row("Woche", "\(WalkText.km(d.weekMeters)) km", symbol: "pawprint")
                    }
                    if !d.dues.isEmpty {
                        NavigationLink { DuesView() } label: { row("Ansteht", "\(d.dues.count)", symbol: "cross.case") }
                    }
                }
            }
        }
    }

    private func row(_ title: LocalizedStringKey, _ value: String, symbol: String) -> some View {
        HStack {
            Image(systemName: symbol).foregroundStyle(Mandarine.color)
            Text(title).lineLimit(1).minimumScaleFactor(0.8)
            Spacer(minLength: 4)
            Text(value).foregroundStyle(.secondary).monospacedDigit()
        }
    }
}

/// „31 °C – Asphalt 62 °C“, rot oder gelb.
private struct HeatLine: View {
    let paws: Asphalt.Paws
    let air: Double
    let surface: Double

    var body: some View {
        let color: Color = paws == .bad ? .red : .yellow
        VStack(alignment: .leading, spacing: 1) {
            Label("\(Int(air.rounded())) °C – Asphalt \(Int(surface.rounded())) °C", systemImage: "sun.max.fill")
                .font(.footnote.weight(.semibold)).foregroundStyle(color)
            Text(paws == .bad ? String(localized: "Zu heiß für die Pfoten. Auf Gras ausweichen.") : String(localized: "Schattenroute wählen."))
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}

// MARK: Ziele

private struct PlacesView: View {
    @Environment(WatchModel.self) private var model
    @State private var guide = Guide()

    var body: some View {
        List(model.digest.places) { p in
            NavigationLink { GuideView(place: p, guide: guide) } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(p.name).lineLimit(2)
                    HStack(spacing: 4) {
                        if model.lastCheckIn(p) != nil { Image(systemName: "checkmark").foregroundStyle(Mandarine.color) }
                        Text(p.kind)
                        if let m = guide.distance(to: p) { Text("· \(WalkText.distance(m))") }
                    }
                    .font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Ziele")
        .onAppear { guide.start() }
        .onDisappear { guide.stop() }
    }
}

/// Wo man steht und wohin die Uhr zeigt – für den Pfeil zum Ziel.
@MainActor
@Observable
final class Guide: NSObject, CLLocationManagerDelegate {
    private(set) var here: CLLocation?
    private(set) var heading: Double?
    @ObservationIgnored private let manager = CLLocationManager()
    @ObservationIgnored private var users = 0

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = 2
    }

    func start() {
        users += 1
        guard users == 1 else { return }
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        manager.startUpdatingLocation()
        if CLLocationManager.headingAvailable() { manager.startUpdatingHeading() }
    }

    func stop() {
        users = max(0, users - 1)
        guard users == 0 else { return }
        manager.stopUpdatingLocation()
        manager.stopUpdatingHeading()
    }

    func distance(to p: WatchLink.Digest.Place) -> Double? {
        here.map { $0.distance(from: CLLocation(latitude: p.lat, longitude: p.lon)) }
    }

    /// Richtung zum Ziel, von Norden im Uhrzeigersinn (Grad).
    func bearing(to p: WatchLink.Digest.Place) -> Double? {
        guard let here else { return nil }
        let φ1 = here.coordinate.latitude * .pi / 180, φ2 = p.lat * .pi / 180
        let Δλ = (p.lon - here.coordinate.longitude) * .pi / 180
        let y = sin(Δλ) * cos(φ2)
        let x = cos(φ1) * sin(φ2) - sin(φ1) * cos(φ2) * cos(Δλ)
        return (atan2(y, x) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let l = locations.last, l.horizontalAccuracy >= 0, l.horizontalAccuracy <= 60 else { return }
        Task { @MainActor in self.here = l }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateHeading h: CLHeading) {
        let v = h.trueHeading >= 0 ? h.trueHeading : h.magneticHeading
        Task { @MainActor in self.heading = v }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}

private struct GuideView: View {
    @Environment(WatchModel.self) private var model
    let place: WatchLink.Digest.Place
    let guide: Guide
    @State private var arrived = false

    var body: some View {
        let dist = guide.distance(to: place)
        VStack(spacing: 6) {
            if let dist, dist < 40 {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 54)).foregroundStyle(Mandarine.color)
                Text("Angekommen").font(.system(.headline, design: .rounded))
            } else if let b = guide.bearing(to: place) {
                Image(systemName: "location.north.fill")
                    .font(.system(size: 58))
                    .foregroundStyle(Mandarine.color)
                    // Ohne Kompass zeigt der Pfeil nach Norden-oben wie eine Karte.
                    .rotationEffect(.degrees(b - (guide.heading ?? 0)))
                    .animation(.easeOut(duration: 0.3), value: b - (guide.heading ?? 0))
                if let dist { Text(WalkText.distance(dist)).font(.system(size: 28, weight: .bold, design: .rounded)).monospacedDigit() }
                if guide.heading == nil { Text("Pfeil zeigt nach Norden ausgerichtet.").font(.caption2).foregroundStyle(.secondary) }
            } else {
                ProgressView()
                Text("Suche Standort …").font(.footnote).foregroundStyle(.secondary)
            }
            Text(place.name).font(.footnote).multilineTextAlignment(.center).lineLimit(2)
            if place.key != nil, let dist, dist <= WatchLink.checkInReach {
                if let at = model.lastCheckIn(place) {
                    Label(String(localized: "Eingecheckt um \(at.formatted(date: .omitted, time: .shortened))"), systemImage: "checkmark")
                        .font(.caption2.weight(.semibold)).foregroundStyle(Mandarine.color)
                } else {
                    Button("Einchecken") { model.checkIn(place) }
                        .buttonStyle(WatchButtonStyle(level: .secondary, small: true))
                }
            }
        }
        .onAppear { guide.start() }
        .onDisappear { guide.stop() }
        .onChange(of: (dist ?? 999) < 40) { _, now in
            if now, !arrived { arrived = true; WKInterfaceDevice.current().play(.success) }
        }
    }
}

// MARK: Woche

private struct WeekView: View {
    @Environment(WatchModel.self) private var model

    var body: some View {
        let d = model.digest
        List {
            VStack(alignment: .leading, spacing: 0) {
                Text("\(WalkText.km(d.weekMeters)) km").font(.system(size: 34, weight: .bold, design: .rounded)).monospacedDigit()
                Text(d.weekWalks == 1 ? String(localized: "1 Runde seit Montag") : String(localized: "\(d.weekWalks) Runden seit Montag"))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .listRowBackground(Color.clear)
            if !d.recent.isEmpty {
                Section("Letzte Runden") {
                    ForEach(d.recent) { w in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(w.start.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).locale(AppLocale.current)))
                                .font(.caption2).foregroundStyle(.secondary)
                            HStack {
                                Text("\(WalkText.km(w.meters)) km").monospacedDigit()
                                Spacer()
                                Text(WalkText.clock(w.seconds)).foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Woche")
    }
}

// MARK: Was ansteht

private struct DuesView: View {
    @Environment(WatchModel.self) private var model

    var body: some View {
        List(model.digest.dues) { due in
            VStack(alignment: .leading, spacing: 4) {
                Text(due.title).font(.headline).lineLimit(2)
                Text(Self.when(due)).font(.caption2).foregroundStyle(due.due < Calendar.current.startOfDay(for: Date()) ? .red : .secondary)
                if due.doneable {
                    Button("Erledigt") { model.markDone(due.id) }
                        .buttonStyle(WatchButtonStyle(level: .confirm))
                }
            }
        }
        .navigationTitle("Was ansteht")
    }

    static func when(_ due: WatchLink.Digest.Due) -> String {
        let cal = Calendar.current
        let n = cal.dateComponents([.day], from: cal.startOfDay(for: Date()), to: cal.startOfDay(for: due.due)).day ?? 0
        if n == -1 { return String(localized: "\(due.kind), seit gestern fällig") }
        if n < 0 { return String(localized: "\(due.kind), seit \(-n) Tagen fällig") }
        if n == 0 { return String(localized: "\(due.kind), heute fällig") }
        return n == 1 ? String(localized: "\(due.kind), in 1 Tag fällig") : String(localized: "\(due.kind), in \(n) Tagen fällig")
    }
}

/// Abschließen speichert die Runde sofort. Abbrechen (klein, mit Rückfrage) beendet sie ohne Speichern.
private struct RunningView: View {
    @Environment(WatchModel.self) private var model
    @State private var confirmsDiscard = false
    @State private var picksPlace = false

    var body: some View {
        VStack(spacing: 4) {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(status).font(.footnote.weight(.semibold)).foregroundStyle(model.shownPhase == .paused ? .secondary : Mandarine.color)
                            .lineLimit(1).minimumScaleFactor(0.7)
                        Spacer(minLength: 4)
                        // Klein und mit Rückfrage, auf Höhe von „Unterwegs“: Abbrechen ist die Ausnahme.
                        Button("Abbrechen") { confirmsDiscard = true }
                            .buttonStyle(.plain)
                            .font(.footnote.weight(.semibold)).foregroundStyle(WatchButtonStyle.ink2)
                            .padding(.vertical, 6).contentShape(Rectangle())
                    }
                    Text(WalkText.clock(model.shownSeconds(at: ctx.date)))
                        .font(.system(size: 46, weight: .bold, design: .rounded)).monospacedDigit()
                        .minimumScaleFactor(0.6).lineLimit(1)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(WalkText.km(model.shownMeters)).font(.system(size: 26, weight: .semibold, design: .rounded)).monospacedDigit()
                        Text("km").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
            if let note = model.queuedNote {
                Text(note).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(.opacity)
            } else if !open.isEmpty {
                checkInChip
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                Button { model.togglePause() } label: {
                    Text(model.shownPhase == .paused ? String(localized: "Weiter") : String(localized: "Pause"))
                }
                .buttonStyle(WatchButtonStyle(level: .secondary, small: true))
                // Abschließen heißt Speichern – ohne Rückfrage.
                Button { model.end() } label: {
                    Text("Abschließen")
                }
                .buttonStyle(WatchButtonStyle(level: .confirm, small: true))
            }
        }
        .confirmationDialog("Runde abbrechen?", isPresented: $confirmsDiscard, titleVisibility: .visible) {
            Button("Runde verwerfen", role: .destructive) { model.discardRunning() }
            Button("Weiterlaufen", role: .cancel) {}
        } message: {
            Text("Die Runde wird nicht gespeichert.")
        }
        .sheet(isPresented: $picksPlace) {
            List(open) { p in
                Button { model.checkIn(p); picksPlace = false } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(p.name).lineLimit(2)
                        Text(p.kind).font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Einchecken")
        }
        // Einmal tippen am Handgelenk, sobald ein Ort in Reichweite kommt.
        .onChange(of: open.first?.id) { _, id in
            if id != nil { WKInterfaceDevice.current().play(.notification) }
        }
    }

    /// Orte in Reichweite, an denen heute noch nicht (in den letzten zwei Stunden) eingecheckt wurde.
    private var open: [WatchLink.Digest.Place] { model.reachable().filter { model.lastCheckIn($0) == nil } }

    /// Einchecken, ohne die Runde zu unterbrechen: ein Ort direkt, mehrere zur Auswahl.
    private var checkInChip: some View {
        let list = open
        return Button {
            if list.count == 1 { model.checkIn(list[0]) } else { picksPlace = true }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "mappin.and.ellipse").font(.footnote.weight(.semibold)).foregroundStyle(Mandarine.color)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Einchecken").font(.footnote.weight(.semibold)).foregroundStyle(Mandarine.color)
                    Text(list.count == 1 ? list[0].name : String(localized: "\(list.count) Orte in der Nähe"))
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Color.white.opacity(0.12), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var status: String {
        let where_ = model.followsPhone ? String(localized: " auf dem iPhone") : ""
        return (model.shownPhase == .paused ? String(localized: "Pause") : String(localized: "Unterwegs")) + where_
    }
}

private struct FinishedView: View {
    @Environment(WatchModel.self) private var model
    let walk: WatchLink.FinishedWalk

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Runde gespeichert").font(.footnote.weight(.semibold)).foregroundStyle(Mandarine.color)
            Text(WalkText.distance(walk.meters)).font(.system(size: 34, weight: .bold, design: .rounded)).minimumScaleFactor(0.6).lineLimit(1)
            Text(WalkText.duration(walk.seconds)).font(.system(.headline, design: .rounded)).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Button { model.closeFinished() } label: {
                Text("Fertig")
            }
            .buttonStyle(WatchButtonStyle(level: .confirm, small: true))
        }
    }
}

/// Das Button-Konzept der App auf der Watch (immer dunkler Grund): Akzent (Neues beginnen) Mandarine mit dunkler
/// Schrift, Bestätigen hell mit dunkler Schrift, Zweitrangig dunkles Mandarine mit Mandarine-Schrift – alle ≥ 4,5:1.
struct WatchButtonStyle: ButtonStyle {
    enum Level { case accent, confirm, secondary }
    let level: Level
    var small = false
    @Environment(\.isEnabled) private var enabled

    static let ink = Color(red: 0x16 / 255, green: 0x14 / 255, blue: 0x1A / 255)
    static let ink2 = Color(red: 0xB3 / 255, green: 0xAC / 255, blue: 0xBF / 255)
    private static let light = Color(red: 0xF1 / 255, green: 0xEE / 255, blue: 0xF4 / 255)
    private static let soft = Color(red: 0x3A / 255, green: 0x25 / 255, blue: 0x19 / 255)

    func makeBody(configuration: Configuration) -> some View {
        let (fill, text): (Color, Color) = switch level {
        case .accent: (Mandarine.color, Self.ink)
        case .confirm: (Self.light, Self.ink)
        case .secondary: (Self.soft, Mandarine.color)
        }
        configuration.label
            .font(.system(small ? .body : .headline, design: .rounded, weight: .semibold))
            .lineLimit(1).minimumScaleFactor(0.7)
            .foregroundStyle(text)
            .frame(maxWidth: .infinity, minHeight: small ? 40 : 44)
            .background(fill, in: Capsule())
            .contentShape(Capsule())
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
    }
}
