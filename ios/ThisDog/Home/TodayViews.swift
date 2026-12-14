import SwiftUI

/// Was die Startseite über den Alltag zeigt: die Karte für Hundesitter:innen, die Abhakliste „Heute“, alle Hunde auf einen
/// Blick und was andere im Rudel zuletzt eingetragen haben.

/// „Du betreust Luna bis Sa 18.11.“ – nur bei einem Hund, den ich als Hundesitter:in betreue.
struct SitterCard: View {
    @Environment(DogStore.self) private var store
    @Environment(Dogs.self) private var dogs
    @Environment(Account.self) private var account
    var onHandover: () -> Void
    var onReport: () -> Void

    var body: some View {
        if !account.isOwner(of: store) {
            VStack(alignment: .leading, spacing: 14) {
                Text(line).font(.display(22, weight: .semibold)).foregroundStyle(Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                // Nebeneinander, solange beide Beschriftungen in eine Zeile passen; mit großer Schrift untereinander.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { buttons }
                    VStack(spacing: 10) { buttons }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.soft, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        }
    }

    @ViewBuilder
    private var buttons: some View {
        Button(action: onHandover) {
            Label("Übergabe lesen", icon: "schluessel").lineLimit(1).fixedSize()
        }
        .buttonStyle(.quiet)
        Button(action: onReport) {
            Label("Bericht schicken", icon: "schreiben").lineLimit(1).fixedSize()
        }
        .buttonStyle(.confirm)
    }

    private var line: String {
        let name = dogs.name(of: store)
        guard let until = dogs.mySpan(of: store)?.until else { return String(localized: "Du betreust \(name)") }
        return String(localized: "Du betreust \(name) bis \(Self.short(until))")
    }

    /// „Sa 18.11.“
    static func short(_ d: Day) -> String { "\(Day.weekdayShort[d.weekdayFromMonday]) \(d.day).\(d.month)." }
}

/// „Heute für Stella“: Mahlzeiten, Gaben, Runde und Fälligkeiten zum Abhaken. Ein Tipp hakt ab; danach steht sechs
/// Sekunden „Rückgängig“ unten – wer sich vertippt, wird es ohne Umweg wieder los. Eine erledigte Zeile öffnet das
/// Detailblatt (wer, wann, ändern, löschen), statt beim zweiten Tipp still zurückzunehmen. Unwahrscheinliches (Mahlzeit
/// in zehn Stunden, das vierte Füttern) fragt erst nach – siehe `CareCheck`.
struct TodayPlanCard: View {
    @Environment(DogStore.self) private var store
    @Environment(Dogs.self) private var dogs
    @Environment(Account.self) private var account
    @Environment(Router.self) private var router
    var onPlanMeals: () -> Void
    /// Ein übernommener Termin, angetippt.
    @State private var editing: EventEditor.Target?
    @State private var detail: CareRef?
    @State private var log: CareLogSheet.Mode?
    @State private var asking: Ask?
    @Environment(\.dynamicTypeSize) private var typeSize

    /// Eine Rückfrage vor dem Eintragen.
    struct Ask: Identifiable {
        let id = UUID()
        let message: String
        let go: () -> Void
    }

    var body: some View {
        let plan = DayPlan(store: store, me: account.me)
        VStack(alignment: .leading, spacing: 12) {
            // Bei sehr großer Schrift untereinander: Nebeneinander bräche „Heute“ mitten im Wort.
            let head = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
            head {
                Text("Heute für \(dogs.name(of: store))").font(.display(22, weight: .semibold)).foregroundStyle(Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(plan.doneCount) von \(plan.checkable.count)")
                        .font(.subheadline.weight(.semibold)).monospacedDigit()
                        .foregroundStyle(plan.openCount == 0 ? Palette.accentText : Palette.ink2)
                        .contentTransition(.numericText())
                        .fixedSize()
                    Button("Verlauf") { log = .history }
                        .buttonStyle(.textLink)
                        .padding(.leading, 6)
                        .accessibilityHint("Fütterungen und Gaben der letzten 14 Tage")
                }
            }
            VStack(spacing: 0) {
                ForEach(plan.rows) { r in
                    row(r)
                    if r.id != plan.rows.last?.id { Divider().overlay(Palette.line).padding(.leading, 52) }
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 4)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            if !plan.hasMeals, account.isOwner(of: store) {
                Button(action: onPlanMeals) {
                    Label("Mahlzeiten festlegen", icon: "napf")
                }
                .buttonStyle(.textLink(.footnote.weight(.semibold)))
                .padding(.leading, 4)
            }
        }
        .sensoryFeedback(.success, trigger: plan.doneCount) { old, new in new > old }
        .sensoryFeedback(.impact(weight: .light), trigger: plan.doneCount) { old, new in new < old }
        .animation(.snappy, value: plan.rows)
        .sheet(item: $editing) { t in
            EventEditor(event: t.event, isNew: false, occurrence: t.day, shown: t.shown)
                .environment(t.store)
        }
        .sheet(item: $detail) { r in
            CareDetailSheet(careID: r.care).environment(r.store)
        }
        .sheet(item: $log) { mode in
            CareLogSheet(mode: mode)
        }
        #if DEBUG
        // Für Bildschirmfotos: `-verlauf`, `-versorgung` (Detailblatt des ersten erledigten Eintrags), `-rueckfrage`
        // (die Frage nach einer Mahlzeit in zehn Stunden), `-rueckgaengig`.
        .task {
            let args = ProcessInfo.processInfo.arguments
            try? await Task.sleep(for: .seconds(1.2))
            let plan = DayPlan(store: store, me: account.me)
            if args.contains("-verlauf") { log = .history }
            if args.contains("-versorgung"), let c = plan.rows.first(where: { $0.done && $0.care != nil })?.care { detail = CareRef(store: store, care: c.id) }
            if args.contains("-rueckfrage") {
                asking = Ask(message: CareCheck.text(.early(slot: "18:00", hours: 10, med: nil), dog: dogs.name(of: store)), go: {})
            }
            if args.contains("-rueckgaengig") { offerUndo("demo", String(localized: "Gefüttert")) }
        }
        #endif
        .alert(asking?.message ?? "", isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), presenting: asking) { a in
            Button("Eintragen") { withAnimation(.snappy) { a.go() } }
            Button("Abbrechen", role: .cancel) {}
        }
    }

    @ViewBuilder
    private func row(_ r: DayPlan.Row) -> some View {
        if r.kind == .feed {
            // Füttern ohne Plan: Zähler und „zuletzt …“ öffnen die Liste der heutigen Fütterungen, daneben der Button.
            // Passt beides nicht nebeneinander (kleines iPhone, große Schrift), steht der Button unter der Zeile – sonst
            // würde „zuletzt 7:12 · Anna“ zerquetscht.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { feedRow(r); feedButton }
                VStack(alignment: .leading, spacing: 0) {
                    feedRow(r)
                    feedButton.padding(.leading, 48).padding(.bottom, 10)
                }
            }
        } else {
            Button { tap(r) } label: { rowLabel(r) }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(r.done ? .isSelected : [])
                .accessibilityHint(hint(r))
        }
    }

    private func feedRow(_ r: DayPlan.Row) -> some View {
        Button { if r.count > 0 { log = .feedsToday } else { feed() } } label: { rowLabel(r) }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint(r.count > 0 ? String(localized: "Zeigt die heutigen Fütterungen") : String(localized: "Trägt ein, dass gefüttert wurde"))
    }

    private var feedButton: some View {
        Button(action: feed) {
            Label("Gefüttert", icon: "plus").lineLimit(1).fixedSize()
        }
        .buttonStyle(.level(.secondary, small: true))
        .accessibilityHint("Trägt ein, dass gefüttert wurde")
    }

    private func rowLabel(_ r: DayPlan.Row) -> some View {
        HStack(spacing: 12) {
            check(r)
            VStack(alignment: .leading, spacing: 1) {
                let line = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 6))
                line {
                    if !r.time.isEmpty {
                        Text(Clock.slot(r.time)).font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(Palette.ink2)
                            .fixedSize()
                    }
                    Text(title(r)).font(.body.weight(.semibold)).foregroundStyle(Palette.ink)
                        .lineLimit(typeSize.isAccessibilitySize ? 3 : (r.isHint ? 2 : 1))
                }
                if let line = detail(r) {
                    Text(line).font(.subheadline).foregroundStyle(Palette.ink2).lineLimit(typeSize.isAccessibilitySize ? 4 : 2)
                }
            }
            Spacer(minLength: 8)
            trailing(r)
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func check(_ r: DayPlan.Row) -> some View {
        ZStack {
            if r.done {
                Circle().fill(Palette.accent)
                LineIcon("haken", size: 18).foregroundStyle(Palette.paper)
            } else {
                Circle().strokeBorder(isOverdue(r) ? Palette.kind(.health) : Palette.ink3, lineWidth: 1.6)
                LineIcon(icon(r), size: 18).foregroundStyle(isOverdue(r) ? Palette.kind(.health) : Palette.ink2)
            }
        }
        .frame(width: 36, height: 36)
    }

    @ViewBuilder
    private func trailing(_ r: DayPlan.Row) -> some View {
        if r.kind == .feed {
            if r.count > 0 { LineIcon("chevron-rechts", size: 16).foregroundStyle(Palette.ink3) }
        } else if r.kind == .walk || r.isHint {
            LineIcon("chevron-rechts", size: 16).foregroundStyle(Palette.ink3)
        } else if r.done, let c = r.care, let who = account.author(of: c, in: store, includeMe: true) {
            AvatarView(image: who.image, name: who.name, size: 24)
        }
    }

    private func icon(_ r: DayPlan.Row) -> String {
        switch r.kind {
        case .meal, .feed: "napf"
        case .dose: "tablette"
        case .walk: "gassi"
        case .due: "spritze"
        case .event: "kalender"
        }
    }

    /// Eine Gabe oder Mahlzeit, deren Zeit seit einer Stunde vorbei ist, und Fälligkeiten.
    private func isOverdue(_ r: DayPlan.Row) -> Bool {
        if case .due = r.kind { return true }
        if r.isHint { return false }
        guard !r.done, let (h, m) = SystemCalendar.clock(r.time),
              let at = Calendar.gregorianLocal.date(bySettingHour: h, minute: m, second: 0, of: Date()) else { return false }
        return Date().timeIntervalSince(at) > 3600
    }

    /// Wie die anderen Zeilen: Zeit vorn, dann der Titel – bei übernommenen Terminen ohne „– du übernimmst“, das
    /// steht darunter.
    private func title(_ r: DayPlan.Row) -> String {
        guard case .event(let id, let day) = r.kind, let series = store.event(id: id) else { return r.title }
        let ev = series.rule == nil ? series : store.shown(series, on: day)
        return String(String.UnicodeScalarView(ev.title.unicodeScalars.filter { !$0.properties.isEmojiPresentation && $0.value != 0xFE0F }))
            .trimmingCharacters(in: .whitespaces)
    }

    /// Erledigt: „07:12 · Anna“; offen: Menge, Dosis oder was die Zeile sonst zu sagen hat.
    private func detail(_ r: DayPlan.Row) -> String? {
        if r.done, let c = r.care, r.kind != .feed {
            let time = Clock.text(c.atDate)
            let who = account.author(of: c, in: store, includeMe: true)?.name
            let done = [time, who].compactMap { $0 }.joined(separator: " · ")
            return r.detail.isEmpty ? done : "\(r.detail) · \(done)"
        }
        if r.kind == .feed, let c = r.care {
            let who = account.author(of: c, in: store, includeMe: true)?.name
            let last = [String(localized: "zuletzt \(Clock.text(c.atDate))"), who].compactMap { $0 }.joined(separator: " · ")
            return "\(r.detail), \(last)"
        }
        if case .event = r.kind, store.event(id: eventID(r) ?? "") != nil { return String(localized: "Übernimmst du") }
        return r.detail.isEmpty ? nil : r.detail
    }

    private func eventID(_ r: DayPlan.Row) -> String? { if case .event(let id, _) = r.kind { id } else { nil } }

    private func hint(_ r: DayPlan.Row) -> String {
        switch r.kind {
        case .walk: String(localized: "Öffnet Gassi")
        case .feed: String(localized: "Trägt ein, dass gefüttert wurde")
        case .event: String(localized: "Öffnet den Termin")
        default: r.done && r.care != nil ? String(localized: "Öffnet die Einzelheiten") : String(localized: "Hakt ab")
        }
    }

    private func tap(_ r: DayPlan.Row) {
        // Erledigt: Einzelheiten statt Zurücknehmen – zurücknehmen geht dort mit „Eintrag löschen“ oder gleich nach
        // dem Abhaken mit „Rückgängig“.
        if r.done, let c = r.care {
            detail = CareRef(store: store, care: c.id)
            return
        }
        switch r.kind {
        case .meal(let i):
            let id = store.mealID(i)
            guard store.mealCare(i) == nil else { return }
            confirm(early: r.time, med: nil) {
                // Während der Rückfrage kann jemand anderes abgehakt haben – dann nicht zurücknehmen.
                guard store.mealCare(i) == nil else { return }
                store.toggleMeal(i)
                offerUndo(id, String(localized: "Gefüttert"))
            }
        case .feed: feed()
        case .dose(let med, let slot):
            confirm(early: slot, med: r.title) {
                store.toggleDose(med, slot: slot, given: true)
                offerUndo(Care.medID(.today, med: med, slot: slot), String(localized: "Gegeben"))
            }
        case .walk: router.reiter = .runden; router.tab = .gassi
        case .due(let id): withAnimation(.snappy) { _ = store.markDone(id) }
        case .event(let id, let day): if let ev = store.event(id: id) { editing = .init(store: store, event: ev, day: day) }
        }
    }

    /// Liegt die Uhrzeit mehr als drei Stunden in der Zukunft, erst nachfragen; sonst gleich eintragen.
    private func confirm(early slot: String, med: String?, _ go: @escaping () -> Void) {
        if let hours = CareCheck.early(slot: slot) {
            asking = Ask(message: CareCheck.text(.early(slot: slot, hours: hours, med: med), dog: dogs.name(of: store)), go: go)
        } else {
            withAnimation(.snappy) { go() }
        }
    }

    /// Füttern ohne Plan oder zusätzlich: Kurz nach dem letzten Mal oder schon so oft wie üblich – erst nachfragen.
    private func feed() {
        let go = { offerUndo(store.feed(), String(localized: "Gefüttert")) }
        let q = CareCheck.extraFeed(store.feeds(), meals: store.handover.meals.count) { CareCheck.who($0, store: store, account: account) }
        if let q {
            asking = Ask(message: CareCheck.text(q, dog: dogs.name(of: store)), go: go)
        } else {
            withAnimation(.snappy) { go() }
        }
    }

    private func offerUndo(_ care: String, _ text: String) {
        withAnimation(.snappy) { account.undo = CareUndo(dog: store.id, care: care, text: text) }
    }
}

/// Mit mehreren Hunden: je Hund eine Zeile, was heute erledigt ist. Antippen wechselt den Hund.
struct AllDogsToday: View {
    @Environment(Dogs.self) private var dogs

    var body: some View {
        if dogs.hasSeveral {
            VStack(alignment: .leading, spacing: 10) {
                Text("Alle Hunde heute").font(.display(22, weight: .semibold)).foregroundStyle(Palette.ink)
                VStack(spacing: 0) {
                    ForEach(dogs.stores) { s in
                        let plan = DayPlan(store: s)
                        let name = dogs.name(of: s)
                        Button {
                            withAnimation(.snappy) { dogs.activate(s) }
                        } label: {
                            HStack(spacing: 12) {
                                AvatarView(image: s.avatarImage(Avatar.dog), name: name, size: 40, isDog: true)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(name).font(.body.weight(.semibold)).foregroundStyle(Palette.ink)
                                    Text(plan.summary).font(.subheadline).foregroundStyle(Palette.ink2)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 8)
                                if plan.openCount == 0 {
                                    LineIcon("haken-kreis", size: 24).foregroundStyle(Palette.accentText)
                                        .accessibilityLabel("alles erledigt")
                                }
                            }
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .combine)
                        if s.id != dogs.stores.last?.id { Divider().overlay(Palette.line).padding(.leading, 52) }
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 4)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            }
        }
    }
}

/// Was andere im Rudel in den letzten 48 Stunden eingetragen haben, über alle Hunde.
struct PackNews {
    enum Target { case report, walk, care, event }

    struct Item: Identifiable {
        let id: String
        let dog: DogStore
        let by: Int
        let date: Date
        let title: String
        let line: String?
        let image: UIImage?
        let target: Target
        /// Bei Versorgung: der Eintrag – er öffnet das Detailblatt.
        var care: String? = nil
        /// Bei einer Runde: sie geht in Gassi auf der Karte auf.
        var walk: Walk? = nil
        /// Der Eintrag im Feed („report/<id>“).
        var feedKey: String? = nil
    }

    /// Berichte stehen oben, darunter alles andere, das Neueste zuerst.
    @MainActor
    static func items(dogs: Dogs, account: Account, now: Date = Date(), limit: Int = 6) -> [Item] {
        let since = now.addingTimeInterval(-48 * 3600)
        var reports: [Item] = [], rest: [Item] = []
        for s in dogs.stores {
            func by(_ item: some SyncedItem) -> (Int, String)? {
                guard let id = s.changer(of: item), id != account.me, let name = account.name(of: id, in: s) else { return nil }
                return (id, name)
            }
            for r in s.reports where r.date >= since && r.date <= now {
                guard let (id, name) = by(r) else { continue }
                reports.append(Item(id: "r\(s.id)\(r.id)", dog: s, by: id, date: r.date, title: String(localized: "\(name): Bericht"),
                                    line: r.text.isEmpty ? nil : r.text, image: s.image(of: r), target: .report, feedKey: FeedRef(.report, r.id).key))
            }
            for w in s.walks where w.startDate >= since {
                guard let (id, name) = by(w) else { continue }
                rest.append(Item(id: "w\(s.id)\(w.id)", dog: s, by: id, date: w.startDate,
                                 title: String(localized: "\(name): Runde, \(WalkText.duration(w.seconds))"), line: nil, image: nil, target: .walk, walk: w))
            }
            for c in s.cares where c.atDate >= since {
                guard let (id, name) = by(c) else { continue }
                let what = c.what == Care.med
                    ? String(localized: "\(name): \(s.meds.first { $0.id == c.medID }?.name ?? String(localized: "Medikament")) gegeben")
                    : String(localized: "\(name): gefüttert")
                rest.append(Item(id: "c\(s.id)\(c.id)", dog: s, by: id, date: c.atDate, title: what, line: nil, image: nil, target: .care, care: c.id))
            }
            // Übernahmen und Kommentare anderer – nur zu Terminen, die es noch gibt.
            for t in s.takes where t.u >= since.timeIntervalSince1970 * 1000 {
                guard let ev = s.event(id: t.eventID), let (id, name) = by(t) else { continue }
                // Selbst übernommen oder jemand anderem zugeteilt?
                let other = t.who == id ? nil : t.who == account.me ? nil : account.name(of: t.who, in: s) ?? String(localized: "Jemand")
                rest.append(Item(id: "t\(s.id)\(t.id)", dog: s, by: id, date: Date(timeIntervalSince1970: t.u / 1000),
                                 title: EventTalk.newsTake(name: name, title: ev.title, taker: other, takerIsMe: t.who == account.me),
                                 line: nil, image: nil, target: .event))
            }
            for c in s.comments where c.atDate >= since && c.atDate <= now {
                guard let ev = s.event(id: c.eventID), let (id, name) = by(c) else { continue }
                rest.append(Item(id: "k\(s.id)\(c.id)", dog: s, by: id, date: c.atDate,
                                 title: EventTalk.newsComment(name: name, text: c.text), line: String(localized: "zu „\(ev.title)“"), image: nil, target: .event))
            }
            for e in s.events where e.u >= since.timeIntervalSince1970 * 1000 {
                guard let (id, name) = by(e) else { continue }
                rest.append(Item(id: "e\(s.id)\(e.id)", dog: s, by: id, date: Date(timeIntervalSince1970: e.u / 1000),
                                 title: String(localized: "\(name): Termin „\(e.title)“"), line: nil, image: nil, target: .event))
            }
        }
        return Array((reports.sorted { $0.date > $1.date } + rest.sorted { $0.date > $1.date }).prefix(limit))
    }
}

/// „Neu im Rudel“ – nur, wenn es andere im Rudel gibt und sie in den letzten zwei Tagen etwas eingetragen haben.
struct PackNewsSection: View {
    @Environment(Dogs.self) private var dogs
    @Environment(Account.self) private var account
    @Environment(Router.self) private var router
    @State private var detail: CareRef?

    var body: some View {
        // Nur ein Vorgeschmack: Alles Weitere, mit Reaktionen und Kommentaren, steht in „Neues“.
        let list = account.hasOthers() ? PackNews.items(dogs: dogs, account: account, limit: 3) : []
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Neu im Rudel").font(.display(22, weight: .semibold)).foregroundStyle(Palette.ink)
                    Spacer(minLength: 8)
                    Button("Alle ansehen") { router.tab = .neues }
                        .buttonStyle(.textLink)
                }
                VStack(spacing: 0) {
                    ForEach(list) { item in
                        Button { open(item) } label: { row(item) }
                            .buttonStyle(.plain)
                        if item.id != list.last?.id { Divider().overlay(Palette.line).padding(.leading, 52) }
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 4)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            }
            .sheet(item: $detail) { r in
                CareDetailSheet(careID: r.care).environment(r.store)
            }
        }
    }

    private func row(_ item: PackNews.Item) -> some View {
        HStack(alignment: .top, spacing: 12) {
            AvatarView(image: item.dog.avatarImage(Avatar.member(item.by)), name: account.name(of: item.by, in: item.dog) ?? "", size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(.body.weight(.semibold)).foregroundStyle(Palette.ink).lineLimit(2)
                if let line = item.line {
                    Text(line).font(.subheadline).foregroundStyle(Palette.ink).lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text([CheckIns.whenText(item.date), dogs.hasSeveral ? dogs.name(of: item.dog) : nil].compactMap { $0 }.joined(separator: " · "))
                    .font(.footnote).foregroundStyle(Palette.ink2)
            }
            Spacer(minLength: 8)
            if let image = item.image {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func open(_ item: PackNews.Item) {
        if item.dog !== dogs.active { withAnimation(.snappy) { dogs.activate(item.dog) } }
        switch item.target {
        case .report: router.show = .feed(focus: item.feedKey, thread: false); router.tab = .neues
        case .walk: router.walk = item.walk; router.reiter = .runden; router.tab = .gassi
        case .care: if let c = item.care { detail = CareRef(store: item.dog, care: c) }
        case .event: router.tab = .kalender
        }
    }
}
