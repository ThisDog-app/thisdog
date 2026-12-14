import SwiftUI

/// „Neues“: Was im Rudel los ist, über alle Hunde und nach Tagen – Berichte und Runden als Karten, auf die man reagieren
/// und die man kommentieren kann, dazu Füttern, Gaben, Termine und Tagebuch als kurze Zeilen. Hier landet, wer eine
/// Mitteilung antippt, und hier findet alles wieder, wer Mitteilungen ausgeschaltet hat.
struct FeedScreen: View {
    @Environment(Dogs.self) private var dogs
    @Environment(Account.self) private var account
    @Environment(Router.self) private var router
    @Environment(\.horizontalSizeClass) private var hClass

    @State private var only: String?
    @State private var sheet: FeedSheet?
    @State private var thread: FeedThreadTarget?
    @State private var careDetail: CareRef?
    @State private var editingWalk: Walk?
    /// Der Eintrag, zu dem eine Mitteilung geführt hat – kurz hervorgehoben.
    @State private var focus: String?

    enum FeedSheet: String, Identifiable { case report, care, walk; var id: String { rawValue } }

    var body: some View {
        let filter = only.flatMap { id in dogs.stores.first { $0.id == id } }
        let items = Feed.items(dogs: dogs, account: account, only: filter)
        let groups = Feed.grouped(items)
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        header
                        composer
                        if dogs.hasSeveral { dogFilter }
                        if items.isEmpty { empty }
                        ForEach(groups, id: \.day) { g in
                            Text(FeedText.day(g.day))
                                .font(.display(20, weight: .semibold)).foregroundStyle(Palette.ink)
                                .padding(.top, 10).padding(.leading, 4)
                                .accessibilityAddTraits(.isHeader)
                            // Karten einzeln, kurze Zeilen dazwischen zusammen in einer Fläche.
                            ForEach(Self.chunks(g.items), id: \.first!.id) { chunk in
                                if chunk.count == 1, chunk[0].isCard {
                                    entry(chunk[0]).id(chunk[0].id).overlay { highlight(chunk[0], radius: 28) }
                                } else {
                                    VStack(spacing: 0) {
                                        ForEach(chunk) { item in
                                            entry(item).id(item.id).overlay { highlight(item, radius: 16) }
                                            if item.id != chunk.last?.id { Divider().overlay(Palette.line).padding(.leading, 64) }
                                        }
                                    }
                                    .padding(.vertical, 4)
                                    .background(Palette.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                                }
                            }
                        }
                        if !items.isEmpty {
                            Text("Hier steht, was in den letzten \(Feed.days) Tagen passiert ist.")
                                .font(.footnote).foregroundStyle(Palette.ink3)
                                .frame(maxWidth: .infinity).padding(.top, 8)
                        }
                    }
                    .frame(maxWidth: 640, alignment: .leading)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, hClass == .regular ? 32 : 16).padding(.top, 8).padding(.bottom, 24)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: router.show, initial: true) { _, show in
                    switch show {
                    case .feed(let key, let opens)?:
                        router.show = nil
                        guard let key, let item = items.first(where: { Self.matches($0, key) }) else { return }
                        Task {
                            try? await Task.sleep(for: .milliseconds(250))
                            withAnimation(.snappy) { proxy.scrollTo(item.id, anchor: .top); focus = key }
                            if opens, let ref = item.ref { thread = FeedThreadTarget(store: item.dog, ref: ref) }
                            try? await Task.sleep(for: .seconds(2.5))
                            withAnimation(.easeOut(duration: 0.6)) { if focus == key { focus = nil } }
                        }
                    case .reports?:
                        router.show = nil
                        if let first = items.first(where: { if case .report = $0.kind { true } else { false } }) {
                            withAnimation(.snappy) { proxy.scrollTo(first.id, anchor: .top) }
                        }
                    default: break
                    }
                }
            }
            .background(Palette.paper)
            .statusBarFade()
            .clearsTabDock()
            .toolbar(.hidden, for: .navigationBar)
            #if DEBUG
            // Für Bildschirmfotos: `-feedbericht` springt wie eine Mitteilung zum ersten Bericht, `-feedthread` öffnet ihn.
            .task {
                let args = ProcessInfo.processInfo.arguments
                guard args.contains("-feedbericht") || args.contains("-feedthread") else { return }
                try? await Task.sleep(for: .seconds(1))
                let first = Feed.items(dogs: dogs, account: account).first { if case .report = $0.kind { true } else { false } }
                if let ref = first?.ref { router.show = .feed(focus: ref.key, thread: args.contains("-feedthread")) }
            }
            #endif
            .sheet(item: $sheet) { s in
                switch s {
                case .report: ReportEditor()
                case .care: CareAddSheet()
                case .walk: ManualWalkSheet()
                }
            }
            .sheet(item: $thread) { t in FeedThreadSheet(target: t).environment(t.store) }
            .sheet(item: $careDetail) { r in CareDetailSheet(careID: r.care).environment(r.store) }
            .sheet(item: $editingWalk) { w in EditWalkSheet(walk: w) }
        }
    }

    /// Folgen von Einträgen: jede Karte für sich, aufeinanderfolgende Zeilen zusammen.
    static func chunks(_ items: [FeedItem]) -> [[FeedItem]] {
        var out: [[FeedItem]] = []
        for i in items {
            if !i.isCard, let last = out.last, let l = last.last, !l.isCard { out[out.count - 1].append(i) } else { out.append([i]) }
        }
        return out
    }

    @ViewBuilder
    private func highlight(_ item: FeedItem, radius: CGFloat) -> some View {
        if focus.map({ Self.matches(item, $0) }) == true {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Palette.accent, lineWidth: 2)
                .allowsHitTesting(false)
                .transition(.opacity)
        }
    }

    /// Passt der Eintrag zum Ziel einer Mitteilung („report/<id>“, „event/<id>“ …)?
    static func matches(_ item: FeedItem, _ key: String) -> Bool {
        if let ref = item.ref { return ref.key == key }
        if case .event(let e) = item.kind { return key == "event/\(e.id)" }
        return false
    }

    // MARK: Kopf

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Neues").font(.display(34)).foregroundStyle(Palette.ink)
            Text(account.hasOthers() ? String(localized: "Was im Rudel los ist – mit Herz und Kommentar.") : String(localized: "Alles, was ihr erlebt habt, an einem Ort."))
                .font(.subheadline).foregroundStyle(Palette.ink2)
        }
        .padding(.leading, 4)
    }

    /// Schreiben und nachtragen – ganz oben, mit einem Tipp erreichbar.
    private var composer: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                Button { sheet = .report } label: { Label("Bericht schicken", icon: "schreiben").lineLimit(1).fixedSize() }
                    .buttonStyle(.level(.accent, small: true))
                Button { sheet = .care } label: { Label("Füttern nachtragen", icon: "napf").lineLimit(1).fixedSize() }
                    .buttonStyle(.level(.secondary, small: true))
                Button { sheet = .walk } label: { Label("Runde nachtragen", icon: "gassi").lineLimit(1).fixedSize() }
                    .buttonStyle(.level(.secondary, small: true))
            }
            .padding(.horizontal, 4).padding(.vertical, 2)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
    }

    private var dogFilter: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 4) {
                chip(String(localized: "Alle"), on: only == nil) { only = nil }
                ForEach(dogs.stores) { s in
                    chip(dogs.name(of: s), on: only == s.id) { only = s.id }
                }
            }
            .padding(3)
            .background(Palette.surface, in: Capsule())
        }
        .scrollIndicators(.hidden)
        .sensoryFeedback(.selection, trigger: only)
    }

    private func chip(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button { withAnimation(.snappy) { action() } } label: {
            Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                .foregroundStyle(on ? Palette.accentText : Palette.ink)
                .padding(.horizontal, 16).frame(minHeight: 36)
                .background { if on { SelectionPill() } }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 12) {
            StellaMark(wiggle: 0).frame(width: 84, height: 84)
            Text("Noch ist es ruhig.").font(.display(22, weight: .semibold)).foregroundStyle(Palette.ink)
            Text(account.hasOthers()
                 ? String(localized: "Sobald jemand füttert, eine Runde dreht oder einen Bericht schickt, steht es hier – auch ohne Mitteilungen.")
                 : String(localized: "Runden, Fütterungen und Berichte erscheinen hier. Lade dein Rudel ein, dann seht ihr alle, was der andere gemacht hat."))
                .font(.subheadline).foregroundStyle(Palette.ink2).fixedSize(horizontal: false, vertical: true)
            if !account.hasOthers() {
                Button("Rudel einladen", icon: "person-plus") { account.presentsPack = true }
                    .buttonStyle(.textLink)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
    }

    // MARK: Einträge

    @ViewBuilder
    private func entry(_ item: FeedItem) -> some View {
        switch item.kind {
        case .report(let r):
            FeedReportCard(item: item, report: r, openThread: { thread = FeedThreadTarget(store: item.dog, ref: FeedRef(.report, r.id)) })
        case .walk(let w):
            FeedWalkCard(item: item, walk: w, openThread: { thread = FeedThreadTarget(store: item.dog, ref: FeedRef(.walk, w.id)) },
                         edit: { editingWalk = w },
                         showOnMap: { router.walk = w; router.reiter = .runden; router.tab = .gassi })
        default:
            FeedRow(item: item) { open(item) }
        }
    }

    private func open(_ item: FeedItem) {
        switch item.kind {
        case .care(let c): careDetail = CareRef(store: item.dog, care: c.id)
        case .event(let e):
            if item.dog !== dogs.active { dogs.activate(item.dog) }
            router.show = .event(id: e.id, day: nil); router.tab = .kalender
        case .take(let t, _):
            if item.dog !== dogs.active { dogs.activate(item.dog) }
            router.show = .event(id: t.eventID, day: Day(iso: t.d)); router.tab = .kalender
        case .comment(let c, _):
            if item.dog !== dogs.active { dogs.activate(item.dog) }
            router.show = .event(id: c.eventID, day: Day(iso: c.d)); router.tab = .kalender
        case .note:
            if item.dog !== dogs.active { dogs.activate(item.dog) }
            router.show = .health; router.tab = .hund
        default: break
        }
    }
}

/// Wessen Kommentare gerade offen sind.
struct FeedThreadTarget: Identifiable {
    let store: DogStore
    let ref: FeedRef
    var id: String { "\(store.id)|\(ref.key)" }
}

// MARK: - Karten

/// Kopf einer Karte: wer, was, wann – und bei mehreren Hunden welcher.
private struct FeedHead<Trailing: View>: View {
    @Environment(Dogs.self) private var dogs
    @Environment(Account.self) private var account
    let item: FeedItem
    let action: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        let who = account.feedPerson(item.by, in: item.dog)
        HStack(spacing: 12) {
            AvatarView(image: who.image, name: who.name, size: 42)
            VStack(alignment: .leading, spacing: 1) {
                (Text(who.name).font(.body.weight(.semibold)) + Text(" ") + Text(action).foregroundStyle(Palette.ink2))
                    .foregroundStyle(Palette.ink).lineLimit(2)
                // Bei Runden stehen die Hunde schon im Satz.
                Text(Clock.text(item.date) + (dogs.hasSeveral && item.dogs.isEmpty ? " · " + dogs.name(of: item.dog) : ""))
                    .font(.footnote).foregroundStyle(Palette.ink3)
            }
            Spacer(minLength: 4)
            trailing
        }
        .accessibilityElement(children: .combine)
    }
}

/// Ein Bericht: Text und Foto groß, darunter Reaktionen und die letzten Kommentare.
struct FeedReportCard: View {
    @Environment(Account.self) private var account
    @Environment(Dogs.self) private var dogs
    let item: FeedItem
    let report: Report
    var openThread: () -> Void
    var inThread = false
    @State private var shown = false
    @State private var deleting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            FeedHead(item: item, action: item.by == nil ? String(localized: "hast einen Bericht geschickt") : String(localized: "hat einen Bericht geschickt")) {
                if item.by == nil {
                    Menu {
                        Button("Löschen", menuIcon: "muell", role: .destructive) { deleting = true }
                    } label: {
                        Image(systemName: "ellipsis").font(.body.weight(.semibold)).foregroundStyle(Palette.ink2)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Mehr")
                }
            }
            if !report.text.isEmpty {
                Text(report.text).font(.body).foregroundStyle(Palette.ink)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            if let image = item.dog.image(of: report) {
                Button { shown = true } label: {
                    Color.clear
                        .aspectRatio(4 / 3, contentMode: .fit)
                        .overlay { Image(uiImage: image).resizable().scaledToFill() }
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Foto ansehen")
                // Doppelt tippen: ein Herz, wie man es kennt.
                .simultaneousGesture(TapGesture(count: 2).onEnded {
                    if let me = account.me, item.dog.reaction(on: FeedRef(.report, report.id), by: me)?.emoji != Reaction.like {
                        item.dog.react(on: FeedRef(.report, report.id), who: me, emoji: Reaction.like)
                    }
                })
            }
            FeedTalkBar(store: item.dog, ref: FeedRef(.report, report.id), openThread: openThread, inThread: inThread)
        }
        .padding(16)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .feedCardTap(enabled: !inThread, open: openThread)
        .fullScreenCover(isPresented: $shown) {
            ImageViewer(image: item.dog.image(of: report), title: report.text.isEmpty ? String(localized: "Bericht") : report.text)
        }
        .confirmationDialog("Bericht löschen?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Löschen", role: .destructive) { withAnimation(.snappy) { item.dog.deleteReport(id: report.id) } }
        } message: {
            Text("Er verschwindet für alle im Rudel, mit allen Kommentaren.")
        }
    }
}

/// Eine Runde: die Strecke als Linie, Zahlen groß, darunter Reaktionen und Kommentare.
struct FeedWalkCard: View {
    @Environment(Dogs.self) private var dogs
    let item: FeedItem
    let walk: Walk
    var openThread: () -> Void
    var edit: (() -> Void)? = nil
    var showOnMap: (() -> Void)? = nil
    var inThread = false

    var body: some View {
        let names = (item.dogs.isEmpty ? [item.dog] : item.dogs).map(dogs.name(of:))
        let action = item.by == nil
            ? String(localized: "warst mit \(names.joined(separator: " & ")) unterwegs")
            : String(localized: "war mit \(names.joined(separator: " & ")) unterwegs")
        VStack(alignment: .leading, spacing: 12) {
            FeedHead(item: item, action: action) {
                if edit != nil || showOnMap != nil {
                    Menu {
                        if let showOnMap, !walk.path.isEmpty { Button("Auf der Karte", menuIcon: "karte", action: showOnMap) }
                        if let edit { Button("Bearbeiten", menuIcon: "stift", action: edit) }
                    } label: {
                        Image(systemName: "ellipsis").font(.body.weight(.semibold)).foregroundStyle(Palette.ink2)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Mehr")
                }
            }
            ZStack(alignment: .bottomLeading) {
                RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Palette.soft)
                let coords = walk.coordinates
                if coords.count > 1 {
                    RouteSketch(points: coords.map { ($0.latitude, $0.longitude) })
                        .stroke(Palette.accent, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                        .padding(22)
                        .accessibilityHidden(true)
                } else {
                    LineIcon("gassi", size: 54).foregroundStyle(Palette.accent.opacity(0.35))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityHidden(true)
                }
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    number(WalkText.km(walk.meters), unit: "km")
                    number(WalkText.clock(walk.seconds), unit: nil)
                    if walk.manual {
                        Text("nachgetragen").font(.caption.weight(.semibold)).foregroundStyle(Palette.ink2)
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(12)
            }
            .frame(height: 170)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            if !walk.marks.isEmpty {
                Text(walk.markSummary.map { "\($0.title) \($0.times.count)×" }.joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(Palette.ink2)
            }
            if !walk.notes.isEmpty {
                Text(walk.notes).font(.body).foregroundStyle(Palette.ink).fixedSize(horizontal: false, vertical: true)
            }
            FeedTalkBar(store: item.dog, ref: FeedRef(.walk, walk.id), openThread: openThread, inThread: inThread)
        }
        .padding(16)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .feedCardTap(enabled: !inThread, open: openThread)
    }

    private func number(_ value: String, unit: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text(value).font(.display(22, weight: .bold)).monospacedDigit().foregroundStyle(Palette.ink)
            if let unit { Text(unit).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.ink2) }
        }
    }
}

/// Die Strecke als Linie, auf das Feld eingepasst – ohne Karte, nur die Form der Runde.
struct RouteSketch: Shape {
    let points: [(lat: Double, lng: Double)]

    func path(in rect: CGRect) -> Path {
        guard points.count > 1, let lat0 = points.first?.lat else { return Path() }
        // Längengrade werden zu den Polen hin schmaler.
        let k = cos(lat0 * .pi / 180)
        let xs = points.map { $0.lng * k }, ys = points.map { -$0.lat }
        guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return Path() }
        let w = max(maxX - minX, 1e-9), h = max(maxY - minY, 1e-9)
        let scale = min(rect.width / w, rect.height / h)
        let ox = rect.minX + (rect.width - w * scale) / 2, oy = rect.minY + (rect.height - h * scale) / 2
        var p = Path()
        for (i, (x, y)) in zip(xs, ys).enumerated() {
            let pt = CGPoint(x: ox + (x - minX) * scale, y: oy + (y - minY) * scale)
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        return p
    }
}

/// Eine kurze Zeile: Füttern, Gabe, Termin, Übernahme, Kommentar am Termin, Tagebuch.
struct FeedRow: View {
    @Environment(Dogs.self) private var dogs
    @Environment(Account.self) private var account
    let item: FeedItem
    let open: () -> Void

    var body: some View {
        let who = account.feedPerson(item.by, in: item.dog)
        let talk = item.ref.map { (item.dog.reactions(on: $0), item.dog.replies(on: $0).count) }
        Button(action: open) {
            HStack(spacing: 12) {
                ZStack {
                    Circle().fill(Palette.soft)
                    LineIcon(icon, size: 18).foregroundStyle(Palette.accent)
                }
                .frame(width: 36, height: 36)
                .overlay(alignment: .bottomTrailing) {
                    AvatarView(image: who.image, name: who.name, size: 18)
                        .overlay(Circle().strokeBorder(Palette.surface, lineWidth: 2))
                        .offset(x: 4, y: 4)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.subheadline.weight(.medium)).foregroundStyle(Palette.ink).lineLimit(2)
                    Text(([who.name, Clock.text(item.date)] + (dogs.hasSeveral ? [dogs.name(of: item.dog)] : [])).joined(separator: " · "))
                        .font(.footnote).foregroundStyle(Palette.ink3)
                }
                Spacer(minLength: 8)
                if let talk, !talk.0.isEmpty { Text(Set(talk.0.map(\.emoji)).sorted().joined()).font(.footnote) }
                if let talk, talk.1 > 0 { CommentBadge(count: talk.1) }
            }
            .padding(.horizontal, 14).padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }

    private var icon: String {
        switch item.kind {
        case .care(let c): c.what == Care.med ? "tablette" : "napf"
        case .event, .take: "kalender"
        case .comment: "sprechblase"
        case .note: "herz"
        default: "hund"
        }
    }

    private var title: String {
        let dog = dogs.name(of: item.dog)
        switch item.kind {
        case .care(let c):
            if c.what == Care.med {
                let med = item.dog.meds.first { $0.id == c.medID }?.name ?? String(localized: "Medikament")
                return String(localized: "\(med) für \(dog) gegeben")
            }
            return c.note.isEmpty ? String(localized: "\(dog) gefüttert") : String(localized: "\(dog) gefüttert: \(c.note)")
        case .event(let e): return String(localized: "Termin: \(e.title)")
        case .take(let t, let e):
            if t.who == account.me { return String(localized: "Du übernimmst \(e.title)") }
            let taker = account.name(of: t.who, in: item.dog) ?? String(localized: "Jemand")
            return String(localized: "\(taker) übernimmt \(e.title)")
        case .comment(let c, let e):
            let line = c.text.split(whereSeparator: \.isNewline).first.map(String.init) ?? c.text
            return String(localized: "Zu \(e.title): „\(line)“")
        case .note(let n):
            let what = n.tags.first ?? String(localized: "Eintrag")
            return String(localized: "Tagebuch: \(what)")
        default: return ""
        }
    }
}

extension View {
    /// Die ganze Karte öffnet den Eintrag mit seinen Kommentaren; Buttons darin (Herz, Foto, Menü) gehen vor.
    fileprivate func feedCardTap(enabled: Bool, open: @escaping () -> Void) -> some View {
        contentShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
            .onTapGesture { if enabled { open() } }
            .accessibilityAction(named: Text("Öffnen")) { if enabled { open() } }
    }
}
