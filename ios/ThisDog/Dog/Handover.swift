import SwiftUI

/// Die Übergabe: Besitzer:innen schreiben auf, was Hundesitter:innen wissen müssen; Hundesitter:innen lesen es.
struct HandoverSheet: View {
    @Environment(DogStore.self) private var store
    @Environment(Account.self) private var account

    var body: some View {
        if account.isOwner(of: store) { HandoverEditor() } else { HandoverReader() }
    }
}

/// Mahlzeiten mit Uhrzeit und Menge, darunter die Felder als freier Text. Die Mahlzeiten stehen danach in
/// „Heute“ zum Abhaken. Ihre Reihenfolge bleibt beim Sichern, wie sie ist: Die Kennungen des Abhakens hängen an
/// der Stelle in der Liste, und was heute schon abgehakt ist, soll abgehakt bleiben.
struct HandoverEditor: View {
    @Environment(DogStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var draft = Handover()
    @State private var opened: Handover?
    @State private var confirmsDiscard = false

    private var hasChanges: Bool { opened.map { $0 != draft } ?? false }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(draft.meals.indices, id: \.self) { i in
                        HStack(spacing: 12) {
                            DatePicker("Uhrzeit", selection: timeBinding(i), displayedComponents: .hourAndMinute)
                                .labelsHidden()
                            TextField("Menge, z. B. 120 g Trockenfutter", text: amountBinding(i))
                        }
                    }
                    .onDelete { draft.meals.remove(atOffsets: $0) }
                    Button { addMeal() } label: { Label("Mahlzeit hinzufügen", icon: "plus") }
                } header: { Text("Mahlzeiten") } footer: {
                    Text("Jede Mahlzeit steht auf der Startseite unter „Heute“ zum Abhaken – für alle im Rudel.")
                }
                ForEach(Handover.fields, id: \.title) { f in
                    Section(f.title) {
                        TextField(f.prompt, text: field(f.key), axis: .vertical).lineLimit(2...8)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.paper)
            .glassBar(String(localized: "Übergabe")) {
                BarTextItem(title: String(localized: "Abbrechen"), cancel: true) { if hasChanges { confirmsDiscard = true } else { dismiss() } }
                BarTextItem(title: String(localized: "Sichern")) { save() }
            }
            .onAppear { if opened == nil { draft = store.handover; opened = draft } }
        }
        .tint(Palette.accentText)
        .discardGuard(hasChanges: hasChanges, confirm: $confirmsDiscard, save: { save(); return true }) { dismiss() }
    }

    private func field(_ key: WritableKeyPath<Handover, String>) -> Binding<String> {
        Binding(get: { draft[keyPath: key] }, set: { draft[keyPath: key] = $0 })
    }

    /// Über die Stelle, nicht direkt ins Feld: Nach dem Löschen einer Mahlzeit fragt SwiftUI sonst noch eine Stelle ab, die es nicht mehr gibt.
    private func amountBinding(_ i: Int) -> Binding<String> {
        Binding(get: { draft.meals.indices.contains(i) ? draft.meals[i].amount : "" },
                set: { if draft.meals.indices.contains(i) { draft.meals[i].amount = $0 } })
    }

    private func timeBinding(_ i: Int) -> Binding<Date> {
        Binding(get: {
            guard draft.meals.indices.contains(i), let (h, m) = SystemCalendar.clock(draft.meals[i].time) else { return Self.at(7, 0) }
            return Self.at(h, m)
        }, set: { d in
            guard draft.meals.indices.contains(i) else { return }
            draft.meals[i].time = Self.clock(d)
        })
    }

    /// Die nächste Mahlzeit sechs Stunden nach der letzten, die erste um sieben.
    private func addMeal() {
        let last = draft.meals.last.flatMap { SystemCalendar.clock($0.time) }
        let h = last.map { min(22, $0.0 + 6) } ?? 7
        draft.meals.append(Meal(time: String(format: "%02d:%02d", h, last?.1 ?? 0), amount: draft.meals.last?.amount ?? ""))
    }

    static func at(_ h: Int, _ m: Int) -> Date { Calendar.gregorianLocal.date(bySettingHour: h, minute: m, second: 0, of: Date()) ?? Date() }
    static func clock(_ d: Date) -> String {
        let c = Calendar.gregorianLocal.dateComponents([.hour, .minute], from: d)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    private func save() {
        var h = draft
        for f in Handover.fields { h[keyPath: f.key] = h[keyPath: f.key].trimmingCharacters(in: .whitespacesAndNewlines) }
        for i in h.meals.indices { h.meals[i].amount = h.meals[i].amount.trimmingCharacters(in: .whitespacesAndNewlines) }
        if h != store.handover { store.save(h) }
        dismiss()
    }
}

/// Für Hundesitter:innen: die Übergabe zum Lesen, ohne Felder zum Tippen.
struct HandoverReader: View {
    @Environment(DogStore.self) private var store
    @Environment(Dogs.self) private var dogs
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let h = store.handover
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text("Übergabe für \(dogs.name(of: store))").font(.display(30)).foregroundStyle(Palette.ink)
                    if h.isEmpty {
                        Text("Noch ist nichts eingetragen. Die Besitzer:innen schreiben hier auf, was du über Futter, Tagesablauf und Wohnung wissen musst.")
                            .font(.body).foregroundStyle(Palette.ink2)
                    }
                    if !h.meals.isEmpty {
                        block(String(localized: "Mahlzeiten")) {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(Array(h.meals.enumerated().sorted { $0.element.time < $1.element.time }), id: \.offset) { _, m in
                                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                                        Text(m.time).font(.body.weight(.semibold)).monospacedDigit().foregroundStyle(Palette.ink)
                                        Text(m.amount).font(.body).foregroundStyle(Palette.ink)
                                    }
                                }
                            }
                        }
                    }
                    ForEach(Handover.fields, id: \.title) { f in
                        let text = h[keyPath: f.key]
                        if !text.isEmpty {
                            block(f.title) { Text(text).font(.body).foregroundStyle(Palette.ink).textSelection(.enabled) }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20).padding(.vertical, 16)
            }
            .background(Palette.paper)
            .glassBar(String(localized: "Übergabe")) {
                BarTextItem(title: String(localized: "Fertig")) { dismiss() }
            }
        }
        .tint(Palette.accentText)
    }

    private func block(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.footnote.weight(.semibold)).foregroundStyle(Palette.ink2)
            content().fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}
