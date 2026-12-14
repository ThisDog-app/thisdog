import MapKit
import SwiftUI

/// Gassi: Die Karte ist die Hauptsache und füllt den Bildschirm; alles andere liegt darüber (`MapStage`).
/// Vor der Runde Reiter für Wohin, Adressen, Runden, Freunde und Revier; jeder nutzt dieselbe Karte.
/// Eine angetippte Runde oder ein Ort erscheint in derselben Karte, nicht in einem eigenen Fenster.
struct GassiScreen: View {
    @Environment(DogStore.self) private var store
    @Environment(Dogs.self) private var dogs
    @Environment(Account.self) private var account
    @Environment(WalkRecorder.self) private var recorder
    @Environment(Router.self) private var router

    @State private var places: [Place] = []
    /// Reiter „Adressen“: Tierärzt:innen, Hundefriseur:innen, Tierbedarf … und welche gerade offen ist.
    @State private var adressen = ServiceList()
    @State private var loadingPlaces = false
    /// Wo die Ziele zuletzt gesucht wurden. Wer sich weiter entfernt, bekommt eine neue Liste.
    @State private var placesCenter: CLLocationCoordinate2D?
    /// Die eben beendete Runde, bis sie behalten oder verworfen ist. Sie liegt auf der Karte.
    @State private var finished: Walk?
    /// Die Runde, die gerade auf der Karte liegt.
    @State private var shownWalk: Walk?
    @State private var reiter: GassiReiter = .wohin
    @State private var detent: StageDetent = .middle
    @State private var confirmsDiscard = false
    @State private var friendInvite: URL?
    @State private var invitingFriend = false
    @State private var showsNearby = false
    /// Der Ort, dessen Seite offen ist (iPhone: als Blatt; Duo und iPad: rechts neben der Karte).
    @State private var selected: Place?
    @State private var addingPlace = false
    @State private var isScout = false
    @State private var showsChecks = false
    /// Unterwegs nicht noch einmal fragen, wenn „Später“ getippt wurde.
    @State private var dismissedNear: Set<String> = []
    @State private var addsManual = false
    /// Ohne Konto: erst erklären, dann ein Konto ohne E-Mail anlegen (Ort eintragen, Freunde einladen).
    @State private var needsAccount = false
    @State private var afterAccount: (() -> Void)?
    /// „Runde starten“ bei abgelehntem Standort.
    @State private var asksLocation = false
    /// Eine Runde löschen (Rundendetail) oder einen Hund aus der Runde nehmen (Chip abwählen).
    @State private var deletingWalk: Walk?
    @State private var removingDog: (walk: Walk, dog: DogStore)?
    @State private var editingWalk: Walk?
    @State private var endingFriend: Friends.Friend?
    @Environment(\.dynamicTypeSize) private var typeSize
    /// Wer mitkommt (siehe `AlongPicker`).
    @AppStorage("gassiHunde") private var alongSaved = ""

    var body: some View {
        stage
        .background(Palette.paper)
        #if DEBUG
        .onAppear {
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-rundekarte") { show(store.walks.max { $0.start < $1.start }) }
            if args.contains("-fertig") { finished = store.walks.max { $0.start < $1.start } }
            if args.contains("-quer") {
                (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.requestGeometryUpdate(.iOS(interfaceOrientations: .landscape))
            }
            if let i = args.firstIndex(of: "-reiter"), i + 1 < args.count, let r = GassiReiter(rawValue: args[i + 1]) { reiter = r }
            if let i = args.firstIndex(of: "-stufe"), i + 1 < args.count, let d = StageDetent(rawValue: args[i + 1]) { detent = d }
        }
        #endif
        .onChange(of: selected?.id) { _, id in
            guard id != nil else { return }
            shownWalk = nil
            adressen.selected = nil
            reiter = .wohin
            makeMapVisible()
        }
        .onChange(of: adressen.selected?.id) { _, id in
            #if DEBUG
            // Bildschirmfotos der ganzen Adressenseite: `-stufe full` gilt weiter.
            if ProcessInfo.processInfo.arguments.contains("-adressenseite") { return }
            #endif
            if id != nil { makeMapVisible() }
        }
        // Beim Start der Runde (nicht bei Pause und Weiter) die Ortsseite schließen.
        .onChange(of: recorder.phase) { old, phase in
            if old == .idle, phase != .idle { shownWalk = nil; selected = nil }
        }
        // Läuft die Runde auf der Watch, kennt das iPhone den Standort sonst nur von vorhin –
        // fürs Einchecken unterwegs alle halbe Minute neu.
        .task(id: recorder.runsOnWatch) {
            while recorder.runsOnWatch, recorder.phase == .idle, !Task.isCancelled {
                if recorder.isAuthorized { recorder.locateOnce() }
                try? await Task.sleep(for: .seconds(30))
            }
        }
        .sheet(isPresented: $showsNearby) { NearbySheet() }
        .sheet(isPresented: $addsManual) { ManualWalkSheet() }
        .sheet(item: $editingWalk) { w in EditWalkSheet(walk: w) { edited in if shownWalk?.id == edited.id { shownWalk = edited } } }
        .confirmationDialog(String(localized: "Freundschaft beenden?"), isPresented: Binding(get: { endingFriend != nil }, set: { if !$0 { endingFriend = nil } }),
                            titleVisibility: .visible, presenting: endingFriend) { f in
            Button(String(localized: "Freundschaft beenden"), role: .destructive) { Task { await account.friends.remove(f) } }
            Button(String(localized: "Abbrechen"), role: .cancel) {}
        } message: { _ in
            Text("Ihr seht euch dann nicht mehr auf der Karte. Um wieder Freunde zu werden, braucht ihr eine neue Einladung.")
        }
        .accountNeeded($needsAccount) { afterAccount?(); afterAccount = nil }
        .locationStartGate($asksLocation) { recorder.start() }
        .confirmationDialog(String(localized: "Runde löschen?"), isPresented: Binding(get: { deletingWalk != nil }, set: { if !$0 { deletingWalk = nil } }),
                            titleVisibility: .visible, presenting: deletingWalk) { w in
            Button(String(localized: "Runde löschen"), role: .destructive) {
                for s in dogs.dogs(of: w) { s.deleteWalk(id: w.id) }
                if shownWalk?.id == w.id { show(nil) }
                if finished?.id == w.id { finished = nil }
            }
            Button(String(localized: "Behalten"), role: .cancel) {}
        } message: { w in
            Text(dogs.dogs(of: w).count > 1 ? String(localized: "Die Runde verschwindet bei allen Hunden und für alle im Rudel – auch aus Woche und Abrechnung.")
                                            : String(localized: "Die Runde verschwindet für alle im Rudel – auch aus Woche und Abrechnung."))
        }
        .confirmationDialog(String(localized: "Aus der Runde nehmen?"), isPresented: Binding(get: { removingDog != nil }, set: { if !$0 { removingDog = nil } }),
                            titleVisibility: .visible) {
            if let r = removingDog {
                Button(String(localized: "\(dogs.name(of: r.dog)) herausnehmen"), role: .destructive) {
                    withAnimation(.snappy) { r.dog.deleteWalk(id: r.walk.id) }
                }
            }
            Button(String(localized: "Abbrechen"), role: .cancel) {}
        } message: {
            Text("Die Runde verschwindet dann bei diesem Hund, auch für die anderen in seinem Rudel.")
        }
        .sheet(isPresented: $showsChecks) { MyChecksScreen() }
        // Prüfungen, die ohne Netz gemacht wurden, gehen raus; ob man Erkunder ist, sagt der Server.
        .task {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-erkunder") { isScout = true }
            #endif
            guard signedIn else { return }
            await CheckQueue.flush()
            isScout = (try? await PlaceService.mine().scout) ?? false
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-erkunder") { isScout = true }
            #endif
        }
        #if DEBUG
        .onAppear {
            if ProcessInfo.processInfo.arguments.contains("-revieransicht") { reiter = .revier }
            if ProcessInfo.processInfo.arguments.contains("-hundnah") { showsNearby = true }
        }
        #endif
        .onChange(of: walking) { _, now in if !now { dismissedNear = [] } }
        // Von der Startseite: Dieser Ort soll aufgehen.
        .task(id: router.place?.id) {
            if let p = router.place { selected = p; router.place = nil }
        }
        // Von der Startseite: „Runde“ öffnet die Runden, eine Runde aus dem Rudel liegt gleich auf der Karte.
        .task(id: router.walk?.id ?? router.reiter?.rawValue) {
            if let w = router.walk { show(w) } else if let r = router.reiter { choose(r) }
            router.walk = nil; router.reiter = nil
        }
        .sheet(isPresented: $addingPlace) {
            if let here = recorder.here {
                AddPlaceSheet(start: here) { p in places.insert(p, at: 0); selected = p }
            }
        }
        // Nach dem Standort wird erst gefragt, wenn jemand ihn freigibt – nicht beim Öffnen der App.
        // Ist er schon freigegeben, holt Gassi ihn beim Zeigen selbst.
        .task(id: recorder.here == nil) {
            if recorder.here == nil {
                if recorder.isAuthorized { recorder.locateOnce() }
            } else if places.isEmpty {
                await loadPlaces()
            }
        }
        // Unterwegs: Liegt der Standort weit genug von der letzten Suche weg, neu suchen.
        .onChange(of: recorder.here.map { [$0.latitude, $0.longitude] }) {
            guard let here = recorder.here, let c = placesCenter, !loadingPlaces,
                  Track.distance(c, here) >= PlaceFinder.refreshDistance else { return }
            Task { await loadPlaces() }
        }
        .animation(.snappy, value: recorder.phase)
        .animation(.snappy, value: nearPlace?.id)
        // Freunde laden und, solange es welche gibt, alle 20 Sekunden schauen, wer unterwegs ist.
        .task {
            await account.friends.load()
            while !Task.isCancelled {
                await account.friends.refreshLive()
                await account.friends.refreshVisits()
                try? await Task.sleep(for: .seconds(Friends.interval))
            }
        }
    }

    // MARK: Karte und Panel

    private var idle: Bool { recorder.phase == .idle }
    private var showsRevier: Bool { idle && finished == nil && reiter == .revier && selected == nil }
    /// Vor der Runde im Reiter „Adressen“: Die Karte zeigt Adressen statt der Gassi-Ziele.
    private var showsServices: Bool { idle && finished == nil && walkOnMap == nil && reiter == .adressen && selected == nil }

    /// Höchstens 40 Adressen auf der Karte, die nächsten (gefiltert wie die Liste); die offene immer.
    private var servicesOnMap: [Service] {
        guard showsServices else { return [] }
        var shown = Array(adressen.list(from: recorder.here).prefix(40))
        if let s = adressen.selected, !adressen.isSponsor(s), !shown.contains(where: { $0.id == s.id }) { shown.append(s) }
        return shown
    }
    /// Die Runde, die vor der nächsten auf der Karte liegt.
    private var walkOnMap: Walk? { finished ?? shownWalk }

    private var stage: some View {
        MapStage(detent: $detent, fitsContent: !idle && selected == nil) { insets in
            // Auch unterwegs liegen die Orte auf der Karte: gehen, Hundezone, weitergehen ist eine Runde.
            WalkMap(track: idle ? (walkOnMap?.coordinates ?? []) : recorder.coordinates, here: recorder.here,
                    places: (idle && walkOnMap == nil && !showsRevier && !showsServices) || !idle ? Array(places.prefix(12)) : [], follows: !idle && selected == nil, fallback: lastSpot,
                    friends: account.friends.live, friendInfo: account.friends.list, onSelect: { selected = $0 },
                    selected: selected?.id ?? (showsServices ? adressen.selected?.id : nil),
                    focus: selected?.coordinate ?? (showsServices ? adressen.selected?.coordinate : nil), focusDistance: 1100,
                    fitsTrack: showsRevier ? "revier" : walkOnMap?.id, revier: showsRevier ? Revier(store.checkIns).spots : [],
                    services: servicesOnMap, sponsor: showsServices && adressen.showsSponsor ? adressen.sponsor?.entry : nil,
                    onSelectService: { adressen.selected = $0 })
                .safeAreaPadding(insets)
        } top: {
            nearCard
        } header: {
            if finished != nil {
                keepButtons
            } else if idle {
                VStack(spacing: 12) {
                    HeatBanner()
                    if recorder.runsOnWatch { watchWalk } else { startButton }
                    if !recorder.runsOnWatch, selected == nil { AlongPicker() }
                    if recorder.runsOnWatch, selected == nil { reachableSection }
                    reiterLeiste
                }
            } else {
                VStack(alignment: .leading, spacing: 18) {
                    LiveStats(compact: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .overlay(alignment: .topTrailing) { discardButton }
                    if recorder.isDenied {
                        LocationOffNote(text: String(localized: "Standort ist aus: Es zählt nur die Zeit."))
                    }
                    controls
                    MarkButtons()
                    if selected == nil { reachableSection }
                }
            }
        } content: {
            if let walk = finished {
                ScrollView { finishedContent(walk).padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 24) }
            } else if idle {
                panelContent
            } else if let p = selected {
                // Unterwegs: die Ortsseite unter der laufenden Runde, zurück geht es zur Runde.
                PlaceScreen(place: p, showsMap: false, onClose: { selected = nil }, onChange: update, parent: String(localized: "Runde"))
                    .id(p.id)
            }
        }
    }

    // MARK: Nach der Runde

    /// Die Runde ist beim Beenden schon gespeichert; hier geht es nur noch um die Notiz.
    private var keepButtons: some View {
        Button {
            closeFinished()
        } label: {
            Text("Fertig")
        }
        .buttonStyle(.confirm)
    }

    /// Schließt die Zusammenfassung und speichert die Notiz, falls eine dazugekommen ist. Geändert wird nur die Notiz
    /// an der Runde, wie sie jetzt im Speicher liegt: Inzwischen gelöscht (auch im Rudel), bleibt sie gelöscht, und
    /// was ein anderes Gerät seither geändert hat, bleibt.
    private func closeFinished() {
        // Die Notiz gehört zur Runde bei jedem Hund, der dabei war.
        if let finished {
            for s in dogs.dogs(of: finished) {
                if var current = s.walks.first(where: { $0.id == finished.id }), finished.notes != current.notes {
                    current.notes = finished.notes
                    s.save(current)
                }
            }
        }
        finished = nil
    }

    /// Mit mehreren Hunden: wer bei der eben beendeten Runde dabei war. Jeder Hund bekommt die Runde in sein Rudel –
    /// dieselbe Kennung, damit die Liste sie nur einmal zeigt. Einer bleibt immer.
    @ViewBuilder
    private func alongSection(_ walk: Walk) -> some View {
        if dogs.hasSeveral {
            let along = dogs.dogs(of: walk)
            VStack(alignment: .leading, spacing: 8) {
                Text("Wer war dabei?").font(.footnote.weight(.semibold)).foregroundStyle(Palette.ink2)
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(dogs.stores) { s in
                            let on = along.contains { $0 === s }
                            Button {
                                if !on { withAnimation(.snappy) { s.adopt(walk) } } else if along.count > 1 { removingDog = (walk, s) }
                            } label: {
                                Label(dogs.name(of: s), icon: on ? "haken" : "plus")
                            }
                            .buttonStyle(.level(on ? .secondary : .quiet, small: true))
                            .accessibilityAddTraits(on ? .isSelected : [])
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    private func finishedContent(_ walk: Walk) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Schöne Runde.")
                .font(.display(28)).foregroundStyle(Palette.ink)
            numbersLayout {
                WalkNumber(label: String(localized: "Strecke"), value: WalkText.km(walk.meters), unit: "km")
                WalkNumber(label: String(localized: "Zeit"), value: WalkText.clock(walk.seconds), unit: nil)
                WalkNumber(label: String(localized: "Tempo"), value: WalkText.pace(walk.pace), unit: "/km")
            }
            MarkSummary(walk: walk, store: diaryDog(of: walk), diary: !account.seesLess(diaryDog(of: walk)))
            TextField("Notiz, z. B. „Erstes Mal ohne Leine“", text: Binding(get: { finished?.notes ?? "" }, set: { finished?.notes = $0 }), axis: .vertical)
                .padding(14)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            alongSection(walk)
            Button(String(localized: "Runde löschen")) { deletingWalk = walk }
                .buttonStyle(.destructiveText)
                .font(.subheadline.weight(.semibold))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Wohin „Ins Tagebuch“ schreibt: der gewählte Hund, wenn er dabei war, sonst der erste, der dabei war.
    private func diaryDog(of walk: Walk) -> DogStore {
        let with = dogs.dogs(of: walk)
        return with.first { $0 === store } ?? with.first ?? store
    }

    /// Bringt eine Runde auf die Karte (nil: wieder weg) und lässt die Karte dabei sichtbar.
    private func show(_ walk: Walk?) {
        shownWalk = walk
        guard walk != nil else { return }
        selected = nil
        reiter = .runden
        makeMapVisible()
    }

    private func makeMapVisible() {
        if detent != .middle { withAnimation(.snappy) { detent = .middle } }
    }

    private func choose(_ r: GassiReiter) {
        withAnimation(.snappy) {
            reiter = r
            selected = nil
            adressen.selected = nil
            shownWalk = nil
            if detent == .peek { detent = .middle }
        }
    }

    /// Fünf Reiter nebeneinander, solange sie lesbar sind. Ab großer Schrift laufen sie seitlich weiter, bei den
    /// Barrierefreiheitsgrößen wird daraus ein Menü – „Adr… R… Fr…“ hilft niemandem.
    @ViewBuilder
    private var reiterLeiste: some View {
        if typeSize.isAccessibilitySize {
            Menu {
                Picker(String(localized: "Bereich"), selection: Binding(get: { reiter }, set: { choose($0) })) {
                    ForEach(GassiReiter.allCases) { r in Text(r.title).tag(r) }
                }
            } label: {
                HStack(spacing: 8) {
                    Text(reiter.title).font(.headline).foregroundStyle(Palette.accentText)
                    Spacer(minLength: 4)
                    LineIcon("chevron-rechts", size: 16).rotationEffect(.degrees(90)).foregroundStyle(Palette.ink2)
                }
                .padding(.horizontal, 18)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(Palette.surface, in: Capsule())
            }
            .accessibilityLabel(String(localized: "Bereich: \(reiter.title)"))
        } else if typeSize > .xLarge {
            ScrollView(.horizontal) {
                HStack(spacing: 2) {
                    ForEach(GassiReiter.allCases) { r in
                        ReiterButton(title: r.title, on: reiter == r) { choose(r) }
                            .fixedSize()
                            .padding(.horizontal, 6)
                    }
                }
                .padding(3)
            }
            .scrollIndicators(.hidden)
            .background(Palette.surface, in: Capsule())
        } else {
            ReiterLayout(spacing: 2) {
                ForEach(GassiReiter.allCases) { r in
                    ReiterButton(title: r.title, on: reiter == r) { choose(r) }
                }
            }
            .padding(3)
            .background(Palette.surface, in: Capsule())
        }
    }

    @ViewBuilder
    private var panelContent: some View {
        if let p = selected {
            PlaceScreen(place: p, showsMap: false, onClose: { selected = nil }, onChange: update, parent: String(localized: "Wohin heute?"))
                .id(p.id)
        } else if reiter == .adressen, let s = adressen.selected {
            ServiceScreen(service: s, sponsor: adressen.isSponsor(s) ? adressen.sponsor : nil) { adressen.selected = nil }
                .id(s.id)
        } else {
            ScrollView {
                Group {
                    switch reiter {
                    case .wohin: wohinList
                    case .adressen: ServicesPanel(list: adressen)
                    case .runden: rundenList
                    case .freunde: friendsSection
                    case .revier: RevierPanel()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 24)
                // iPad hochkant: Name und Entfernung nicht an entgegengesetzten Rändern.
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
        }
    }

    /// Wo die letzte Runde begann.
    private var lastSpot: CLLocationCoordinate2D? {
        store.walks.max { $0.start < $1.start }?.coordinates.first
    }

    private var wohinList: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Wohin heute?")
                .font(.display(22, weight: .semibold))
                .foregroundStyle(Palette.ink)
                .padding(.bottom, 6)

            if let here = recorder.here {
                if places.isEmpty {
                    Text(loadingPlaces ? String(localized: "Ziele werden gesucht …") : String(localized: "In der Nähe ist nichts verzeichnet."))
                        .font(.subheadline).foregroundStyle(Palette.ink2).padding(.vertical, 12)
                }
                ForEach(places.prefix(12)) { p in
                    Button { selected = p } label: { placeRow(p, here: here) }
                        .buttonStyle(.plain)
                    if p.id != places.prefix(12).last?.id { Divider().overlay(Palette.line).padding(.leading, 46) }
                }
                Button {
                    guard signedIn else { afterAccount = { addingPlace = true }; needsAccount = true; return }
                    addingPlace = true
                } label: {
                    Label("Ort fehlt? Eintragen", icon: "plus")
                }
                .buttonStyle(.textLink)
                .padding(.top, 6)
            } else if recorder.isDenied {
                LocationOffNote().padding(.vertical, 8)
            } else if recorder.isAuthorized {
                // Freigegeben, aber noch kein Standort: suchen statt „freigeben“ anzubieten.
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Standort wird gesucht …").font(.subheadline).foregroundStyle(Palette.ink2)
                }
                .padding(.vertical, 12)
            } else {
                Button("Standort freigeben", icon: "ort") { recorder.locateOnce() }
                    .buttonStyle(.level(.secondary))
                    .padding(.vertical, 8)
            }

            if store.profile.tracker { findMy.padding(.top, 18) }
            if isScout {
                Button { showsChecks = true } label: {
                    Label("Meine Prüfungen", icon: "pruefung")
                }
                .buttonStyle(.textLink)
                .padding(.top, 8)
            }
            AsphaltSection().padding(.top, 28)
        }
    }

    @ViewBuilder
    private var rundenList: some View {
        if let walk = shownWalk {
            walkDetail(walk).swipeBack { show(nil) }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                WeekLeash(walks: dogs.walks)
                Button { addsManual = true } label: {
                    Label("Runde nachtragen", icon: "plus")
                }
                .buttonStyle(.textLink)
                .padding(.top, 8)
                let all = dogs.walks.sorted { $0.start > $1.start }
                if all.isEmpty {
                    Text("Noch keine Runden. Eure erste erscheint hier, sobald ihr unterwegs wart.")
                        .font(.subheadline).foregroundStyle(Palette.ink2).padding(.top, 24)
                } else {
                    Text("Letzte Runden")
                        .font(.display(20, weight: .semibold)).foregroundStyle(Palette.ink)
                        .padding(.top, 24).padding(.bottom, 4)
                    LazyVStack(spacing: 0) {
                        ForEach(all) { w in
                            Button { show(w) } label: {
                                let with = dogs.dogs(of: w)
                                let home = with.first ?? store
                                WalkRow(walk: w, by: account.name(of: home.changer(of: w), in: home), walker: account.author(of: w, in: home, includeMe: true),
                                        dogs: dogs.hasSeveral ? with.map(dogs.name(of:)).joined(separator: ", ") : nil)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            if w.id != all.last?.id { Divider().overlay(Palette.line).padding(.leading, 54) }
                        }
                    }
                }
            }
        }
    }

    /// Die angetippte Runde: Ihre Strecke liegt schon auf der Karte, hier stehen die Zahlen.
    private func walkDetail(_ walk: Walk) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Breadcrumb(parent: String(localized: "Runden"), current: walk.startDate.formatted(date: .abbreviated, time: .omitted)) { show(nil) }
            Text(walk.startDate.formatted(date: .long, time: .shortened) + (walk.manual ? String(localized: ", nachgetragen") : ""))
                .font(.body.weight(.semibold)).foregroundStyle(Palette.ink)
            if dogs.hasSeveral {
                Text(dogs.dogs(of: walk).map(dogs.name(of:)).joined(separator: ", "))
                    .font(.subheadline).foregroundStyle(Palette.ink2)
            }
            numbersLayout {
                WalkNumber(label: String(localized: "Strecke"), value: WalkText.km(walk.meters), unit: "km")
                WalkNumber(label: String(localized: "Zeit"), value: WalkText.clock(walk.seconds), unit: nil)
                WalkNumber(label: String(localized: "Tempo"), value: WalkText.pace(walk.pace), unit: "/km")
            }
            MarkSummary(walk: walk, store: diaryDog(of: walk), diary: !account.seesLess(diaryDog(of: walk)))
            if !walk.notes.isEmpty {
                Text(walk.notes).font(.body).foregroundStyle(Palette.ink2)
            }
            // Vergessen zu beenden, Testlauf: Zeit und Notiz lassen sich nachträglich richten, die ganze Runde löschen.
            HStack(spacing: 12) {
                Button { editingWalk = walk } label: { Label("Bearbeiten", icon: "stift") }
                    .buttonStyle(.level(.secondary))
                Button(String(localized: "Löschen")) { deletingWalk = walk }
                    .buttonStyle(DestructiveButtonStyle(compact: true))
            }
            .padding(.top, 4)
        }
    }

    // MARK: Revier

    /// Läuft gerade eine Runde – hier oder auf der Watch?
    private var walking: Bool { recorder.phase != .idle || recorder.runsOnWatch }

    /// Orte, an denen man jetzt einchecken kann (höchstens 300 m), die nächsten zuerst.
    private var reachable: [Place] {
        guard let here = recorder.here else { return [] }
        return Array(places.filter { CheckIns.inReach($0, from: here) }.prefix(3))
    }

    /// Unterwegs unter den Buttons: hier einchecken, ohne die Runde zu unterbrechen.
    @ViewBuilder
    private var reachableSection: some View {
        let list = reachable
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Hier in der Nähe").font(.footnote.weight(.semibold)).foregroundStyle(Palette.ink2)
                ForEach(list) { p in
                    HStack(spacing: 10) {
                        Button { selected = p } label: {
                            HStack(spacing: 10) {
                                LineIcon(p.isDogZone ? "hund" : "park", size: 20).foregroundStyle(Palette.accent)
                                    .frame(width: 34, height: 34).background(Palette.soft, in: Circle())
                                Text(p.name).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.ink)
                                    .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if let recent = CheckIns.recent(p, in: store.checkIns) {
                            Label(recent.date.formatted(date: .omitted, time: .shortened), icon: "haken")
                                .font(.subheadline.weight(.semibold)).foregroundStyle(Palette.accentText)
                                .accessibilityLabel(String(localized: "Eingecheckt um \(recent.date.formatted(date: .omitted, time: .shortened))"))
                        } else {
                            Button { CheckIns.perform(p, store: store, account: account) } label: {
                                Label("Einchecken", icon: "pin")
                            }
                            .buttonStyle(.level(.secondary, small: true))
                            .sensoryFeedback(.success, trigger: store.checkIns.count)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Unterwegs an einem Ort (höchstens 80 m): einchecken oder später.
    private var nearPlace: Place? {
        guard walking, selected == nil, let here = recorder.here else { return nil }
        return places.first { p in
            Track.distance(here, p.coordinate) <= CheckIns.promptDistance && !dismissedNear.contains(p.id) && CheckIns.recent(p, in: store.checkIns) == nil
        }
    }

    @ViewBuilder
    private var nearCard: some View {
        if let p = nearPlace {
            let n = CheckIns.visits(to: p, in: store.checkIns).count
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    LineIcon(p.isDogZone ? "hund" : "park", size: 24).foregroundStyle(Palette.accent)
                        .frame(width: 42, height: 42).background(Palette.soft, in: Circle())
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Du bist bei \(p.name)").font(.display(18, weight: .semibold)).foregroundStyle(Palette.ink)
                        Text(n == 0 ? String(localized: "Zum ersten Mal hier") : String(localized: "\(store.profile.name.isEmpty ? "Dein Hund" : store.profile.name) war \(n)-mal hier"))
                            .font(.subheadline).foregroundStyle(Palette.ink2)
                    }
                }
                ViewThatFits(in: .horizontal) {
                    HStack { nearButtons(p) }
                    VStack { nearButtons(p) }
                }
            }
            .padding(16)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .shadow(color: .black.opacity(0.12), radius: 18, y: 8)
            .padding(.horizontal, 12)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    @ViewBuilder
    private func nearButtons(_ p: Place) -> some View {
        // Etwas kleiner als sonst: Die Karte liegt über der Karte und soll das Blatt nicht verdecken.
        Button { CheckIns.perform(p, store: store, account: account) } label: {
            Label("Einchecken", icon: "pin").frame(maxWidth: .infinity)
        }
        .buttonStyle(.level(.confirm, small: true))
        Button { dismissedNear.insert(p.id) } label: { Text("Später").frame(maxWidth: .infinity) }
            .buttonStyle(.level(.quiet, small: true))
    }

    // MARK: Hundefreunde

    private var signedIn: Bool { if case .signedIn = account.state { true } else { false } }

    private var friendsSection: some View {
        let friends = account.friends
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Hundefreunde").font(.display(20, weight: .semibold)).foregroundStyle(Palette.ink)
                Spacer()
                // Freundschaften schließen und beenden nur Besitzer:innen; Hundesitter:innen sehen die Freunde nur.
                if !account.isOwner(of: store) {
                    EmptyView()
                } else if let friendInvite {
                    // Mit persönlichem Bild (Hund und Name): Die Vorschau vom Server kennt den Hund nicht.
                    Button {
                        InviteShare.present(friendInvite, kind: .freund, name: store.profile.name, photo: store.avatarImage(Avatar.dog),
                                            subject: String(localized: "Werden unsere Hunde Freunde?"),
                                            message: String(localized: "Mit diesem Link sehen sich unsere Hunde in ThisDog auf der Karte, solange wir Gassi gehen."))
                    } label: {
                        Label("Link teilen", icon: "teilen")
                    }
                    .buttonStyle(.textLink)
                } else {
                    Button {
                        guard signedIn else { afterAccount = { inviteFriend() }; needsAccount = true; return }
                        inviteFriend()
                    } label: {
                        Label("Einladen", icon: "plus")
                    }
                    .buttonStyle(.textLink)
                    .disabled(invitingFriend)
                }
            }
            if account.isOwner(of: store) {
                Button {
                    showsNearby = true
                } label: {
                    Label("Hund in der Nähe", icon: "funk")
                }
                .buttonStyle(.secondary)
            }
            if let m = friends.message { Text(m).font(.subheadline).foregroundStyle(Palette.danger) }
            if friends.list.isEmpty {
                Text(account.isOwner(of: store)
                     ? String(localized: "Befreundete Hunde seht ihr auf der Karte, solange ihr beide gerade Gassi geht – erst ab etwa 200 m vom Startpunkt, damit niemand sieht, wo ihr wohnt. Geht einer in eurer Nähe los, sagt ThisDog Bescheid.")
                     : String(localized: "Hundefreunde legen die Besitzer:innen an. Befreundete Hunde seht ihr dann auf der Karte, solange ihr beide Gassi geht."))
                    .font(.subheadline).foregroundStyle(Palette.ink2)
            }
            ForEach(friends.list) { f in
                let spot = friends.live.first { $0.pack == f.pack }
                HStack(spacing: 12) {
                    AvatarView(image: f.photo, name: f.name, size: 40, isDog: f.photo == nil)
                        .overlay(alignment: .bottomTrailing) {
                            if spot != nil {
                                Circle().fill(Palette.verdict(.ok)).frame(width: 12, height: 12)
                                    .overlay(Circle().strokeBorder(Palette.paper, lineWidth: 2))
                            }
                        }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(f.name).font(.body.weight(.semibold)).foregroundStyle(Palette.ink)
                        Text(friendLine(spot)).font(.subheadline).foregroundStyle(Palette.ink2)
                    }
                    Spacer()
                }
                .padding(.vertical, 6)
                .contextMenu {
                    if account.isOwner(of: store) {
                        Button("Freundschaft beenden", menuIcon: "person-minus", role: .destructive) { endingFriend = f }
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func inviteFriend() {
        invitingFriend = true
        Task {
            friendInvite = try? await account.friends.invite()
            invitingFriend = false
        }
    }

    private func friendLine(_ spot: Friends.Spot?) -> String {
        guard let spot else { return String(localized: "Gerade nicht unterwegs") }
        guard let here = recorder.here else { return String(localized: "Gerade unterwegs") }
        return String(localized: "Gerade unterwegs, \(WalkText.distance(Track.distance(here, spot.coordinate))) entfernt")
    }

    /// Apple lässt keine App den Standort eines AirTags lesen; der Weg führt in „Wo ist?“.
    private var findMy: some View {
        Button {
            if let url = URL(string: "findmy://items") { UIApplication.shared.open(url) }
        } label: {
            Label("\(store.profile.name.isEmpty ? "Hund" : store.profile.name) in „Wo ist?“ suchen", icon: "orten")
        }
        .buttonStyle(.level(.secondary))
    }

    /// Zahlen nebeneinander; bei den größten Schriften untereinander, sonst würden sie zu „38:…“.
    private var numbersLayout: AnyLayout {
        typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(alignment: .top, spacing: 20))
    }

    private func placeRow(_ p: Place, here: CLLocationCoordinate2D) -> some View {
        let round = p.roundTrip(from: here)
        let big = typeSize.isAccessibilitySize
        return (big ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 12))) {
            if !big {
                LineIcon(p.isDogZone ? "hund" : "park", size: 20)
                    .foregroundStyle(Palette.accent)
                    .frame(width: 34, height: 34)
                    .background(Palette.soft, in: Circle())
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(p.name).font(.body.weight(.semibold)).foregroundStyle(Palette.ink).lineLimit(big ? nil : 2)
                Text(placeLine(p, round: round))
                    .font(.subheadline).foregroundStyle(Palette.ink2).lineLimit(big ? nil : 2)
            }
            if !big { Spacer(minLength: 8) }
            Text(WalkText.distance(Track.distance(here, p.coordinate)))
                .font(.display(17, weight: .semibold, relativeTo: .body)).foregroundStyle(Palette.ink)
        }
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }

    /// „Hundezone, eingezäunt, Wasser“ – was man vor dem Losgehen wissen will; sonst die geschätzte Runde.
    private func placeLine(_ p: Place, round: Double) -> String {
        let good = [PlaceFeature.fenced, .water, .shade].filter { if case .yes = p.verdict($0) { true } else { false } }
        if !good.isEmpty {
            let words = good.map { $0 == .fenced ? String(localized: "eingezäunt") : $0 == .water ? String(localized: "Wasser") : String(localized: "Schatten") }
            return ([p.label] + words).joined(separator: ", ")
        }
        // Namenlose Hundezonen heißen schon „Hundezone“ – dann nicht zweimal.
        return (p.name == p.label ? String(localized: "Runde etwa \(WalkText.distance(round)), \(Place.minutes(for: round)) Min.") : String(localized: "\(p.label), Runde etwa \(WalkText.distance(round)), \(Place.minutes(for: round)) Min."))
    }

    /// Eine neue Bewertung in der Liste nachziehen.
    private func update(_ p: Place) {
        if let i = places.firstIndex(where: { $0.id == p.id }) { places[i] = p }
        if selected?.id == p.id { selected = p }
    }

    private var startButton: some View {
        Button {
            if recorder.isDenied { asksLocation = true } else { recorder.start() }
        } label: {
            Text("Runde starten")
        }
        .buttonStyle(.accent)
        .sensoryFeedback(.start, trigger: recorder.phase == .recording)
    }

    /// Die Runde läuft auf der Watch: Stand von dort, und steuern lässt sie sich auch hier.
    @ViewBuilder
    private var watchWalk: some View {
        VStack(alignment: .leading, spacing: 18) {
            // Ältere Fassungen der Watch-App schicken keine Strecke und Zeit.
            if recorder.onWatch?.banked != nil {
                LiveStats(compact: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .topTrailing) { discardButton }
            } else {
                HStack {
                    Text("Die Runde läuft auf deiner Watch.").font(.headline).foregroundStyle(Palette.ink)
                    Spacer(minLength: 8)
                    discardButton
                }
            }
            controls
        }
    }

    private var discardButton: some View {
        // Als eigenes Menü abgesetzt und mit Rückfrage: Abbrechen ist die Ausnahme.
        Button { confirmsDiscard = true } label: { LineIcon("kreuz", size: 18) }
            .buttonStyle(.symbol)
            .accessibilityLabel(String(localized: "Runde abbrechen"))
            .offset(y: -10)
    }

    private func loadPlaces() async {
        guard let here = recorder.here else { return }
        loadingPlaces = true
        placesCenter = here
        places = await PlaceFinder.near(here)
        loadingPlaces = false
        #if DEBUG
        // Für Bildschirmfotos (`-orte`): die nächste Hundezone mit Bewertungen; `-ortseite` öffnet sie.
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-orte"), let i = places.firstIndex(where: \.isDogZone) {
            places[i].votes = ["off_leash": [9, 0], "fenced": [7, 1], "water": [8, 1], "clean": [5, 4], "grass": [3, 4], "shade": [6, 3], "bench": [9, 0], "bags": [8, 1], "split": [7, 0]]
            places[i].voters = 9
            places[i].sizes = [6, 5, 2]
            places[i].checkedAt = Date().addingTimeInterval(-4 * 86400).timeIntervalSince1970
            if args.contains("-ortseite") { selected = places[i] }
        }
        #endif
    }

    // MARK: Unterwegs

    /// Pause, Weiter und Abschließen – für die Runde hier oder die auf der Watch.
    private var controls: some View {
        HStack(spacing: 12) {
            Button {
                if recorder.followsWatch {
                    recorder.control(recorder.shownPaused ? .resume : .pause)
                } else {
                    recorder.phase == .paused ? recorder.resume() : recorder.pause()
                }
            } label: {
                Text(recorder.shownPaused ? String(localized: "Weiter") : String(localized: "Pause"))
            }
            .buttonStyle(.secondary)
            Button {
                // Die Runde der Watch schließt die Watch ab und schickt sie her; bei welchen Hunden sie landet,
                // entscheidet wie immer „Wer kommt mit?“.
                if recorder.followsWatch { recorder.control(.finish); return }
                // Abschließen heißt Behalten: Wer die Runde nicht will, bricht sie ab.
                if let walk = recorder.finish() {
                    // Bei jedem Hund, der mitkam, dieselbe Runde; „Wer war dabei?“ lässt es danach noch ändern.
                    let along = dogs.hasSeveral ? AlongPicker.chosen(dogs, saved: alongSaved) : [store]
                    for s in along { s.save(walk) }
                    finished = walk
                    detent = .middle
                }
            } label: {
                Text("Abschließen")
            }
            .buttonStyle(.confirm)
        }
        .sensoryFeedback(.selection, trigger: recorder.shownPaused)
        .confirmationDialog("Runde abbrechen?", isPresented: $confirmsDiscard, titleVisibility: .visible) {
            Button("Runde verwerfen", role: .destructive) {
                if recorder.followsWatch { recorder.control(.discard) } else { recorder.discard() }
            }
            Button("Weiterlaufen", role: .cancel) {}
        } message: {
            Text("Die Runde wird nicht gespeichert.")
        }
    }
}

private struct WalkNumber: View {
    let label: String
    let value: String
    let unit: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.footnote.weight(.semibold)).foregroundStyle(Palette.ink2)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(.display(36, weight: .bold, width: 75)).monospacedDigit().foregroundStyle(Palette.ink)
                    .lineLimit(1).minimumScaleFactor(0.6)
                if let unit { Text(unit).font(.display(16, weight: .medium)).foregroundStyle(Palette.ink2).fixedSize() }
            }
        }
    }
}

/// Fünf Reiter passen auf schmale Telefone nur, wenn jeder so breit ist wie sein Titel: Gleich breite Fächer
/// ließen „Adressen“ schrumpfen, während „Wohin“ Luft hat. Was übrig ist, bekommt jeder zu gleichen Teilen.
private struct ReiterLayout: Layout {
    var spacing: CGFloat = 0

    private func ideals(_ subviews: Subviews) -> [CGFloat] {
        subviews.map { $0.sizeThatFits(.unspecified).width }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let gaps = spacing * CGFloat(max(0, subviews.count - 1))
        let height = subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0
        return CGSize(width: proposal.width ?? ideals(subviews).reduce(gaps, +), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let ideal = ideals(subviews)
        let room = bounds.width - spacing * CGFloat(max(0, subviews.count - 1))
        let total = ideal.reduce(0, +)
        // Zu eng: alle im gleichen Verhältnis kleiner (der Titel schrumpft dann selbst, siehe `ReiterButton`).
        let widths = total > room ? ideal.map { $0 * room / total }
                                  : ideal.map { $0 + (room - total) / CGFloat(max(1, subviews.count)) }
        var x = bounds.minX
        for (v, w) in zip(subviews, widths) {
            v.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(width: w, height: bounds.height))
            x += w + spacing
        }
    }
}

/// Die Reiter im Panel über der Karte.
enum GassiReiter: String, CaseIterable, Identifiable {
    case wohin, adressen, runden, freunde, revier
    var id: String { rawValue }

    var title: String {
        switch self {
        case .wohin: String(localized: "Wohin")
        case .adressen: String(localized: "Adressen")
        case .runden: String(localized: "Runden")
        case .freunde: String(localized: "Freunde")
        case .revier: String(localized: "Revier")
        }
    }
}

/// Ohne Konto: kurz sagen, was passiert, statt kommentarlos den Rudel-Bildschirm zu öffnen. ThisDog legt dafür ein
/// Konto ohne E-Mail an (wie beim Einladen) und macht dann weiter, wo man war.
struct AccountNeeded: ViewModifier {
    @Environment(Account.self) private var account
    @Binding var isPresented: Bool
    let then: () -> Void
    @State private var failed = false

    func body(content: Content) -> some View {
        content
            .alert(String(localized: "Dafür braucht ThisDog ein Konto"), isPresented: $isPresented) {
                Button(String(localized: "Weiter")) {
                    Task {
                        do { try await account.ensureAccount(); then() } catch { failed = true }
                    }
                }
                Button(String(localized: "Abbrechen"), role: .cancel) {}
            } message: {
                Text("ThisDog legt dafür ein Konto ohne E-Mail an. Es dauert nur einen Moment, eine Adresse kannst du später hinzufügen.")
            }
            .alert(String(localized: "Das hat nicht geklappt"), isPresented: $failed) {
                Button(String(localized: "OK"), role: .cancel) {}
            } message: {
                Text("Prüf die Verbindung und versuch es noch einmal.")
            }
    }
}

extension View {
    func accountNeeded(_ isPresented: Binding<Bool>, then: @escaping () -> Void) -> some View {
        modifier(AccountNeeded(isPresented: isPresented, then: then))
    }
}

/// Der Standort ist abgelehnt: sagen, was das heißt, und den Weg in die Einstellungen zeigen.
struct LocationOffNote: View {
    var text = String(localized: "Standort ist aus. Erlaube ihn in den Einstellungen, dann siehst du Ziele in der Nähe.")

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text).font(.subheadline).foregroundStyle(Palette.ink2)
                .fixedSize(horizontal: false, vertical: true)
            Button(String(localized: "Einstellungen öffnen")) { AppSettings.open() }
                .buttonStyle(.textLink)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Runde ohne Standort: Was passiert, wenn man trotzdem startet (nur die Zeit zählt).
struct LocationStartGate: ViewModifier {
    @Environment(WalkRecorder.self) private var recorder
    @Binding var isPresented: Bool
    let start: () -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog(String(localized: "Standort ist aus"), isPresented: $isPresented, titleVisibility: .visible) {
            Button(String(localized: "Einstellungen öffnen")) { AppSettings.open() }
            Button(String(localized: "Nur die Zeit aufzeichnen")) { start() }
            Button(String(localized: "Abbrechen"), role: .cancel) {}
        } message: {
            Text("Ohne Standort zählt nur die Zeit – keine Strecke, keine Karte, keine Orte in der Nähe.")
        }
    }
}

extension View {
    /// Vor „Runde starten“: Ist der Standort abgelehnt, erst fragen (`recorder.isDenied`).
    func locationStartGate(_ isPresented: Binding<Bool>, start: @escaping () -> Void) -> some View {
        modifier(LocationStartGate(isPresented: isPresented, start: start))
    }
}
