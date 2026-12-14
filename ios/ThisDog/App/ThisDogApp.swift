import CoreLocation
import SwiftUI
import UserNotifications

/// Dienste des Systems, die auf jede Änderung an den Terminen folgen.
@MainActor
@Observable
final class Services {
    @ObservationIgnored let reminders = Reminders()
    @ObservationIgnored let calendar = SystemCalendar()
    /// Für die Namen derer, die einen Termin übernehmen.
    @ObservationIgnored weak var account: Account?

    /// Erinnerungen und Systemkalender für alle Hunde; mit mehreren steht der Hund vor dem Titel.
    func apply(_ dogs: Dogs) {
        let events = dogs.eventsForSystem
        let takers = dogs.takersForSystem { [account] s, who in account?.name(of: who, in: s) }
        reminders.schedule(events, extra: dogs.dogEntriesForSystem, doneable: dogs.markableDueIDs, doses: dogs.doses(), takers: takers)
        calendar.sync(events)
    }
}

@main
struct ThisDogApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var dogs: Dogs
    @State private var services: Services
    @State private var account: Account
    @State private var recorder: WalkRecorder
    @State private var watch: WatchBridge
    @State private var heat: HeatService
    @Environment(\.scenePhase) private var phase

    init() {
        let dogs = Dogs()
        _dogs = State(initialValue: dogs)
        let account = Account(dogs: dogs), services = Services()
        _account = State(initialValue: account)
        _services = State(initialValue: services)
        services.account = account
        // Die Verbindung zur Watch gleich beim Start: Weckt die Watch die App im Hintergrund, entsteht keine
        // Oberfläche, und ohne sie kämen Stand und fertige Runden sonst nicht an.
        let recorder = WalkRecorder(), heat = HeatService(), watch = WatchBridge()
        _recorder = State(initialValue: recorder)
        _heat = State(initialValue: heat)
        _watch = State(initialValue: watch)
        watch.connect(dogs: dogs, account: account, recorder: recorder, heat: heat)
        // Auch hier, nicht erst mit der Oberfläche: Startet iOS die App nur im Hintergrund („Erledigt“ in einer
        // Mitteilung, stille Mitteilung des Rudels), gäbe es sonst keinen Speicher, und der Tipp ginge verloren.
        dogs.onEventsChanged = { [services, dogs, watch] in services.apply(dogs); watch.refresh() }
        dogs.onLocalChange = { [account, watch] _ in account.scheduleSync(); watch.refresh() }
        delegate.account = account
        delegate.dogs = dogs
    }

    var body: some Scene {
        WindowGroup {
            // Der gewählte Hund ist „der Hund“ der Bildschirme; Kalender und Runden lesen alle aus `Dogs`.
            StartView()
                .environment(dogs.active)
                .environment(dogs)
                .environment(services)
                .environment(account)
                .environment(recorder)
                .environment(heat)
                .task {
                    #if DEBUG
                    if ProcessInfo.processInfo.arguments.contains("-beispiel") { dogs.active.seedExamples() }
                    if ProcessInfo.processInfo.arguments.contains("-zweihunde") {
                        dogs.seedSecondDog()
                        let a = ProcessInfo.processInfo.arguments
                        let photo = a.firstIndex(of: "-berichtfoto").flatMap { $0 + 1 < a.count ? try? Data(contentsOf: URL(fileURLWithPath: a[$0 + 1])) : nil }
                        account.demoTwoDogs(reportPhoto: photo)
                    }
                    if ProcessInfo.processInfo.arguments.contains("-revier") { dogs.active.seedCheckIns() }
                    if ProcessInfo.processInfo.arguments.contains("-rudel") { account.presentsPack = true }
                    if ProcessInfo.processInfo.arguments.contains("-runde"), recorder.phase == .idle { recorder.start() }
                    if ProcessInfo.processInfo.arguments.contains("-watchrunde") {
                        recorder.watchWalk(running: true, status: .init(phase: .recording, meters: 1840, banked: 1421, runningSince: Date(),
                                                                        startedAt: Date().addingTimeInterval(-1500)))
                    }
                    let args = ProcessInfo.processInfo.arguments
                    if let i = args.firstIndex(of: "-rudeldemo") {
                        let photo = i + 1 < args.count ? try? Data(contentsOf: URL(fileURLWithPath: args[i + 1])) : nil
                        account.demoPack(annaPhoto: photo)
                    }
                    if args.contains("-mitteilungen") { await PushRegistration.askPermission() }
                    // `-rudelbild <Pfad>`: Für die Prüfung der Mitteilungen – „Anna“ (Konto 2) mit Bild im Verzeichnis der Erweiterung.
                    if let i = args.firstIndex(of: "-rudelbild"), i + 1 < args.count {
                        PackDirectory.save(people: [.init(id: 2, name: "Anna")], images: [2: (try? Data(contentsOf: URL(fileURLWithPath: args[i + 1]))) ?? Data()])
                    }
                    if args.contains("-freunde") { account.friends.seedDemo(near: CLLocationCoordinate2D(latitude: 48.2236, longitude: 16.3760)) }
                    // `-hundefoto <Pfad>`: ein Foto vom Mac als Bild des Hundes (der Simulator liest das Dateisystem des Macs).
                    if let i = args.firstIndex(of: "-hundefoto"), i + 1 < args.count, let data = try? Data(contentsOf: URL(fileURLWithPath: args[i + 1])) {
                        dogs.active.setAvatar(Avatar.dog, photo: data)
                    }
                    #endif
                    recorder.onPoint = { [account] here, started in account.friends.walked(to: here, startedAt: started) }
                    recorder.onHere = { [heat, watch] here in
                        LastPlace.save(here)
                        Task { if await heat.refresh(at: here) { watch.refresh() } }
                    }
                    if let spot = LastPlace.load() { Task { if await heat.refresh(at: spot) { watch.refresh() } } }
                    recorder.onEnd = { [account] in account.friends.walkEnded() }
                    watch.refresh()
                    services.apply(dogs)
                    #if DEBUG
                    let demo = ProcessInfo.processInfo.arguments.contains("-rudeldemo") || ProcessInfo.processInfo.arguments.contains("-zweihunde")
                    #else
                    let demo = false
                    #endif
                    if !demo { await account.refresh() }
                    await dogs.refreshContent()
                }
                .onOpenURL { url in account.open(url) }
                .onChange(of: phase) { _, p in
                    if p == .active {
                        // Der Standort von vorhin stimmt nach dem Zurückkommen oft nicht mehr; während einer Runde kommt er ohnehin laufend.
                        if recorder.isAuthorized, recorder.phase == .idle { recorder.locateOnce() }
                        watch.becameActive()
                        Task { await account.sync(); await dogs.refreshContent() }
                    }
                }
        }
    }
}

/// Mitteilungen: die Kennung des Geräts an den Server, Wecken, wenn sich im Rudel etwas ändert, und wohin das Antippen führt.
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    @MainActor var account: Account? {
        didSet { if let waiting, let account { account.target = waiting; self.waiting = nil } }
    }
    @MainActor var dogs: Dogs?
    /// Ein Ziel, das ankam, bevor es das Konto gab – es wird nachgereicht.
    @MainActor private var waiting: NoticeTarget?

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        Reminders.registerCategories()
        return true
    }

    /// Antippen einer Mitteilung, oder „Gegeben“/„Erledigt“ an einer Erinnerung (auf dem iPhone oder der Watch).
    ///
    /// Bewusst die Fassung mit Completion-Handler, der auf dem Hauptthread gerufen wird: Mit der `async`-Fassung rief
    /// Swift ihn aus einem Thread des Pools, und UIKit brach beim Antippen mit einer Assertion ab
    /// (`-[UIApplication _performBlockAfterCATransactionCommitSynchronizes:]`, „Call must be made on main thread“) –
    /// der Absturz beim Öffnen aus einer Mitteilung (Build 22).
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let content = response.notification.request.content
        let info = content.userInfo
        let action = response.actionIdentifier
        // Alles, was gebraucht wird, hier herauslesen: `userInfo` darf nicht über die Grenze zum Hauptthread.
        let target = action == UNNotificationDefaultActionIdentifier ? NoticeTarget.from(info, body: content.body) : nil
        let dose: (dog: String, med: String, slot: String, day: Day)? = {
            guard action == Reminders.givenAction, let dog = info[Reminders.doseKeys.dog] as? String,
                  let med = info[Reminders.doseKeys.med] as? String, let slot = info[Reminders.doseKeys.slot] as? String,
                  let day = (info[Reminders.doseKeys.day] as? String).flatMap(Day.init(iso:)) else { return nil }
            return (dog, med, slot, day)
        }()
        let due = action == Reminders.doneAction ? info[Reminders.dueKey] as? String : nil
        // Apples Schnittstelle stammt aus der Zeit vor Swift Concurrency; der Handler wird genau einmal gerufen.
        nonisolated(unsafe) let done = completionHandler
        Task { @MainActor in
            if let target {
                self.open(target)
            } else if let dose {
                // „Gegeben“: die Gabe beim Hund des Medikaments abhaken.
                self.dogs?.give(dog: dose.dog, med: dose.med, slot: dose.slot, day: dose.day)
                await self.syncInBackground()
            } else if let due {
                _ = self.dogs?.markDone(due)
                await self.syncInBackground()
            }
            done()
        }
    }

    /// Gibt das Ziel an die Oberfläche weiter; steht sie noch nicht (Start über die Mitteilung), nimmt sie es beim Erscheinen auf.
    @MainActor func open(_ target: NoticeTarget) {
        if let account { account.target = target } else { waiting = target }
    }

    /// Nach „Gegeben“/„Erledigt“ aus der Mitteilung sofort abgleichen, mit Zeitfenster im Hintergrund – sonst beendet
    /// iOS die App vor dem verzögerten Abgleich, und das Rudel erfährt erst beim nächsten Öffnen davon.
    @MainActor private func syncInBackground() async {
        let task = UIApplication.shared.beginBackgroundTask(withName: "Abgleich nach Mitteilung")
        await account?.syncNow()
        UIApplication.shared.endBackgroundTask(task)
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        Task { await PushRegistration.send(token: token) }
    }

    /// Stilles Wecken vom Server: den neuen Stand des Rudels holen. Auch hier der Completion-Handler auf dem Hauptthread
    /// statt der `async`-Fassung (siehe oben).
    nonisolated func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                                 fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        nonisolated(unsafe) let info = userInfo
        nonisolated(unsafe) let done = completionHandler
        Task { @MainActor in
            // Ein Freund ist losgegangen: Dieses Gerät entscheidet selbst, ob er nah genug ist.
            if info["friend"] != nil {
                await self.account?.friends.handleWake(info)
            } else {
                await self.account?.sync()
            }
            done(.newData)
        }
    }

    /// Ist die App offen, zeigt nicht iOS die Mitteilung, sondern die App selbst (oben eine kurze Meldung).
    /// Kommt sie aus dem Rudel, wird gleich abgeglichen – die Änderung steht dann schon da.
    /// Liegt ein Blatt offen (etwa ein Editor), läge die Meldung der App darunter: Dann zeigt iOS das Banner.
    /// Liegt über der App ein Blatt?
    private static var sheetIsOpen: Bool {
        UIApplication.shared.connectedScenes.contains { scene in
            (scene as? UIWindowScene)?.windows.contains { $0.isKeyWindow && $0.rootViewController?.presentedViewController != nil } ?? false
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        let content = notification.request.content
        let fromPack = content.userInfo["pack"] != nil
        let by = (content.userInfo["by"] as? NSNumber)?.intValue
        let title = content.title, body = content.body
        let target = NoticeTarget.from(content.userInfo, body: body)
        let covered = Thread.isMainThread && MainActor.assumeIsolated { Self.sheetIsOpen }
        done(covered ? [.banner, .list, .sound] : [])
        Task { @MainActor in
            guard let account = self.account else { return }
            if !covered, !title.isEmpty || !body.isEmpty {
                withAnimation(.spring(duration: 0.45, bounce: 0.25)) {
                    // Mit Bild nur, wenn eine Person etwas geändert hat; „vermisst“ und Notfallpass kommen ohne `by`.
                    account.notice = Notice(title: title, body: body, fromPack: fromPack && by != nil, by: by, target: target)
                }
            }
            if fromPack { await account.sync() }
        }
    }
}

/// Zuerst das Kennenlernen, danach die App. Wer schon einen Hund eingetragen hat, sieht es nicht mehr.
struct StartView: View {
    @Environment(DogStore.self) private var store
    @AppStorage("onboardingDone") private var done = false
    /// Einmal beim Start entschieden: Die Antwort darf sich nicht ändern, während jemand seinen Hund einträgt.
    @State private var shows: Bool?

    var body: some View {
        Group {
            if shows == true {
                OnboardingScreen {
                    done = true
                    withAnimation(.snappy) { shows = false }
                }
                .transition(.opacity)
            } else if shows == false {
                RootView().transition(.opacity)
            }
        }
        .onAppear {
            guard shows == nil else { return }
            shows = Self.shouldShow(done: done, hasProfile: store.hasProfile)
            if shows == false { done = true }
        }
    }

    private static func shouldShow(done: Bool, hasProfile: Bool) -> Bool {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-onboarding") { return true }
        // Vorführungen und Aufnahmen bringen ihre eigenen Daten mit.
        if args.contains("-beispiel") || args.contains("-tab") { return false }
        #endif
        return !done && !hasProfile
    }
}

struct RootView: View {
    @Environment(Account.self) private var account
    @Environment(DogStore.self) private var store
    @Environment(Dogs.self) private var dogs
    @Environment(\.horizontalSizeClass) private var hClass
    /// Kompakt nur beim iPhone im Querformat: Die Leiste an der Seite füllt dort fast die ganze Höhe.
    @Environment(\.verticalSizeClass) private var vClass
    @State private var router = Router(tab: RootView.startTab)
    /// Bereiche werden erst beim ersten Besuch gebaut und bleiben dann, wie sie waren.
    @State private var visited: Set<AppTab> = [RootView.startTab]
    /// Für Bildschirmfotos (`-zuschneiden <Pfad>`): das Zuschneiden-Blatt mit einem Foto vom Mac.
    @State private var demoCrop: CropRequest?

    /// In der Entwicklerfassung lässt sich der Tab beim Start wählen: `-tab gassi`.
    private static var startTab: AppTab {
        let args = ProcessInfo.processInfo.arguments
        #if DEBUG
        if let i = args.firstIndex(of: "-tab"), i + 1 < args.count, let t = AppTab(rawValue: args[i + 1] == "berichte" ? "neues" : args[i + 1]) { return t }
        #endif
        return .heute
    }

    /// Die Seite, auf der das System eine breite Spalte freihält (Duo: Kameraseite), sonst `nil`.
    private static func sideColumn(_ insets: EdgeInsets, verticallyCompact: Bool) -> HorizontalEdge? {
        let edge: HorizontalEdge? = insets.trailing >= 56 ? .trailing : insets.leading >= 56 ? .leading : nil
        if DeviceCode.looksLikeDuo(hasSideColumn: edge != nil, isPhone: UIDevice.current.userInterfaceIdiom == .phone, verticallyCompact: verticallyCompact),
           !DeviceCode.seenDuo { DeviceCode.seenDuo = true }
        return edge
    }

    /// Neues im Feed seit dem letzten Blick – der Punkt am Tab.
    private var badges: [AppTab: Int] {
        [.neues: Feed.unseen(dogs: dogs, account: account, since: router.feedSeen)]
    }

    /// Führt zum Ziel einer Mitteilung. Offene Blätter schließen sich erst: Sie lägen sonst über dem Ziel, auch wenn
    /// sie zu einem anderen Bereich gehören. Hat ein Editor ungesicherte Änderungen, fragt er zuerst (`Drafts`) –
    /// gesichert oder verworfen kommt das Ziel über `Drafts.released` wieder hierher.
    private func open(_ t: NoticeTarget) {
        if Drafts.shared.intercept(t) { return }
        if let s = dogs.store(pack: t.pack) ?? t.dog.flatMap(dogs.store(id:)), s !== dogs.active { dogs.activate(s) }
        account.presentsPack = false
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for w in scene.windows where w.rootViewController?.presentedViewController != nil {
                w.rootViewController?.dismiss(animated: false)
            }
        }
        visited.insert(t.tab)
        router.tab = t.tab
        if t.show == .friends { router.reiter = .freunde } else { router.show = t.show }
    }

    @ViewBuilder
    private func screen(_ t: AppTab) -> some View {
        switch t {
        case .heute: HomeScreen()
        case .neues: FeedScreen()
        case .kalender: CalendarScreen()
        case .gassi: GassiScreen()
        case .hund: DogScreen()
        }
    }

    var body: some View {
        @Bindable var account = account
        @Bindable var router = router
        let tab = router.tab
        GeometryReader { g in
            let side = Self.sideColumn(g.safeAreaInsets, verticallyCompact: vClass == .compact)
            ZStack {
                ForEach(AppTab.allCases) { t in
                    if visited.contains(t) {
                        screen(t)
                            .opacity(t == tab ? 1 : 0)
                            .allowsHitTesting(t == tab)
                            .accessibilityHidden(t != tab)
                            .environment(\.tabDockClearance, side == nil ? TabDock.clearance : 0)
                    }
                }
            }
            // „Gefüttert · Rückgängig“ – über der Leiste, damit es den Daumen nicht verdeckt.
            .overlay(alignment: .bottom) {
                if let undo = account.undo {
                    CareUndoBar(undo: undo) {
                        undo.apply(in: dogs)
                        withAnimation(.snappy) { account.undo = nil }
                    } dismiss: {
                        withAnimation(.snappy) { if account.undo?.id == undo.id { account.undo = nil } }
                    }
                    .padding(.bottom, 10)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .sensoryFeedback(.impact(weight: .light), trigger: undo.id)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if side == nil {
                    // iPad: unter der rechten Hälfte, beim rechten Daumen. iPhone: in der Mitte.
                    HStack(spacing: 0) {
                        if hClass == .regular { Color.clear.frame(maxWidth: .infinity, maxHeight: 1) }
                        TabDock(tab: $router.tab, badges: badges).frame(maxWidth: .infinity)
                    }
                    .padding(.bottom, 2)
                }
            }
            .overlay(alignment: Alignment(horizontal: side == .leading ? .leading : .trailing, vertical: vClass == .compact ? .center : .bottom)) {
                if let side {
                    let width = side == .leading ? g.safeAreaInsets.leading : g.safeAreaInsets.trailing
                    // iPhone quer: mittig auf dem ganzen Bildschirm, nicht nur im Bereich über dem Home-Balken.
                    // Aufgeklappt bleibt sie unten beim Daumen.
                    let compact = vClass == .compact
                    TabDock(tab: $router.tab, badges: badges, vertical: true)
                        .frame(width: width)
                        .padding(.bottom, compact ? 0 : 12)
                        .offset(x: side == .leading ? -width : width,
                                y: compact ? (g.safeAreaInsets.bottom - g.safeAreaInsets.top) / 2 : 0)
                }
            }
        }
        // Eine angetippte Mitteilung (auch die Meldung oben in der App): zum Hund, in den Bereich und zur Ansicht.
        .onChange(of: account.target, initial: true) { _, t in
            guard let t else { return }
            account.target = nil
            open(t)
        }
        .onChange(of: Drafts.shared.released) { _, t in
            guard let t else { return }
            Drafts.shared.released = nil
            open(t)
        }
        .onChange(of: router.tab) { old, t in
            visited.insert(t)
            // Was im Feed stand, als man ihn verließ (oder öffnete), gilt als gesehen.
            if old == .neues || t == .neues { router.markFeedSeen() }
            // Bereiche bleiben im Hintergrund erhalten; ein Suchfeld behielte sonst den Fokus und die Tastatur bliebe stehen.
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        .environment(router)
        .tint(Palette.accentText)
        .ownView(isPresented: $router.knowledge, regular: hClass == .regular) { KnowledgeScreen(onClose: { router.knowledge = false }) }
        .ownView(isPresented: $account.presentsPack, regular: hClass == .regular) { PackScreen() }
        .sheet(item: $account.sameDogQuestion) { SameDogSheet(question: $0) }
        .avatarCropper($demoCrop) { image, crop in store.setAvatar(Avatar.dog, image: image, crop: crop) }
        .overlay(alignment: .top) {
            if let notice = account.notice {
                NoticeBanner(notice: notice, image: notice.by.flatMap { by in dogs.stores.lazy.compactMap { $0.avatarImage(Avatar.member(by)) }.first },
                             open: { n in if let t = n.target { account.target = t } }) {
                    withAnimation(.snappy) { if account.notice?.id == notice.id { account.notice = nil } }
                }
                .padding(.top, 6)
                .transition(.move(edge: .top).combined(with: .opacity))
                .sensoryFeedback(.impact(weight: .light), trigger: notice.id)
            }
        }
        #if DEBUG
        .task {
            // Für Bildschirmfotos: `-quer` dreht das Fenster ins Querformat (iPad).
            if ProcessInfo.processInfo.arguments.contains("-quer") {
                try? await Task.sleep(for: .seconds(1))
                if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
                    scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeLeft)) { print("Querformat abgelehnt:", $0) }
                }
            }
            if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-zuschneiden"), i + 1 < ProcessInfo.processInfo.arguments.count,
               let data = try? Data(contentsOf: URL(fileURLWithPath: ProcessInfo.processInfo.arguments[i + 1])),
               let image = PickedPhoto.image(data) {
                try? await Task.sleep(for: .seconds(1))
                demoCrop = CropRequest(image: image)
            }
            // Zurück ins Hochformat: `-hoch`.
            if ProcessInfo.processInfo.arguments.contains("-hoch"), let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait))
            }
            // Zum Ansehen: `-meldung` zeigt nach dem Start eine Meldung aus dem Rudel.
            if ProcessInfo.processInfo.arguments.contains("-meldung") {
                try? await Task.sleep(for: .seconds(1.5))
                withAnimation(.spring(duration: 0.45, bounce: 0.25)) {
                    account.notice = Notice(title: String(localized: "Anna"), body: String(localized: "hat einen Termin eingetragen."), fromPack: true, by: 2)
                }
            }
        }
        #endif
    }
}

