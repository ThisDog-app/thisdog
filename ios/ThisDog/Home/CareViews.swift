import SwiftUI

/// Versorgung im Einzelnen: das Detailblatt zu einem Eintrag (wer, wann, Menge, Notiz – ändern und löschen), die Liste
/// der heutigen Fütterungen, der Verlauf der letzten 14 Tage und „Gefüttert · Rückgängig“ nach dem Abhaken.
/// Vorher sah man im Tagesplan und in „Neu im Rudel“ nur, dass etwas erledigt war, kam aber an nichts heran.

/// Ein Eintrag mit dem Hund, zu dem er gehört – „Neu im Rudel“ zeigt Einträge aller Hunde.
struct CareRef: Identifiable {
    let store: DogStore
    let care: String
    var id: String { "\(store.id)|\(care)" }
}

extension CareCheck {
    @MainActor static func who(_ c: Care, store: DogStore, account: Account) -> Who {
        if let id = store.changer(of: c), id != account.me, let name = account.name(of: id, in: store) { return .other(name) }
        return account.hasOthers(store) ? .me : .nobody
    }

    @MainActor static func canEdit(_ c: Care, store: DogStore, account: Account) -> Bool {
        canEdit(changer: store.changer(of: c), me: account.me, isOwner: account.isOwner(of: store))
    }

    /// „Gefüttert“, „Apoquel gegeben“
    @MainActor static func title(_ c: Care, store: DogStore) -> String {
        guard c.what == Care.med else { return String(localized: "Gefüttert") }
        // Der Name ohne Dosis – die steht im Detailblatt unter „Dosis“.
        let med = store.meds.first { $0.id == c.medID }
        let name = med.map { $0.name.isEmpty ? String(localized: "Medikament") : $0.name } ?? String(localized: "Medikament")
        return String(localized: "\(name) gegeben")
    }

    /// Menge laut Plan bzw. Dosis des Medikaments – leer, wenn es keine gibt (Füttern ohne Plan).
    @MainActor static func amount(_ c: Care, store: DogStore) -> String {
        if c.what == Care.med { return store.meds.first { $0.id == c.medID }?.dose ?? "" }
        guard !c.slot.isEmpty else { return "" }
        return store.handover.meals.first { $0.time == c.slot }?.amount ?? ""
    }
}

/// Das Detailblatt: „Gefüttert um 7:12 von Andreas“, Menge bzw. Dosis, Notiz. Eigene Einträge lassen sich immer ändern,
/// die anderer nur als Besitzer:in – Hundesitter:innen sehen sie nur lesend.
struct CareDetailSheet: View {
    @Environment(DogStore.self) private var store
    @Environment(Account.self) private var account
    @Environment(\.dismiss) private var dismiss
    let careID: String

    @State private var time = Date()
    @State private var note = ""
    @State private var loaded = false
    @State private var confirmsDelete = false
    @State private var confirmsDiscard = false

    var body: some View {
        let care = store.care(id: careID)
        NavigationStack {
            Form {
                if let care {
                    content(care)
                } else {
                    Section { Text("Dieser Eintrag ist nicht mehr da.").foregroundStyle(Palette.ink2) }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.paper)
            .glassBar(String(localized: "Versorgung")) {
                if let care, CareCheck.canEdit(care, store: store, account: account) {
                    BarTextItem(title: String(localized: "Abbrechen"), cancel: true) {
                        if changed(care) { confirmsDiscard = true } else { dismiss() }
                    }
                    BarTextItem(title: String(localized: "Sichern"), disabled: !changed(care)) { save(care) }
                } else {
                    BarTextItem(title: String(localized: "Fertig")) { dismiss() }
                }
            }
            .confirmationDialog("Eintrag löschen?", isPresented: $confirmsDelete, titleVisibility: .visible) {
                Button("Löschen", role: .destructive) {
                    store.deleteCare(id: careID)
                    dismiss()
                }
            } message: {
                Text("Er verschwindet für alle im Rudel.")
            }
            .discardGuard(hasChanges: care.map { CareCheck.canEdit($0, store: store, account: account) && changed($0) } ?? false,
                          confirm: $confirmsDiscard, save: {
                guard let care = store.care(id: careID) else { return false }
                save(care)
                return true
            }) { dismiss() }
            .onAppear {
                guard !loaded, let care else { return }
                loaded = true
                time = care.at > 0 ? care.atDate : (care.day?.date ?? Date())
                note = care.note
            }
        }
        .tint(Palette.accentText)
    }

    @ViewBuilder
    private func content(_ c: Care) -> some View {
        let editable = CareCheck.canEdit(c, store: store, account: account)
        let who = CareCheck.who(c, store: store, account: account)
        Section {
            HStack(spacing: 14) {
                ZStack {
                    Circle().fill(Palette.accent)
                    LineIcon(c.what == Care.med ? "tablette" : "napf", size: 24).foregroundStyle(Palette.paper)
                }
                .frame(width: 48, height: 48)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(CareCheck.headline(c, who: who))
                        .font(.display(22, weight: .semibold)).foregroundStyle(Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(subtitle(c)).font(.subheadline).foregroundStyle(Palette.ink2)
                }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
            let amount = CareCheck.amount(c, store: store)
            if !amount.isEmpty {
                LabeledContent(c.what == Care.med ? String(localized: "Dosis") : String(localized: "Menge"), value: amount)
            }
            if !editable, !c.note.isEmpty {
                LabeledContent("Notiz") { Text(c.note).foregroundStyle(Palette.ink).multilineTextAlignment(.trailing) }
            }
        } footer: {
            if !editable { Text("Einträge anderer können nur Besitzer:innen ändern.") }
        }
        if editable {
            Section {
                // Auch der Tag: Wer abends merkt, dass er das Abhaken vom Vortag vergessen hat, trägt es so richtig ein.
                DatePicker("Wann", selection: $time, in: Self.range, displayedComponents: [.date, .hourAndMinute])
            } footer: {
                Text("Bis \(CareAddSheet.days) Tage zurück.")
            }
            Section {
                TextField("z. B. „nur die Hälfte gefressen“", text: $note, axis: .vertical)
                    .lineLimit(1...5)
            } header: { Text("Notiz") }
            Section {
                Button("Eintrag löschen", role: .destructive) { confirmsDelete = true }
                    .buttonStyle(.destructiveText)
            }
        }
    }

    /// „Mittwoch, 11. November · laut Plan 18:00“
    private func subtitle(_ c: Care) -> String {
        let day = c.day.map { $0 == .today ? String(localized: "Heute") : $0 == Day.today.adding(days: -1) ? String(localized: "Gestern") : $0.longText }
        let plan = c.slot.isEmpty ? (c.what == Care.feed ? String(localized: "zusätzlich") : nil) : String(localized: "laut Plan \(Clock.slot(c.slot))")
        return [day, plan].compactMap { $0 }.joined(separator: " · ")
    }

    static var range: ClosedRange<Date> {
        Calendar.gregorianLocal.startOfDay(for: Date().addingTimeInterval(-Double(CareAddSheet.days) * 86400))...Date()
    }

    /// Der gewählte Zeitpunkt auf die Minute, in ms.
    private func newAt(_ c: Care) -> Double {
        (time.timeIntervalSince1970 / 60).rounded(.down) * 60_000
    }

    private func sameMinute(_ a: Double, _ b: Double) -> Bool { Int(a / 60_000) == Int(b / 60_000) }

    private func changed(_ c: Care) -> Bool {
        !sameMinute(newAt(c), c.at) || note.trimmingCharacters(in: .whitespacesAndNewlines) != c.note
    }

    private func save(_ c: Care) {
        let at = sameMinute(newAt(c), c.at) ? c.atDate : Date(timeIntervalSince1970: newAt(c) / 1000)
        store.move(c, to: at, note: note.trimmingCharacters(in: .whitespacesAndNewlines))
        dismiss()
    }
}

/// Eine Liste der Versorgung: die heutigen Fütterungen (Zeile „Füttern“ ohne Plan) oder der Verlauf der letzten 14 Tage
/// (Kopf des Tagesplans). Jeder Eintrag öffnet das Detailblatt.
struct CareLogSheet: View {
    enum Mode: Identifiable { case feedsToday, history; var id: Self { self } }

    @Environment(DogStore.self) private var store
    @Environment(Dogs.self) private var dogs
    @Environment(Account.self) private var account
    @Environment(\.dismiss) private var dismiss
    let mode: Mode
    @State private var detail: CareRef?
    @State private var adds = false

    var body: some View {
        let groups = mode == .feedsToday
            ? CareLog.grouped(store.cares, days: 1, what: Care.feed)
            : CareLog.grouped(store.cares)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text(mode == .feedsToday ? String(localized: "Heute gefüttert") : String(localized: "Verlauf"))
                        .font(.display(34)).foregroundStyle(Palette.ink)
                    Text(mode == .feedsToday ? String(localized: "Antippen zeigt Einzelheiten – dort lässt sich ein Eintrag auch ändern oder löschen.")
                                             : String(localized: "Fütterungen und Gaben von \(dogs.name(of: store)) der letzten 14 Tage."))
                        .font(.subheadline).foregroundStyle(Palette.ink2)
                    Button { adds = true } label: { Label("Vergessen? Nachtragen", icon: "plus") }
                        .buttonStyle(.textLink)
                    if groups.isEmpty {
                        Text(mode == .feedsToday ? String(localized: "Heute noch nicht gefüttert.") : String(localized: "Noch nichts eingetragen."))
                            .font(.body).foregroundStyle(Palette.ink2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    }
                    ForEach(groups, id: \.day) { g in
                        VStack(alignment: .leading, spacing: 8) {
                            if mode == .history {
                                Text(header(g.day)).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.ink2)
                                    .accessibilityAddTraits(.isHeader)
                                    .padding(.leading, 4)
                            }
                            VStack(spacing: 0) {
                                ForEach(g.cares, id: \.id) { c in
                                    Button { detail = CareRef(store: store, care: c.id) } label: { row(c) }
                                        .buttonStyle(.plain)
                                    if c.id != g.cares.last?.id { Divider().overlay(Palette.line).padding(.leading, 52) }
                                }
                            }
                            .padding(.horizontal, 14).padding(.vertical, 4)
                            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20).padding(.vertical, 16)
            }
            .background(Palette.paper)
            // Die große Überschrift steht im Inhalt – in der Leiste nur „Fertig“, sonst stünde sie doppelt da.
            .glassBar {
                BarTextItem(title: String(localized: "Fertig")) { dismiss() }
            }
            .sheet(item: $detail) { r in
                CareDetailSheet(careID: r.care).environment(r.store)
            }
            .sheet(isPresented: $adds) { CareAddSheet() }
        }
        .tint(Palette.accentText)
    }

    private func header(_ d: Day) -> String {
        d == .today ? String(localized: "Heute") : d == Day.today.adding(days: -1) ? String(localized: "Gestern") : d.longText
    }

    private func row(_ c: Care) -> some View {
        let who: String? = switch CareCheck.who(c, store: store, account: account) {
        case .other(let name): name
        case .me: String(localized: "du")
        case .nobody: nil
        }
        let line = [Clock.text(c.atDate), who, c.note.isEmpty ? nil : c.note].compactMap { $0 }.joined(separator: " · ")
        return HStack(spacing: 12) {
            ZStack {
                Circle().fill(Palette.soft)
                LineIcon(c.what == Care.med ? "tablette" : "napf", size: 18).foregroundStyle(Palette.accent)
            }
            .frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 1) {
                Text(CareCheck.title(c, store: store)).font(.body.weight(.semibold)).foregroundStyle(Palette.ink).lineLimit(1)
                Text(line).font(.subheadline).foregroundStyle(Palette.ink2).lineLimit(2)
            }
            Spacer(minLength: 8)
            LineIcon("chevron-rechts", size: 16).foregroundStyle(Palette.ink3)
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Öffnet die Einzelheiten")
    }
}

/// „Gefüttert · Rückgängig“ unten über der Leiste, sechs Sekunden lang. Rückgängig löscht den Eintrag sofort; weil der
/// Abgleich bei Versorgung so lange wartet, erfährt das Rudel von einem schnellen Rückgängig nichts.
struct CareUndoBar: View {
    let undo: CareUndo
    let onUndo: () -> Void
    let dismiss: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    var body: some View {
        let big = typeSize.isAccessibilitySize
        let shape = RoundedRectangle(cornerRadius: big ? 24 : 40, style: .continuous)
        let layout = big ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            HStack(spacing: 12) {
                LineIcon("haken", size: 18).foregroundStyle(Palette.accent)
                    .accessibilityHidden(true)
                Text(undo.text).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !big { Spacer(minLength: 8) }
            Button("Rückgängig", action: onUndo)
                .buttonStyle(.textLink)
                .padding(.horizontal, 14)
        }
        .padding(.leading, 18).padding(.trailing, 6).padding(.vertical, big ? 10 : 0)
        .frame(maxWidth: big ? .infinity : 440, alignment: .leading)
        .background(Palette.surface, in: shape)
        .overlay(shape.strokeBorder(Palette.line))
        .shadow(color: .black.opacity(0.12), radius: 18, y: 8)
        .padding(.horizontal, 16)
        .gesture(DragGesture(minimumDistance: 8).onEnded { if $0.translation.height > 0 { dismiss() } })
        .accessibilityElement(children: .contain)
        .task(id: undo.id) {
            // VoiceOver: ansagen und länger stehen lassen, damit man „Rückgängig“ auch erreicht.
            if voiceOver {
                AccessibilityNotification.Announcement(String(localized: "\(undo.text). Rückgängig ist unten möglich.")).post()
            }
            try? await Task.sleep(for: .seconds(voiceOver ? CareUndo.seconds * 5 : CareUndo.seconds))
            dismiss()
        }
    }
}
