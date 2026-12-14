import SwiftUI

/// Termin anlegen oder bearbeiten. Der Termin gehört zum Hund in der Umgebung; einen neuen kann man mit mehreren
/// Hunden einem anderen geben.
struct EventEditor: View {
    @Environment(DogStore.self) private var store
    @Environment(Dogs.self) private var dogs
    @Environment(\.dismiss) private var dismiss

    /// Was der Kalender zum Bearbeiten öffnet: der Termin, der Hund, zu dem er gehört, und – beim Antippen eines
    /// Eintrags – der Tag des Vorkommens. An ihm hängen Übernahme und Kommentare; beim Anlegen gibt es ihn nicht.
    struct Target: Identifiable {
        let store: DogStore
        let event: DogEvent
        var day: Day? = nil
        var id: String { "\(store.id)|\(event.id)|\(day?.iso ?? "")" }

        /// Was der Editor zeigt: bei einer Serie das angetippte Vorkommen – einzeln geändert oder wie die Regel es vorgibt.
        @MainActor var shown: DogEvent {
            guard let day, event.rule != nil, store.event(id: event.id) != nil else { return event }
            return store.shown(event, on: day)
        }
    }

    /// Für welche Termine einer Serie eine Änderung oder ein Löschen gilt.
    enum Scope { case one, following, all }

    /// Mit mehreren Hunden der Hund für einen neuen Termin; `nil`: der aus der Umgebung.
    @State private var dogID: String?
    private var target: DogStore { dogID.flatMap(dogs.store(id:)) ?? store }

    let isNew: Bool
    /// Das angetippte Vorkommen; nur damit gibt es „Wer übernimmt?“ und Kommentare.
    let occurrence: Day?
    @State private var title: String
    @State private var allDay: Bool
    /// Beginn und Ende mit Tag und Uhrzeit; ganztägig zählen nur die Tage.
    @State private var start: Date
    @State private var end: Date
    @State private var repetition: Repetition?
    @State private var hasUntil: Bool
    @State private var until: Date
    @State private var notes: String
    @State private var confirmsDelete = false
    @State private var confirmsDiscard = false
    @State private var asksScope = false
    /// Ein angefangener Kommentar zum Vorkommen. Er gehört nicht zum Termin, geht aber genauso wenig verloren:
    /// „Sichern“ schickt ihn mit, Abbrechen und Mitteilungen fragen erst.
    @State private var comment = ""
    /// Der gespeicherte Termin bzw. die Serie: Daran hängen Übernahme, Kommentare und Löschen.
    private let original: DogEvent
    /// Was der Editor beim Öffnen zeigte – bei Serien das Vorkommen.
    private let base: DogEvent
    /// Wie der Editor aufging – zum Vergleich, ob es etwas zu verlieren gäbe.
    private let initialTimes: EventTimes
    private let initialUntil: Date

    /// `shown`: bei einem Vorkommen einer Serie, was es gerade ist (`Target.shown`); sonst der Termin selbst.
    init(event: DogEvent, isNew: Bool, occurrence: Day? = nil, shown: DogEvent? = nil) {
        original = event
        self.isNew = isNew
        self.occurrence = isNew ? nil : occurrence
        let event = shown ?? event
        base = event
        let range = EventTimes(event: event, isNew: isNew)
        initialTimes = range
        initialUntil = (event.untilDay ?? Day(date: range.start).adding(years: 1)).date
        _title = State(initialValue: event.title)
        _allDay = State(initialValue: range.allDay)
        _start = State(initialValue: range.start)
        _end = State(initialValue: range.end)
        _repetition = State(initialValue: event.rule)
        _hasUntil = State(initialValue: event.untilDay != nil)
        _until = State(initialValue: (event.untilDay ?? Day(date: range.start).adding(years: 1)).date)
        _notes = State(initialValue: event.notes)
    }

    private var startDay: Day { Day(date: start) }
    private var problem: String? {
        if allDay ? Day(date: end) < startDay : end < start { return String(localized: "Das Ende liegt vor dem Beginn.") }
        if repetition != nil, hasUntil, Day(date: until) < startDay { return String(localized: "Die Serie endet vor ihrem Beginn.") }
        return nil
    }
    /// Ein Vorkommen einer Serie: Beim Sichern und Löschen fragt der Editor, für welche Termine es gilt.
    private var isOccurrence: Bool { !isNew && original.rule != nil && occurrence != nil }
    /// Ein schon einzeln geändertes Vorkommen: Änderungen gelten nur für dieses.
    private var isMoved: Bool { isOccurrence && base.isException }
    /// Nicht das erste Vorkommen: Dann gibt es „Dieser und alle folgenden“.
    private var hasEarlier: Bool { isOccurrence && (original.startDay.map { occurrence! > $0 } ?? false) }
    /// Regel oder Ende geändert: Das ergibt für ein einzelnes Vorkommen keinen Sinn.
    private var changesRule: Bool {
        repetition != base.rule || hasUntil != (base.untilDay != nil) || (hasUntil && until != initialUntil)
    }
    private var hasChanges: Bool {
        title != base.title || notes != base.notes || repetition != base.rule
            || hasUntil != (base.untilDay != nil) || (hasUntil && until != initialUntil)
            || EventTimes(allDay: allDay, start: start, end: end) != initialTimes || dogID != nil
    }
    private var commentPending: Bool { EventTalk.isPending(comment) && !isNew && occurrence != nil }
    private var canSave: Bool { !title.trimmingCharacters(in: .whitespaces).isEmpty && problem == nil }
    private var parts: DatePickerComponents { allDay ? .date : [.date, .hourAndMinute] }

    var body: some View {
        NavigationStack {
          ScrollViewReader { proxy in
            Form {
                Section {
                    TextField("Titel, z. B. Tierarzt", text: $title)
                        .font(.body.weight(.semibold))
                }
                if dogs.hasSeveral {
                    Section {
                        if isNew {
                            Picker("Hund", selection: Binding(get: { target.id }, set: { dogID = $0 })) {
                                ForEach(dogs.stores) { s in Text(dogs.name(of: s)).tag(s.id) }
                            }
                            .pickerStyle(.menu)
                        } else {
                            LabeledContent("Hund", value: dogs.name(of: store))
                        }
                    } footer: {
                        Text("Der Termin gehört ins Rudel dieses Hundes; sehen können ihn nur die Menschen dort.")
                    }
                }
                Section {
                    Toggle("Ganztägig", isOn: $allDay.animation())
                    DatePicker("Beginn", selection: $start, displayedComponents: parts)
                        // Das Ende wandert mit: Wer den Beginn verschiebt, behält die Dauer.
                        .onChange(of: start) { old, new in end = end.addingTimeInterval(new.timeIntervalSince(old)) }
                    DatePicker("Ende", selection: $end, in: (allDay ? Calendar.gregorianLocal.startOfDay(for: start) : start)..., displayedComponents: parts)
                } footer: {
                    if let span = EventTimes.spanText(start: start, end: end, allDay: allDay) { Text(span) }
                }
                if isMoved {
                    Section {} footer: { Text("Dieser Termin wurde einzeln geändert. Änderungen gelten nur für ihn.") }
                } else {
                    Section {
                        Picker("Wiederholung", selection: $repetition.animation()) {
                            Text("Einmalig").tag(Repetition?.none)
                            ForEach(Repetition.allCases, id: \.self) { r in
                                Text(r.label).tag(Repetition?.some(r))
                            }
                        }
                        // Ein Menü statt einer Liste aller Möglichkeiten: Die meisten Termine wiederholen sich nicht.
                        .pickerStyle(.menu)
                        if repetition != nil {
                            Toggle("Endet", isOn: $hasUntil.animation())
                            if hasUntil {
                                DatePicker("Am", selection: $until, in: start..., displayedComponents: .date)
                            }
                        }
                    }
                }
                Section("Details") {
                    TextField("", text: $notes, axis: .vertical)
                        .accessibilityLabel("Details")
                        .lineLimit(3...8)
                }
                if let problem {
                    Section { Text(problem).foregroundStyle(Palette.danger) }
                }
                if !isNew, let occurrence {
                    EventTalkSections(event: original, day: occurrence, draft: $comment)
                }
                if !isNew {
                    Section {
                        Button(original.rule == nil || isOccurrence ? String(localized: "Termin löschen") : String(localized: "Serie löschen"), role: .destructive) {
                            confirmsDelete = true
                        }
                        .id("ende")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.paper)
            .glassBar(isNew ? String(localized: "Neuer Termin") : String(localized: "Termin bearbeiten")) {
                BarTextItem(title: String(localized: "Abbrechen"), cancel: true) {
                    if hasChanges || commentPending { confirmsDiscard = true } else { dismiss() }
                }
                BarTextItem(title: String(localized: "Sichern"), disabled: !canSave, icon: "haken") { sendComment(); save() }
            }
            // Termin geändert, Kommentar angefangen oder beides: Die Rückfrage sagt, was „Sichern“ dann tut.
            .discardGuard(hasChanges: hasChanges || commentPending, confirm: $confirmsDiscard,
                          wording: EventTalk.wording(eventChanged: hasChanges, commentPending: commentPending), save: {
                if hasChanges, !canSave { return false }
                sendComment()
                if hasChanges { save() } else { dismiss() }
                return true
            }) { dismiss() }
            .confirmationDialog(isOccurrence ? String(localized: "Termin in einer Serie löschen")
                                : original.rule == nil ? String(localized: "Termin löschen?") : String(localized: "Serie löschen?"),
                                isPresented: $confirmsDelete, titleVisibility: .visible) {
                if isOccurrence, let day = occurrence {
                    Button("Nur diesen Termin", role: .destructive) { store.cancelOccurrence(of: original, on: day); dismiss() }
                    if hasEarlier {
                        Button("Diesen und alle folgenden", role: .destructive) { store.deleteFollowing(of: original, from: day); dismiss() }
                    }
                    Button("Ganze Serie", role: .destructive) { store.deleteSeries(original); dismiss() }
                } else {
                    Button("Löschen", role: .destructive) {
                        if original.rule == nil { store.delete(id: original.id) } else { store.deleteSeries(original) }
                        dismiss()
                    }
                }
            } message: {
                if isOccurrence {
                    Text("„\(base.title)“ – welche Termine sollen für alle im Rudel verschwinden?")
                } else {
                    Text(original.rule == nil ? String(localized: "„\(original.title)“ wird entfernt.") : String(localized: "„\(original.title)“ wird mit allen Wiederholungen entfernt."))
                }
            }
            .confirmationDialog(String(localized: "Termin in einer Serie ändern"), isPresented: $asksScope, titleVisibility: .visible) {
                if !changesRule { Button("Nur dieser Termin") { apply(.one) } }
                if hasEarlier { Button("Dieser und alle folgenden") { apply(.following) } }
                Button("Alle Termine der Serie") { apply(.all) }
                // Kam „Sichern“ aus „Erst sichern?“, verfällt mit dem Abbrechen das Ziel der Mitteilung.
                Button("Abbrechen", role: .cancel) { Drafts.shared.abandon() }
            } message: {
                Text("Für welche Termine sollen die Änderungen gelten?")
            }
            #if DEBUG
            // Für Bildschirmfotos der Kommentare: `-blick unten` zeigt das Ende des Formulars.
            // Für Bildschirmfotos der Rückfragen bei Serien: `-serienfrage aendern` bzw. `-serienfrage loeschen`.
            .task {
                let args = ProcessInfo.processInfo.arguments
                guard isOccurrence, let i = args.firstIndex(of: "-serienfrage"), i + 1 < args.count else { return }
                try? await Task.sleep(for: .milliseconds(600))
                if args[i + 1] == "aendern" { asksScope = true } else if args[i + 1] == "loeschen" { confirmsDelete = true }
            }
            .task { if CalendarScreen.debugAnchor == .bottom { try? await Task.sleep(for: .milliseconds(400)); proxy.scrollTo("ende", anchor: .bottom) } }
            #endif
          }
        }
        .tint(Palette.accentText)
    }

    /// Der Termin mit allem, was im Editor steht.
    private var edited: DogEvent {
        var ev = EventTimes(allDay: allDay, start: start, end: end).applied(to: base)
        ev.title = title.trimmingCharacters(in: .whitespaces)
        ev.repetition = repetition?.rawValue ?? ""
        ev.repeatUntil = repetition != nil && hasUntil ? Day(date: until).iso : ""
        ev.notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        return ev
    }

    /// Schickt einen angefangenen Kommentar ab (wie der Senden-Button daneben).
    private func sendComment() {
        guard commentPending, let day = occurrence else { return }
        _ = store.addComment(to: original, on: day, text: comment)
        comment = ""
    }

    private func save() {
        guard isOccurrence, let day = occurrence else {
            target.save(edited)
            return dismiss()
        }
        if isMoved {
            store.saveOccurrence(edited, of: original, on: day)
            dismiss()
        } else if hasChanges {
            asksScope = true
        } else {
            dismiss()
        }
    }

    /// Sichert ein Vorkommen einer Serie: nur dieses, dieses und alle folgenden oder alle.
    private func apply(_ scope: Scope) {
        guard let day = occurrence else { return }
        switch scope {
        case .one: store.saveOccurrence(edited, of: original, on: day)
        case .following: store.saveFollowing(edited, of: original, from: day)
        case .all: store.saveAll(edited, of: original, at: day)
        }
        dismiss()
    }
}

/// Beginn und Ende eines Termins, wie der Editor sie zeigt – und wie sie gespeichert werden.
struct EventTimes: Equatable {
    var allDay: Bool
    var start: Date
    var end: Date

    init(allDay: Bool, start: Date, end: Date) { self.allDay = allDay; self.start = start; self.end = end }

    /// Neu: die nächste volle Stunde des gewählten Tages (heute: ab jetzt), eine Stunde lang.
    /// Bestehend: ganztägig ohne Uhrzeit, sonst mit Ende (fehlt es: eine Stunde nach Beginn).
    init(event: DogEvent, isNew: Bool, now: Date = Date()) {
        let cal = Calendar.gregorianLocal
        // Eine Stunde später, aber nicht über Mitternacht – sonst würde aus Öffnen und Sichern ein zweitägiger Termin.
        func hourLater(_ d: Date) -> Date { min(d.addingTimeInterval(3600), cal.date(bySettingHour: 23, minute: 59, second: 0, of: d)!) }
        let first = event.startDay ?? Day(date: now)
        let last = max(event.endDay ?? first, first)
        if let (h, m) = SystemCalendar.clock(event.time) {
            allDay = false
            start = cal.date(bySettingHour: h, minute: m, second: 0, of: first.date)!
            if let (eh, em) = SystemCalendar.clock(event.endTime) {
                end = max(start, cal.date(bySettingHour: eh, minute: em, second: 0, of: last.date)!)
            } else {
                end = last == first ? hourLater(start) : cal.date(bySettingHour: h, minute: m, second: 0, of: last.date)!
            }
        } else if isNew {
            allDay = false
            let hour = first == Day(date: now) ? min(cal.component(.hour, from: now) + 1, 23) : 10
            start = cal.date(bySettingHour: hour, minute: 0, second: 0, of: first.date)!
            end = hourLater(start)
        } else {
            allDay = true
            start = cal.date(bySettingHour: 10, minute: 0, second: 0, of: first.date)!
            end = cal.date(bySettingHour: 11, minute: 0, second: 0, of: last.date)!
        }
    }

    func applied(to event: DogEvent) -> DogEvent {
        var ev = event
        let first = Day(date: start), last = Day(date: end)
        ev.start = first.iso
        ev.end = last > first ? last.iso : ""
        if allDay {
            ev.time = ""
            ev.endTime = ""
        } else {
            ev.time = Self.clock(start)
            ev.endTime = end > start ? Self.clock(end) : ""
        }
        return ev
    }

    static func clock(_ d: Date) -> String {
        let c = Calendar.gregorianLocal.dateComponents([.hour, .minute], from: d)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    /// „2 Tage“, „1 Std. 30 Min.“ – damit man die Dauer sieht, ohne zu rechnen.
    static func spanText(start: Date, end: Date, allDay: Bool) -> String? {
        if allDay {
            let n = Day(date: start).days(until: Day(date: end)) + 1
            return n > 1 ? String(localized: "\(n) Tage") : nil
        }
        guard end > start else { return nil }
        let f = DateComponentsFormatter()
        f.allowedUnits = [.day, .hour, .minute]
        f.unitsStyle = .short
        f.calendar = Calendar.gregorianLocal
        return f.string(from: start, to: end).map { String(localized: "Dauer: \($0)") }
    }
}
