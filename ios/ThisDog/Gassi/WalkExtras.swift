import SwiftUI

/// Mit mehreren Hunden vor dem Start: Wer kommt mit? Die Wahl bleibt bis zur nächsten Runde gemerkt; ohne Wahl
/// (oder wenn ein gemerkter Hund nicht mehr da ist) geht der gewählte Hund mit.
struct AlongPicker: View {
    @Environment(Dogs.self) private var dogs
    static let savedKey = "gassiHunde"
    @AppStorage(AlongPicker.savedKey) private var saved = ""

    /// Die Hunde, die mitgehen – mindestens einer.
    static func chosen(_ dogs: Dogs, saved: String) -> [DogStore] {
        let ids = Set(saved.split(separator: ",").map(String.init))
        let list = dogs.stores.filter { ids.contains($0.id) }
        return list.isEmpty ? [dogs.active] : list
    }

    var body: some View {
        if dogs.hasSeveral {
            let chosen = Self.chosen(dogs, saved: saved)
            HStack(spacing: 8) {
                Text("Wer kommt mit?").font(.footnote.weight(.semibold)).foregroundStyle(Palette.ink2).fixedSize()
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(dogs.stores) { s in
                            let on = chosen.contains { $0 === s }
                            Button {
                                var next = chosen.map(\.id)
                                if on { if next.count > 1 { next.removeAll { $0 == s.id } } } else { next.append(s.id) }
                                withAnimation(.snappy) { saved = next.joined(separator: ",") }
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
            .sensoryFeedback(.selection, trigger: saved)
        }
    }
}

/// Unterwegs: vier Buttons für das, was man später wissen will – in der Tierarztpraxis oder beim nächsten Mal.
struct MarkButtons: View {
    @Environment(WalkRecorder.self) private var recorder

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            buttons
            // Sichtbar statt nur per langem Druck: Ein Fehltipp („Erbrochen“) landet sonst im Tagebuch-Vorschlag.
            if let last = recorder.marks.last, let kind = WalkMark.kinds.first(where: { $0.key == last.k }) {
                Button {
                    withAnimation(.snappy) { recorder.unmark() }
                } label: {
                    Label(String(localized: "„\(kind.title)“ zurücknehmen"), icon: "kreuz")
                }
                .buttonStyle(.textLink(.footnote.weight(.semibold)))
                .accessibilityHint(String(localized: "Nimmt die letzte Markierung zurück."))
            }
        }
        .animation(.snappy, value: recorder.marks.count)
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            ForEach(WalkMark.kinds, id: \.key) { k in
                let n = recorder.marks.filter { $0.k == k.key }.count
                Button { recorder.mark(k.key) } label: {
                    VStack(spacing: 2) {
                        LineIcon(Self.icon(k.key), size: 22)
                        Text(n > 0 ? "\(k.title) \(n)" : k.title).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .foregroundStyle(n > 0 ? Palette.accentText : Palette.ink)
                    .background(n > 0 ? Palette.soft : Palette.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(n > 0 ? String(localized: "\(k.title), bisher \(n)") : k.title)
                .accessibilityAction(named: String(localized: "Letzte Markierung zurücknehmen")) { recorder.unmark() }
            }
        }
        .contextMenu {
            if !recorder.marks.isEmpty {
                Button("Letzte Markierung zurücknehmen", menuIcon: "kreuz") { recorder.unmark() }
            }
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: recorder.marks.count) { old, new in new > old }
    }

    static func icon(_ k: String) -> String {
        switch k {
        case "pipi": "tropfen"
        case "kot": "beutel"
        case "erbrochen": "warnung"
        default: "ausruf"
        }
    }
}

/// In der Zusammenfassung und im Rundendetail: wie oft was, mit Uhrzeiten. Erbrochen und Durchfall gehen mit einem
/// Tipp ins Gesundheitstagebuch – mit Tag und Uhrzeit, damit die Tierarztpraxis den Verlauf sieht.
struct MarkSummary: View {
    let walk: Walk
    /// Der Hund, in dessen Tagebuch es geht.
    let store: DogStore
    /// Hundesitter:innen mit „Nur das Nötige“ schreiben kein Tagebuch.
    var diary = true

    var body: some View {
        let list = walk.markSummary
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(list, id: \.key) { m in
                    HStack(alignment: .center, spacing: 10) {
                        LineIcon(MarkButtons.icon(m.key), size: 20).foregroundStyle(Palette.accent)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(m.times.count == 1 ? m.title : "\(m.title) \(m.times.count)×").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.ink)
                            Text(m.times.map { $0.formatted(date: .omitted, time: .shortened) }.joined(separator: ", "))
                                .font(.footnote).foregroundStyle(Palette.ink2)
                        }
                        Spacer(minLength: 8)
                        if diary, WalkMark.health.contains(m.key), let first = m.times.first {
                            if inDiary(m.title, first) {
                                Label("Im Tagebuch", icon: "haken").font(.footnote.weight(.semibold)).foregroundStyle(Palette.ink2)
                            } else {
                                Button { toDiary(m.title, first) } label: {
                                    Label("Ins Tagebuch", icon: "plus")
                                }
                                .buttonStyle(.level(.secondary, small: true))
                            }
                        }
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private static func clock(_ d: Date) -> String {
        let c = Calendar.gregorianLocal.dateComponents([.hour, .minute], from: d)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    private func inDiary(_ tag: String, _ at: Date) -> Bool {
        store.notes.contains { $0.d == Day(date: at).iso && $0.time == Self.clock(at) && $0.tags.contains(tag) }
    }

    private func toDiary(_ tag: String, _ at: Date) {
        var n = HealthNote(d: Day(date: at).iso)
        n.time = Self.clock(at)
        n.tags = [tag]
        n.text = String(localized: "Unterwegs auf der Runde.")
        withAnimation(.snappy) { store.save(n) }
    }
}

/// Eine Runde nachtragen, die nicht aufgezeichnet wurde: Tag, Beginn, Dauer, auf Wunsch Strecke und Notiz.
struct ManualWalkSheet: View {
    @Environment(Dogs.self) private var dogs
    @Environment(\.dismiss) private var dismiss
    @State private var start = Date().addingTimeInterval(-3600)
    @State private var minutes = 30
    @State private var km = ""
    @State private var notes = ""
    @State private var along: Set<String> = []
    @State private var confirmDiscard = false
    @State private var problem: String?

    /// Wie auf Android: eine Minute bis ein Tag.
    nonisolated static let minutes = 1...1440

    private var hasChanges: Bool { !km.isEmpty || !notes.isEmpty || minutes != 30 }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("Beginn", selection: $start, in: ...Date(), displayedComponents: [.date, .hourAndMinute])
                    DurationPicker(minutes: $minutes)
                    LabeledContent("Strecke") {
                        TextField("km, optional", text: $km).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    }
                } footer: {
                    if let problem { Text(problem).foregroundStyle(Palette.danger) }
                }
                Section { TextField("Notiz", text: $notes, axis: .vertical).lineLimit(1...4) }
                if dogs.hasSeveral {
                    Section("Wer war dabei?") {
                        ForEach(dogs.stores) { s in
                            Toggle(dogs.name(of: s), isOn: Binding(get: { along.contains(s.id) }, set: { on in
                                if on { along.insert(s.id) } else if along.count > 1 { along.remove(s.id) }
                            }))
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.paper)
            .glassBar(String(localized: "Runde nachtragen")) {
                BarTextItem(title: String(localized: "Abbrechen"), cancel: true) { if hasChanges { confirmDiscard = true } else { dismiss() } }
                BarTextItem(title: String(localized: "Sichern"), icon: "haken") { _ = save() }
            }
            .onAppear { if along.isEmpty { along = [dogs.active.id] } }
        }
        .discardGuard(hasChanges: hasChanges, confirm: $confirmDiscard, save: { save() }) { dismiss() }
    }

    /// Die Kilometer aus dem Feld: leer heißt 0, Unlesbares oder Unmögliches `nil`.
    nonisolated static func meters(_ km: String) -> Double? {
        let t = km.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return 0 }
        guard let v = Double(t), v >= 0, v <= 100 else { return nil }
        return v * 1000
    }

    /// Was am Formular nicht stimmt – oder `nil`, wenn es sich sichern lässt.
    nonisolated static func problem(start: Date, minutes: Int, km: String, now: Date = Date()) -> String? {
        if !Self.minutes.contains(minutes) { return String(localized: "Die Dauer muss zwischen 1 Minute und 24 Stunden liegen.") }
        if start > now { return String(localized: "Eine Runde in der Zukunft lässt sich nicht nachtragen.") }
        if meters(km) == nil { return String(localized: "Die Strecke verstehe ich nicht. Gib sie in Kilometern an, z. B. 3,5.") }
        return nil
    }

    /// Eine nachgetragene Runde hat keine Strecke auf der Karte; die Kennung ist bei allen Hunden dieselbe.
    static func walk(start: Date, minutes: Int, km: String, notes: String) -> Walk {
        let meters = Self.meters(km) ?? 0
        let s = start.timeIntervalSince1970 * 1000
        return Walk(id: Walk.newID(), start: s, end: s + Double(minutes) * 60_000, seconds: Double(minutes) * 60, meters: max(0, meters),
                    path: "", notes: notes.trimmingCharacters(in: .whitespacesAndNewlines), manual: true)
    }

    /// `false`, wenn etwas nicht stimmt (der Hinweis steht dann im Formular).
    @discardableResult
    private func save() -> Bool {
        if let p = Self.problem(start: start, minutes: minutes, km: km) { withAnimation { problem = p }; return false }
        let w = Self.walk(start: start, minutes: minutes, km: km, notes: notes)
        for s in dogs.stores where along.contains(s.id) { s.save(w) }
        dismiss()
        return true
    }
}

/// Eine gespeicherte Runde nachträglich richten: Beginn, Dauer (vergessen zu beenden) und Notiz – bei jedem Hund, der dabei war.
struct EditWalkSheet: View {
    @Environment(Dogs.self) private var dogs
    @Environment(\.dismiss) private var dismiss
    let walk: Walk
    var onSave: (Walk) -> Void = { _ in }
    @State private var start: Date
    @State private var minutes: Int
    @State private var notes: String
    /// Nur bei nachgetragenen Runden: Eine aufgezeichnete Strecke misst das Telefon, die bleibt.
    @State private var km: String
    @State private var problem: String?
    @State private var confirmDiscard = false

    init(walk: Walk, onSave: @escaping (Walk) -> Void = { _ in }) {
        self.walk = walk
        self.onSave = onSave
        _start = State(initialValue: walk.startDate)
        _minutes = State(initialValue: max(1, min(1440, Int((walk.seconds / 60).rounded()))))
        _notes = State(initialValue: walk.notes)
        _km = State(initialValue: walk.meters > 0 ? Self.kmText(walk.meters) : "")
    }

    /// „3,5“ – so, wie man es eintippen würde.
    static func kmText(_ meters: Double) -> String {
        let v = (meters / 100).rounded() / 10
        let s = v == v.rounded() ? String(Int(v)) : String(v)
        return AppLocale.isGerman ? s.replacingOccurrences(of: ".", with: ",") : s
    }

    private var kmChanged: Bool { walk.manual && (ManualWalkSheet.meters(km) ?? -1) != (walk.meters > 0 ? (ManualWalkSheet.meters(Self.kmText(walk.meters)) ?? 0) : 0) }

    private var hasChanges: Bool {
        abs(start.timeIntervalSince(walk.startDate)) >= 60 || minutes != Int((walk.seconds / 60).rounded()) || notes != walk.notes || kmChanged
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("Beginn", selection: $start, in: ...Date(), displayedComponents: [.date, .hourAndMinute])
                    DurationPicker(minutes: $minutes)
                    if walk.manual {
                        LabeledContent("Strecke") {
                            TextField("km, optional", text: $km).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                        }
                    }
                } footer: {
                    if let problem { Text(problem).foregroundStyle(Palette.danger) }
                    else { Text(walk.manual ? "" : String(localized: "Zu spät gestartet? Beginn früher setzen und die Dauer verlängern. Die Strecke auf der Karte bleibt, wie sie aufgezeichnet wurde.")) }
                }
                Section { TextField("Notiz", text: $notes, axis: .vertical).lineLimit(1...4) }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.paper)
            .glassBar(String(localized: "Runde bearbeiten")) {
                BarTextItem(title: String(localized: "Abbrechen"), cancel: true) { if hasChanges { confirmDiscard = true } else { dismiss() } }
                BarTextItem(title: String(localized: "Sichern"), disabled: !hasChanges, icon: "haken") { save() }
            }
        }
        .discardGuard(hasChanges: hasChanges, confirm: $confirmDiscard, save: { save(); return true }) { dismiss() }
    }

    private func save() {
        if walk.manual, ManualWalkSheet.meters(km) == nil {
            withAnimation { problem = String(localized: "Die Strecke verstehe ich nicht. Gib sie in Kilometern an, z. B. 3,5.") }
            return
        }
        var edited = walk
        if walk.manual { edited.meters = ManualWalkSheet.meters(km) ?? walk.meters }
        edited.start = start.timeIntervalSince1970 * 1000
        edited.seconds = Double(minutes) * 60
        // Ohne Pausen bekannt: Das Ende rückt um so viel wie die Dauer.
        edited.end = max(edited.start + edited.seconds * 1000, edited.start + (walk.end - walk.start) + (edited.seconds - walk.seconds) * 1000)
        edited.notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        // Die Runde, wie sie jetzt im Speicher liegt, bei jedem Hund – was ein anderes Gerät inzwischen geändert hat, bleibt.
        for s in dogs.dogs(of: walk) {
            guard var current = s.walks.first(where: { $0.id == walk.id }) else { continue }
            current.start = edited.start
            current.end = edited.end
            current.seconds = edited.seconds
            current.notes = edited.notes
            current.meters = edited.meters
            s.save(current)
        }
        onSave(edited)
        dismiss()
    }
}

/// Dauer in Stunden und Minuten, statt 18-mal auf ein Plus zu tippen.
struct DurationPicker: View {
    @Binding var minutes: Int

    var body: some View {
        LabeledContent("Dauer") {
            HStack(spacing: 0) {
                Picker(String(localized: "Stunden"), selection: Binding(get: { minutes / 60 }, set: { minutes = clamp($0 * 60 + minutes % 60) })) {
                    ForEach(0...24, id: \.self) { Text("\($0) Std.").tag($0) }
                }
                Picker(String(localized: "Minuten"), selection: Binding(get: { minutes % 60 }, set: { minutes = clamp(minutes / 60 * 60 + $0) })) {
                    ForEach(0..<60, id: \.self) { Text("\($0) Min.").tag($0) }
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
        }
    }

    private func clamp(_ m: Int) -> Int { min(max(m, ManualWalkSheet.minutes.lowerBound), ManualWalkSheet.minutes.upperBound) }
}
