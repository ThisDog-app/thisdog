import SwiftUI

/// Füttern oder eine Gabe nachtragen – wer es vergessen hat abzuhaken, trägt es mit Tag und Uhrzeit ein. Bis 14 Tage
/// zurück, wie der Verlauf. Ist die Mahlzeit laut Plan an dem Tag schon abgehakt, zählt es als zusätzliches Füttern.
struct CareAddSheet: View {
    @Environment(Dogs.self) private var dogs
    @Environment(Account.self) private var account
    @Environment(\.dismiss) private var dismiss

    @State private var dogID = ""
    @State private var what = Care.feed
    @State private var meal = ""
    @State private var medID = ""
    @State private var slot = ""
    @State private var at = Date()
    @State private var note = ""
    @State private var confirmsDiscard = false

    /// So weit reicht der Verlauf zurück – und damit das Nachtragen.
    static let days = 14

    private var store: DogStore { dogs.store(id: dogID) ?? dogs.active }
    private var meds: [Medication] { store.meds.filter { $0.runs(on: Day(date: at)) } }
    private var med: Medication? { meds.first { $0.id == medID } }
    private var hasChanges: Bool { !note.isEmpty || abs(at.timeIntervalSinceNow) > 120 }
    private var range: ClosedRange<Date> {
        let start = Calendar.gregorianLocal.startOfDay(for: Date().addingTimeInterval(-Double(Self.days) * 86400))
        return start...Date()
    }

    var body: some View {
        NavigationStack {
            Form {
                if dogs.hasSeveral {
                    Section {
                        Picker("Hund", selection: $dogID) {
                            ForEach(dogs.stores) { s in Text(dogs.name(of: s)).tag(s.id) }
                        }
                    }
                }
                Section {
                    Picker("Was", selection: $what) {
                        Text("Gefüttert").tag(Care.feed)
                        Text("Medikament gegeben").tag(Care.med)
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
                Section {
                    DatePicker("Wann", selection: $at, in: range, displayedComponents: [.date, .hourAndMinute])
                    if what == Care.feed, !store.handover.meals.isEmpty {
                        Picker("Mahlzeit", selection: $meal) {
                            Text("Zusätzlich").tag("")
                            ForEach(store.handover.meals, id: \.self) { m in
                                Text([Clock.slot(m.time), m.amount].filter { !$0.isEmpty }.joined(separator: " · ")).tag(m.time)
                            }
                        }
                    }
                    if what == Care.med {
                        if meds.isEmpty {
                            Text("An diesem Tag läuft kein Medikament.").foregroundStyle(Palette.ink2)
                        } else {
                            Picker("Medikament", selection: $medID) {
                                ForEach(meds, id: \.id) { m in Text(m.label).tag(m.id) }
                            }
                            if let med, !med.times.isEmpty {
                                Picker("Gabe", selection: $slot) {
                                    ForEach(med.times, id: \.self) { t in Text(Clock.slot(t)).tag(t) }
                                }
                            }
                        }
                    }
                } footer: {
                    Text("Bis \(Self.days) Tage zurück. Alle im Rudel sehen den Eintrag mit deinem Namen.")
                }
                Section {
                    TextField("z. B. „nur die Hälfte gefressen“", text: $note, axis: .vertical).lineLimit(1...4)
                } header: { Text("Notiz") }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.paper)
            .glassBar(what == Care.med ? String(localized: "Gabe nachtragen") : String(localized: "Füttern nachtragen")) {
                BarTextItem(title: String(localized: "Abbrechen"), cancel: true) { if hasChanges { confirmsDiscard = true } else { dismiss() } }
                BarTextItem(title: String(localized: "Eintragen"), disabled: !canSave, icon: "haken") { save() }
            }
            .onAppear {
                if dogID.isEmpty { dogID = dogs.active.id }
                pickDefaults()
            }
            .onChange(of: what) { pickDefaults() }
            .onChange(of: dogID) { meal = ""; medID = ""; pickDefaults() }
            .onChange(of: medID) { slot = med?.times.min { distance($0) < distance($1) } ?? "" }
        }
        .tint(Palette.accentText)
        .discardGuard(hasChanges: hasChanges, confirm: $confirmsDiscard, save: {
            guard canSave else { return false }
            save()
            return true
        }) { dismiss() }
    }

    private var canSave: Bool { what == Care.feed || med != nil }

    /// Vorschlag: die Mahlzeit bzw. Gabe, deren Uhrzeit am nächsten liegt.
    private func pickDefaults() {
        if what == Care.feed, meal.isEmpty, let m = store.handover.meals.min(by: { distance($0.time) < distance($1.time) }), distance(m.time) < 3 * 3600 {
            meal = m.time
        }
        if what == Care.med, med == nil { medID = meds.first?.id ?? "" }
    }

    /// Wie weit die Uhrzeit „HH:mm“ von der gewählten Zeit entfernt ist, in Sekunden.
    private func distance(_ clock: String) -> Double {
        guard let (h, m) = SystemCalendar.clock(clock),
              let d = Calendar.gregorianLocal.date(bySettingHour: h, minute: m, second: 0, of: at) else { return .infinity }
        return abs(d.timeIntervalSince(at))
    }

    /// „08:05“ – die Form der Uhrzeiten im Plan.
    static func hhmm(_ d: Date) -> String {
        let c = Calendar.gregorianLocal.dateComponents([.hour, .minute], from: d)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    private func save() {
        let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if what == Care.med, let med {
            store.addCare(at: at, what: Care.med, med: med.id, slot: slot.isEmpty ? Self.hhmm(at) : slot, note: text)
        } else {
            store.addCare(at: at, what: Care.feed, meal: meal, note: text)
        }
        dismiss()
    }
}
