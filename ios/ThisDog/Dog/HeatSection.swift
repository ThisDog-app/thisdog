import SwiftUI

/// Läufigkeit (nur Hündinnen): „Beginnt heute“ und „Ist vorbei“ mit einem Tipp, darunter die bisherigen und wann die
/// nächste zu erwarten ist. Die Vorhersage steht auch im Kalender – praktisch für Hundeschule, Urlaub und Hundezone.
struct HeatSection: View {
    @Environment(DogStore.self) private var store
    @State private var editing: HeatCycle?

    var body: some View {
        let list = store.heats.sorted { $0.from > $1.from }
        let running = list.first { $0.isRunning }
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Läufigkeit").font(.display(22, weight: .semibold)).foregroundStyle(Palette.ink)
                Spacer(minLength: 8)
                Button { editing = HeatCycle(from: Day.today.iso) } label: { LineIcon("plus", size: 20) }
                    .buttonStyle(.symbol)
                    .accessibilityLabel("Läufigkeit nachtragen")
            }
            VStack(alignment: .leading, spacing: 10) {
                Text(statusLine(running: running, list: list)).font(.subheadline).foregroundStyle(Palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                if var r = running {
                    Button {
                        r.to = max(r.from, Day.today.iso)
                        withAnimation(.snappy) { store.save(r) }
                    } label: { Text("Ist vorbei") }
                        .buttonStyle(.confirm)
                } else {
                    Button {
                        withAnimation(.snappy) { store.save(HeatCycle(from: Day.today.iso)) }
                    } label: { Text("Beginnt heute") }
                        .buttonStyle(.secondary)
                }
            }
            .sensoryFeedback(.success, trigger: running?.id)
            if !list.isEmpty {
                VStack(spacing: 0) {
                    ForEach(list) { c in
                        Button { editing = c } label: { row(c) }.buttonStyle(.plain)
                        if c.id != list.last?.id { Divider().overlay(Palette.line).padding(.leading, 16) }
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 4)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            }
        }
        .sheet(item: $editing) { HeatEditor(cycle: $0) }
    }

    private func statusLine(running: HeatCycle?, list: [HeatCycle]) -> String {
        if let r = running, let a = r.fromDay {
            let n = a.days(until: .today)
            return n <= 0 ? String(localized: "Läuft seit heute.") : n == 1 ? String(localized: "Läuft seit gestern.") : String(localized: "Läuft seit \(n) Tagen, etwa \(HeatForecast.duration(store.heats)) Tage sind üblich.")
        }
        guard let next = HeatForecast.next(store.heats) else {
            return String(localized: "Tipp auf „Beginnt heute“, wenn es losgeht. Nach zwei Läufigkeiten sagt ThisDog die nächste voraus.")
        }
        let n = Day.today.days(until: next.from)
        let basis = list.count < 2 ? String(localized: " (geschätzt, nach einem halben Jahr)") : ""
        if n == -1 { return String(localized: "Die nächste wäre seit gestern fällig\(basis).") }
        if n < 0 { return String(localized: "Die nächste wäre seit \(-n) Tagen fällig\(basis).") }
        if n == 0 { return String(localized: "Die nächste ist ab heute zu erwarten\(basis).") }
        if n == 1 { return String(localized: "Die nächste ist ab morgen zu erwarten\(basis).") }
        return String(localized: "Die nächste ist ab \(next.from.shortText) zu erwarten, in \(n) Tagen\(basis).")
    }

    private func row(_ c: HeatCycle) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(range(c)).font(.body.weight(.semibold)).foregroundStyle(Palette.ink)
                if !c.notes.isEmpty { Text(c.notes).font(.subheadline).foregroundStyle(Palette.ink2).lineLimit(2) }
            }
            Spacer()
            if let a = c.fromDay {
                let days = a.days(until: c.toDay ?? .today)
                Text(c.isRunning ? String(localized: "läuft") : Wording.count(max(days, 1), String(localized: "Tag"), String(localized: "Tage")))
                    .font(.subheadline).foregroundStyle(Palette.ink2)
            }
        }
        .padding(.vertical, 11)
        .contentShape(Rectangle())
    }

    private func range(_ c: HeatCycle) -> String {
        let a = c.fromDay?.shortText ?? c.from
        guard let b = c.toDay else { return String(localized: "seit \(a)") }
        return "\(a) – \(b.shortText)"
    }
}

/// Eine Läufigkeit nachtragen oder ändern.
struct HeatEditor: View {
    @Environment(DogStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let cycle: HeatCycle
    @State private var from = Date()
    @State private var ended = false
    @State private var to = Date()
    @State private var notes = ""
    @State private var confirmsDelete = false
    @State private var opened: [String]?
    @State private var confirmsDiscard = false

    private var snapshot: [String] { [Day(date: from).iso, String(ended), ended ? Day(date: to).iso : "", notes] }
    private var hasChanges: Bool { opened.map { $0 != snapshot } ?? false }

    private var isNew: Bool { !store.heats.contains { $0.id == cycle.id } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("Beginn", selection: $from, in: ...Date(), displayedComponents: .date)
                    Toggle("Ist vorbei", isOn: $ended.animation())
                    if ended { DatePicker("Ende", selection: $to, in: from...max(from, Date()), displayedComponents: .date) }
                }
                Section { TextField("Notiz, z. B. stark, ruhig, scheinträchtig", text: $notes, axis: .vertical).lineLimit(2...5) }
                if !isNew { Section { Button("Löschen", role: .destructive) { confirmsDelete = true }.foregroundStyle(Palette.danger) } }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.paper)
            .glassBar(String(localized: "Läufigkeit")) {
                BarTextItem(title: String(localized: "Abbrechen"), cancel: true) { if hasChanges { confirmsDiscard = true } else { dismiss() } }
                BarTextItem(title: String(localized: "Sichern"), icon: "haken") { save() }
            }
            .confirmationDialog("Eintrag löschen?", isPresented: $confirmsDelete, titleVisibility: .visible) {
                Button("Löschen", role: .destructive) { store.deleteHeat(id: cycle.id); dismiss() }
            }
            .onAppear {
                guard opened == nil else { return }
                from = cycle.fromDay?.date ?? Date()
                ended = cycle.toDay != nil
                to = cycle.toDay?.date ?? Date()
                notes = cycle.notes
                opened = snapshot
            }
        }
        .tint(Palette.accentText)
        .discardGuard(hasChanges: hasChanges, confirm: $confirmsDiscard, save: { save(); return true }) { dismiss() }
        .presentationDetents([.medium, .large])
    }

    private func save() {
        var c = cycle
        c.from = Day(date: from).iso
        c.to = ended ? max(Day(date: to), Day(date: from)).iso : ""
        c.notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        store.save(c)
        dismiss()
    }
}
