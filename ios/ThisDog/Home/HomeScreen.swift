import CoreLocation
import SwiftUI

/// Wohin die App gerade soll: der Bereich und, wenn nötig, ein Ort, der in Gassi aufgehen soll.
@MainActor
@Observable
final class Router {
    var tab: AppTab
    var place: Place?
    /// Der Reiter, der in Gassi aufgehen soll (etwa „Runden“ von der Zeile „Runde“ auf der Startseite).
    var reiter: GassiReiter?
    /// Eine Runde, die in Gassi auf der Karte aufgehen soll (Reiter „Runden“).
    var walk: Walk?
    /// Was nach dem Antippen einer Mitteilung im Bereich aufgehen soll (ein Termin, die Berichte, der Notfallpass …).
    /// Der Bereich, der es zeigt, setzt es zurück.
    var show: NoticeTarget.Show?
    /// Food-Check und Ratgeber, als eigene Ansicht über allem (früher ein eigener Bereich).
    var knowledge = false
    /// Wann zuletzt in „Neues“ geschaut wurde – daraus der Punkt am Tab.
    private(set) var feedSeen = FeedSeen.last
    init(tab: AppTab) { self.tab = tab }

    func markFeedSeen() {
        feedSeen = Date()
        FeedSeen.last = feedSeen
    }
}

/// Die Startseite: Zuerst, was heute für den Hund zu tun ist (Füttern, Medikament, Runde) – zum Abhaken für alle im
/// Rudel –, dann die Runde, die anderen Hunde, was im Rudel neu ist, was sonst ansteht, die Woche und Orte, an denen
/// ihr noch nicht wart.
struct HomeScreen: View {
    @Environment(DogStore.self) private var store
    @Environment(Dogs.self) private var dogs
    @Environment(Account.self) private var account
    @Environment(WalkRecorder.self) private var recorder
    @Environment(Router.self) private var router
    @Environment(\.horizontalSizeClass) private var hClass
    /// Kompakt nur beim iPhone im Querformat: wenig Höhe, viel Breite.
    @Environment(\.verticalSizeClass) private var vClass
    @Environment(\.tabDockClearance) private var dockClearance

    @State private var places: [Place] = []
    /// „Runde starten“ bei abgelehntem Standort: erst sagen, dass nur die Zeit zählt (I-01).
    @State private var asksLocation = false
    @State private var loading = false
    /// Wo die Ziele zuletzt gesucht wurden (siehe Gassi).
    @State private var placesCenter: CLLocationCoordinate2D?
    @State private var showsAccount = false
    @State private var showsEmergency = false
    @State private var sheet: HomeSheet?

    enum HomeSheet: String, Identifiable { case handover, report, walk; var id: String { rawValue } }
    /// Wie oft ThisDog, das Maskottchen, auf die Nase gestupst wurde: Jedes Mal kommt ein neuer Spruch.
    @State private var boops = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NavigationStack {
            Group {
                if vClass == .compact {
                    landscape
                } else if hClass == .regular {
                    FoldSplit {
                        ScrollView { VStack(alignment: .leading, spacing: 32) { greeting; lostBanner; sitterCard; todayCard; walkCard; OutsideBlock(); weekBlock }.padding(.horizontal, 32).padding(.vertical, 24) }
                    } trailing: {
                        ScrollView { VStack(alignment: .leading, spacing: 32) { allDogs; news; upcoming; discover }.padding(.horizontal, 32).padding(.vertical, 24) }
                    }
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 32) {
                            greeting; lostBanner; sitterCard; todayCard; walkCard; allDogs; news; OutsideBlock(); upcoming; weekBlock; discover
                        }
                        .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 24)
                    }
                    .defaultScrollAnchor(Self.debugAnchor)
                }
            }
            .background(Palette.paper)
            .statusBarFade()
            .clearsTabDock()
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showsAccount) { SettingsScreen() }
            .sheet(isPresented: $showsEmergency) { EmergencyPassScreen() }
            .sheet(item: $sheet) { s in
                switch s {
                case .handover: HandoverSheet()
                case .report: ReportEditor()
                case .walk: ManualWalkSheet()
                }
            }
            .task(id: spot == nil) {
                if spot == nil, recorder.isAuthorized { recorder.locateOnce() }
                await loadPlaces()
            }
            .onChange(of: recorder.here.map { [$0.latitude, $0.longitude] }) {
                guard let here = recorder.here, !loading,
                      placesCenter.map({ Track.distance($0, here) >= PlaceFinder.refreshDistance }) ?? true else { return }
                Task { await loadPlaces() }
            }
        }
    }

    /// Für Bildschirmfotos der ganzen Seite: `-blick mitte` oder `-blick unten`.
    private static var debugAnchor: UnitPoint? {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-blick"), i + 1 < args.count {
            return ["mitte": UnitPoint(x: 0.5, y: 0.45), "unten": .bottom][args[i + 1]]
        }
        #endif
        return nil
    }

    /// iPhones ohne Platz für die Leiste an der Seite: Sie liegt auch quer unten, die linke Spalte ist niedriger.
    private var tight: Bool { vClass == .compact && dockClearance > 0 }

    /// iPhone quer: Die Frage nach der Runde steht fest links, der Button bleibt immer in Reichweite. Rechts läuft der Rest.
    private var landscape: some View {
        HStack(alignment: .top, spacing: 20) {
            GeometryReader { g in
                ScrollView {
                    walkCard
                        .frame(minHeight: g.size.height - 20)
                        .padding(.vertical, 10)
                }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize)
                // Die Pfötchen dürfen über den Rand der Spalte fliegen.
                .scrollClipDisabled()
            }
            .frame(width: 350)
            ScrollView {
                VStack(alignment: .leading, spacing: 28) { greeting; lostBanner; sitterCard; todayCard; allDogs; news; OutsideBlock(); upcoming; weekBlock; discover }
                    .padding(.top, 10).padding(.bottom, 24)
            }
        }
        .padding(.horizontal, 4)
    }

    private var dogName: String { store.profile.name }

    /// Entlaufen: steht über allem, bei allen im Rudel.
    @ViewBuilder
    private var lostBanner: some View {
        if store.profile.isLost { LostDogBanner { showsEmergency = true } }
    }
    private var spot: CLLocationCoordinate2D? { recorder.here ?? LastPlace.load() }

    // MARK: Alltag

    private var sitterCard: some View {
        SitterCard(onHandover: { sheet = .handover }, onReport: { sheet = .report })
    }

    @ViewBuilder
    private var todayCard: some View {
        if store.hasProfile { TodayPlanCard(onPlanMeals: { sheet = .handover }) }
    }

    private var allDogs: some View { AllDogsToday() }

    private var news: some View { PackNewsSection() }

    // MARK: Gruß

    private var greeting: some View {
        VStack(alignment: .leading, spacing: 14) {
            DogSwitcher()
            salutation
            WhatsNewHint()
        }
    }

    private var salutation: some View {
        HStack(spacing: 14) {
            AvatarView(image: store.avatarImage(Avatar.dog), name: dogName, size: 52, isDog: true)
            // Gruß leise, Name groß: klare Stufen statt einer grauen Zeile.
            VStack(alignment: .leading, spacing: 0) {
                Text(myName.isEmpty ? Self.salute() : "\(Self.salute()),")
                    .font(myName.isEmpty ? .display(26, weight: .bold, relativeTo: .title2) : .subheadline.weight(.medium))
                    .foregroundStyle(myName.isEmpty ? Palette.ink : Palette.ink2)
                if !myName.isEmpty {
                    Text(myName).font(.display(26, weight: .bold, relativeTo: .title2)).foregroundStyle(Palette.ink)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .accessibilityElement(children: .combine)
            Spacer(minLength: 4)
            greetingButton(String(localized: "Rudel"), symbol: "rudel") { account.presentsPack = true }
            greetingButton(String(localized: "Einstellungen"), symbol: "einstellungen") { showsAccount = true }
        }
    }

    /// Der eigene Name: aus dem Rudel, wenn es eins mit anderen gibt – sonst ist „Besitzer:in“ im Profil man selbst.
    /// Partner:innen und Hundesitter:innen würden sonst mit dem Namen aus dem Profil begrüßt.
    private var myName: String {
        if let pack = account.pack(of: store), pack.members.count > 1 {
            return pack.members.first { $0.id == account.me }?.name ?? ""
        }
        return store.profile.ownerName
    }

    private func greetingButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            LineIcon(symbol, size: 26)
        }
        .buttonStyle(.symbol(outlined: false))
        .accessibilityLabel(title)
    }

    static func salute(at date: Date = Date()) -> String {
        switch Calendar.gregorianLocal.component(.hour, from: date) {
        case 5..<11: String(localized: "Guten Morgen")
        case 11..<18: String(localized: "Hallo")
        default: String(localized: "Guten Abend")
        }
    }

    // MARK: Runde

    private var todayWalks: [Walk] { store.walks.filter { $0.day == .today } }

    private var isWalking: Bool { recorder.phase != .idle || recorder.runsOnWatch }

    /// Heute schon draußen gewesen: Die Karte darf kleiner werden, die Abhakliste ist dann wichtiger.
    private var compactWalk: Bool { !todayWalks.isEmpty && !isWalking && vClass != .compact }

    private var walkCard: some View {
        let quer = vClass == .compact
        return VStack(alignment: .leading, spacing: tight ? 8 : 12) {
            Text(Self.headline(walking: isWalking, walkedToday: !todayWalks.isEmpty))
                .font(.display(tight || compactWalk ? 23 : 27, weight: .medium))
                .foregroundStyle(Palette.ink)
            HStack(alignment: .center, spacing: 2) {
                speechBubble.frame(maxWidth: .infinity, alignment: .leading)
                boopableMark
            }
            Text(walkLine).font(quer ? .subheadline : .body).foregroundStyle(Palette.ink2)
            // Quer füllt die Karte die Spalte: Der Button steht dann unten, beim Daumen.
            if quer { Spacer(minLength: 0) }
            Button {
                if recorder.phase == .idle, recorder.isDenied, !recorder.runsOnWatch { asksLocation = true; return }
                if recorder.phase == .idle { recorder.start() }
                router.tab = .gassi
            } label: {
                Text(isWalking ? String(localized: "Zur Runde") : todayWalks.isEmpty ? String(localized: "Runde starten") : String(localized: "Noch eine Runde"))
            }
            .buttonStyle(.accent)
            .padding(.top, tight ? 0 : 4)
            // Vergessen zu starten? Dann eben hinterher.
            if !isWalking {
                Button { sheet = .walk } label: { Text("Ohne Aufzeichnung unterwegs gewesen? Nachtragen") }
                    .buttonStyle(.textLink(.footnote.weight(.semibold)))
                    .frame(maxWidth: .infinity)
            }
        }
        .locationStartGate($asksLocation) { recorder.start(); router.tab = .gassi }
        .padding(tight ? 16 : 20)
        .frame(maxHeight: quer ? .infinity : nil, alignment: .top)
        .background(Palette.soft, in: RoundedRectangle(cornerRadius: 32, style: .continuous))
        #if DEBUG
        .task {
            guard ProcessInfo.processInfo.arguments.contains("-stupsen") else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                boops += 1
            }
        }
        #endif
    }

    /// Was ThisDog gerade zu sagen hat.
    private var speechBubble: some View {
        let last = store.walks.max { $0.start < $1.start }?.day
        return Text(Self.dogLine(walking: isWalking, walkedToday: !todayWalks.isEmpty, lastWalk: last, today: .today,
                                 hour: Calendar.gregorianLocal.component(.hour, from: Date()), seed: Self.daySeed() + boops))
            .font(.display(19, weight: .medium, relativeTo: .headline))
            .foregroundStyle(Palette.ink)
            .fixedSize(horizontal: false, vertical: true)
            .contentTransition(.opacity)
            .animation(.snappy, value: boops)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(alignment: .trailing) {
                BubbleTail().fill(Palette.surface).frame(width: 12, height: 18).offset(x: 10)
            }
            .padding(.trailing, 10)
    }

    /// Stupsen erlaubt: Das Maskottchen wackelt, Pfötchen fliegen, und es kommt ein neuer Spruch.
    private var boopableMark: some View {
        Button { boops += 1 } label: {
            StellaMark(wiggle: boops)
                .frame(width: tight || compactWalk ? 76 : 108, height: tight || compactWalk ? 76 : 108)
                .overlay { if !reduceMotion { PawBurst(trigger: boops) } }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "ThisDog auf die Nase stupsen"))
        .sensoryFeedback(.impact(weight: .light), trigger: boops)
    }

    private static func daySeed(_ date: Date = Date()) -> Int {
        Calendar.gregorianLocal.ordinality(of: .day, in: .year, for: date) ?? 0
    }

    /// Der Spruch zur Lage. Bleibt über den Tag gleich und wechselt erst beim Stupsen (`seed`).
    /// Bewusst mit Ausrufezeichen: Hier spricht der Hund. Sonst verzichtet die App darauf.
    static func dogLine(walking: Bool, walkedToday: Bool, lastWalk: Day?, today: Day, hour: Int, seed: Int) -> String {
        let lines: [String]
        if walking {
            lines = [String(localized: "Hier riecht’s super!"), String(localized: "Nicht so schnell, ich les noch!"), String(localized: "Da! Ein Stock!")]
        } else if walkedToday {
            lines = [String(localized: "Schön war’s. Jetzt Sofa?"), String(localized: "Ich bin wunschlos. Fast. Leckerli?"), String(localized: "Morgen wieder? Morgen wieder!")]
        } else if lastWalk == nil {
            lines = [String(localized: "Unsere erste Runde! Ich bin so bereit."), String(localized: "Raus? Raus! Raus?!"), String(localized: "Ich hol schon mal die Leine.")]
        } else if let lastWalk, lastWalk.days(until: today) >= 3 {
            lines = [String(localized: "Hallo? Die Leine vermisst mich."), String(localized: "Die Wiese hat nach uns gefragt."), String(localized: "Ich hab schon alles hier beschnüffelt.")]
        } else if hour < 11 {
            lines = [String(localized: "Aufstehen! Die Wiese wartet."), String(localized: "Raus? Raus! Raus?!"), String(localized: "Ich hol schon mal die Leine.")]
        } else if hour < 18 {
            lines = [String(localized: "Ich hab da was gerochen. Komm mit!"), String(localized: "Raus? Raus! Raus?!"), String(localized: "Ich warte nur ganz zufällig an der Tür.")]
        } else {
            lines = [String(localized: "Noch eine Schnüffelrunde?"), String(localized: "Einmal noch um den Block?"), String(localized: "Im Dunkeln riecht alles besser.")]
        }
        return lines[((seed % lines.count) + lines.count) % lines.count]
    }

    // MARK: Woche

    private var weekBlock: some View {
        // Auf der Startseite keine Serien und keine Wochenstrecke zum Angeben: Raus geht man ohnehin mehrmals am Tag,
        // und eine Zahl, die man nicht beeinflussen will, motiviert nicht, sie nervt. Stattdessen ein Spruch zum
        // Schmunzeln. (Die Woche in Gassi nennt die Kilometer als Rückblick, nicht als Ziel.)
        VStack(alignment: .leading, spacing: 10) {
            WeekLeash(walks: store.walks)
            Text(Saying.of(.today)).font(.subheadline.weight(.medium)).foregroundStyle(Palette.ink2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    static func headline(walking: Bool, walkedToday: Bool) -> String {
        if walking { return String(localized: "Ihr seid unterwegs.") }
        return walkedToday ? String(localized: "Schön, ihr wart heute schon draußen.") : String(localized: "Zeit für eine Runde?")
    }

    private var walkLine: String {
        if recorder.runsOnWatch {
            guard let m = recorder.onWatch?.meters else { return String(localized: "Die Runde läuft auf deiner Watch.") }
            return String(localized: "Auf der Watch: \(WalkText.distance(m)) bis jetzt.")
        }
        if recorder.phase != .idle { return String(localized: "\(WalkText.distance(recorder.meters)) bis jetzt. Viel Spaß.") }
        if !todayWalks.isEmpty {
            let m = todayWalks.reduce(0) { $0 + $1.meters }, s = todayWalks.reduce(0) { $0 + $1.seconds }
            return String(localized: "Heute \(WalkText.distance(m)) in \(WalkText.duration(s))")
        }
        guard let last = store.walks.max(by: { $0.start < $1.start }) else {
            return String(localized: "Tipp auf „Runde starten“, wenn ihr losgeht. Das Telefon kann in die Tasche.")
        }
        return dogName.isEmpty
            ? String(localized: "Eure letzte Runde: \(CheckIns.whenText(last.startDate)), \(WalkText.distance(last.meters)).")
            : String(localized: "\(Wording.genitive(dogName)) letzte Runde: \(CheckIns.whenText(last.startDate)), \(WalkText.distance(last.meters)).")
    }

    // MARK: Neues entdecken

    /// Die nächsten Orte, an denen ihr noch nicht eingecheckt habt.
    static func unvisited(_ places: [Place], checkIns: [CheckIn], limit: Int = 3) -> [Place] {
        let seen = Set(checkIns.map(\.place))
        return Array(places.filter { !seen.contains(CheckIn(place: $0).place) }.prefix(limit))
    }

    @ViewBuilder
    private var discover: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Hier wart ihr noch nicht").font(.display(22, weight: .semibold)).foregroundStyle(Palette.ink).padding(.bottom, 6)
            let list = Self.unvisited(places, checkIns: store.checkIns)
            if !list.isEmpty {
                ForEach(list) { p in
                    row(symbol: p.isDogZone ? "hund" : "park", title: p.name, line: placeLine(p)) { router.place = p; router.tab = .gassi }
                }
            } else if loading {
                ProgressView().frame(maxWidth: .infinity, minHeight: 60)
            } else if spot == nil, recorder.isDenied {
                // Einmal abgelehnt, kann die App nicht mehr fragen: der Weg führt in die Einstellungen (I-02).
                LocationOffNote(text: String(localized: "Standort ist aus. Erlaube ihn in den Einstellungen, dann zeigt dir ThisDog Parks und Hundezonen in der Nähe."))
            } else if spot == nil {
                Text("Erlaube den Standort, dann zeigt dir ThisDog Parks und Hundezonen in der Nähe.")
                    .font(.subheadline).foregroundStyle(Palette.ink2)
                Button("Standort freigeben", icon: "ort") { recorder.locateOnce() }
                    .buttonStyle(.textLink)
            } else {
                Text("Ihr kennt schon alle Orte in der Nähe. Kennst du noch einen? Trag ihn in Gassi ein.")
                    .font(.subheadline).foregroundStyle(Palette.ink2)
            }
        }
    }

    private func placeLine(_ p: Place) -> String {
        guard let spot else { return p.label }
        let far = Track.distance(spot, p.coordinate)
        return p.name == p.label ? String(localized: "\(WalkText.distance(far)) entfernt") : String(localized: "\(p.label), \(WalkText.distance(far)) entfernt")
    }

    private func loadPlaces() async {
        guard let spot else { return }
        loading = true
        placesCenter = spot
        places = await PlaceFinder.near(spot)
        loading = false
    }

    // MARK: Was sonst ansteht

    private var upcoming: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Was sonst ansteht").font(.display(22, weight: .semibold)).foregroundStyle(Palette.ink).padding(.bottom, 6)
            // Die nächsten zwei Termine aus dem Rudelkalender.
            ForEach(NextUp.upcoming(from: dogs.entries, limit: 2), id: \.id) { e in
                let talk = account.talk(of: e, in: dogs)
                let line = [NextUp.remaining(to: e, now: Date()), talk?.takeLine].compactMap { $0 }.joined(separator: ", ")
                row(symbol: e.symbol ?? EventSymbol.fallback, title: e.dogName.isEmpty ? e.title : "\(e.dogName): \(e.title)", line: line, talk: talk) { router.tab = .kalender }
            }
            // Was bis heute fällig ist und sich abhaken lässt, steht schon in „Heute“.
            if let d = store.dues.first(where: { !($0.due <= .today && store.markableDueIDs.contains($0.id)) }) {
                let n = Day.today.days(until: d.due)
                HStack(spacing: 10) {
                    row(symbol: "notfall", title: d.title, line: Self.dueLine(kind: d.kind, in: n)) { router.tab = .hund }
                    if store.canMarkDone(d) {
                        Button("Erledigt") { withAnimation(.snappy) { store.markDone(d.id) } }
                            .buttonStyle(.level(.secondary, small: true))
                    }
                }
            }
            row(symbol: "lupe", title: String(localized: "Darf mein Hund das fressen?"), line: String(localized: "Im Food-Check nachsehen")) { router.knowledge = true }
        }
    }

    /// „Impfung, seit gestern fällig“, „…, in 3 Tagen fällig“ – mit richtiger Einzahl.
    static func dueLine(kind: String, in n: Int) -> String {
        switch n {
        case ..<(-1): String(localized: "\(kind), seit \(-n) Tagen fällig")
        case -1: String(localized: "\(kind), seit gestern fällig")
        case 0: String(localized: "\(kind), heute fällig")
        case 1: String(localized: "\(kind), morgen fällig")
        default: String(localized: "\(kind), in \(n) Tagen fällig")
        }
    }

    private func row(symbol: String, title: String, line: String, talk: EntryTalk? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                LineIcon(symbol, size: 26).foregroundStyle(Palette.accent)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.body.weight(.semibold)).foregroundStyle(Palette.ink).lineLimit(2)
                    Text(line).font(.subheadline).foregroundStyle(Palette.ink2)
                }
                Spacer(minLength: 8)
                if let n = talk?.comments, n > 0 { CommentBadge(count: n) }
                if let who = talk?.taker { AvatarView(image: who.image, name: who.name, size: 26) }
                LineIcon("chevron-rechts", size: 16).foregroundStyle(Palette.ink3)
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
            .contentShape(.hoverEffect, RoundedRectangle(cornerRadius: 14, style: .continuous))
            .hoverEffect(.highlight)
        }
        .buttonStyle(.plain)
    }
}

/// Das Schwänzchen der Sprechblase, zeigt zum Maskottchen.
private struct BubbleTail: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.midY))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

/// Pfötchen, die beim Stupsen auffliegen und verblassen.
private struct PawBurst: View {
    var trigger: Int

    var body: some View {
        ZStack {
            ForEach(0..<6, id: \.self) { i in
                let angle = Double(i) / 5 * Double.pi
                LineIcon("hund", size: 16 + CGFloat(i % 3) * 4)
                    .foregroundStyle(Palette.accent)
                    .keyframeAnimator(initialValue: 0.0, trigger: trigger) { view, t in
                        view
                            .rotationEffect(.degrees(cos(angle) * 30))
                            .scaleEffect(0.6 + t * 0.6)
                            .offset(x: cos(angle) * 78 * t, y: -sin(angle) * 92 * t - 16 * t)
                            .opacity(t <= 0 || t >= 1 ? 0 : 1 - t * t)
                    } keyframes: { _ in
                        KeyframeTrack {
                            MoveKeyframe(0)
                            LinearKeyframe(1, duration: 0.9, timingCurve: .easeOut)
                        }
                    }
            }
        }
        .allowsHitTesting(false)
    }
}
