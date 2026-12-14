import SwiftUI

/// Profil anlegen oder bearbeiten.
struct ProfileEditor: View {
    @Environment(DogStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State var profile: DogProfile
    /// Der Stand beim Öffnen: Gesichert wird nur, was hier geändert wurde – sonst löschte ein offener Editor, was
    /// inzwischen im Rudel eingetragen wurde (etwa „entlaufen“).
    private let base: DogProfile

    init(profile: DogProfile) {
        _profile = State(initialValue: profile)
        base = profile
    }
    @State private var hasBirth = false
    @State private var birth = Date()
    @State private var weight = ""
    @State private var target = ""
    /// Der Stand nach dem Öffnen – nur mit Änderungen fragt „Abbrechen“ nach, und Wegwischen ist gesperrt.
    @State private var opened: [String]?
    @State private var confirmsDiscard = false

    private var snapshot: [String] {
        [String(describing: profile), String(hasBirth), hasBirth ? Day(date: birth).iso : "", weight, target]
    }
    private var hasChanges: Bool { opened.map { $0 != snapshot } ?? false }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name, z. B. Stella", text: $profile.name).font(.body.weight(.semibold))
                    TextField("Rasse oder Typ, z. B. Pudel", text: $profile.breed)
                    Picker("Geschlecht", selection: $profile.sex) {
                        Text("Keine Angabe").tag("")
                        Text("Hündin").tag("f")
                        Text("Rüde").tag("m")
                    }
                    Toggle("Kastriert", isOn: $profile.neutered)
                }
                Section {
                    Toggle("Geburtstag bekannt", isOn: $hasBirth.animation())
                    if hasBirth { DatePicker("Geboren am", selection: $birth, in: ...Date(), displayedComponents: .date) }
                } footer: { Text("Daraus entstehen Alter, Lebensphase und der Geburtstag im Kalender.") }
                Section {
                    LabeledContent("Gewicht") { KgField(text: $weight) }
                    LabeledContent("Wunschgewicht") { KgField(text: $target) }
                    Picker("Aktivität", selection: $profile.activity) {
                        ForEach(DogProfile.activities, id: \.0) { Text($0.1).tag($0.0) }
                    }
                } footer: {
                    if !Self.valid(weight) || !Self.valid(target) {
                        Text("Bitte ein Gewicht zwischen 0,1 und 150 kg eintragen.").foregroundStyle(Palette.danger)
                    } else {
                        Text("Grundlage für Futtermenge und Wasserbedarf.")
                    }
                }
                Section("Tierarztpraxis") {
                    TextField("Praxis", text: $profile.vetName)
                    TextField("Telefon", text: $profile.vetPhone).keyboardType(.phonePad)
                }
                Section {
                    TextField("Dein Name", text: $profile.ownerName).textContentType(.name)
                    TextField("Deine Nummer", text: $profile.ownerPhone).keyboardType(.phonePad).textContentType(.telephoneNumber)
                    TextField("Chip-Nummer", text: $profile.chip).keyboardType(.numberPad)
                } header: { Text("Für den Notfallpass") } footer: { Text("Steht im Notfallpass, falls jemand anderes den Hund findet.") }
                Section {
                    Toggle("Trägt einen AirTag oder Tracker", isOn: $profile.tracker)
                } footer: { Text("Dann öffnet ein Button bei Gassi die App „Wo ist?“.") }
                Section {
                    TextField("Allergien, Unverträglichkeiten, Vorerkrankungen", text: $profile.allergies, axis: .vertical).lineLimit(2...6)
                } header: { Text("Wichtig") } footer: { Text("Steht auch im Notfallpass.") }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.paper)
            .glassBar(store.hasProfile ? String(localized: "Profil bearbeiten") : String(localized: "Hund anlegen")) {
                BarTextItem(title: String(localized: "Abbrechen"), cancel: true) { if hasChanges { confirmsDiscard = true } else { dismiss() } }
                BarTextItem(title: String(localized: "Sichern"), disabled: !canSave, icon: "haken") { save() }
            }
            .onAppear {
                guard opened == nil else { return }
                if let b = profile.birthDay { hasBirth = true; birth = b.date }
                weight = profile.weightKg.map(DogScreen.kg) ?? ""
                target = profile.targetWeightKg.map(DogScreen.kg) ?? ""
                opened = snapshot
            }
        }
        .tint(Palette.accentText)
        .discardGuard(hasChanges: hasChanges, confirm: $confirmsDiscard, save: {
            guard canSave else { return false }
            save()
            return true
        }) { dismiss() }
    }

    private var canSave: Bool {
        !profile.name.trimmingCharacters(in: .whitespaces).isEmpty && Self.valid(weight) && Self.valid(target)
    }

    /// Leer oder ein Gewicht, das ThisDog annimmt – sonst sagt der Editor es, statt es still zu verwerfen.
    static func valid(_ s: String) -> Bool {
        s.trimmingCharacters(in: .whitespaces).isEmpty || number(s) != nil
    }

    static func number(_ s: String) -> Double? {
        let v = Double(s.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces))
        return v.flatMap { $0 > 0 && $0 < 150 ? $0 : nil }
    }

    private func save() {
        profile.name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        profile.birthdate = hasBirth ? Day(date: birth).iso : ""
        profile.targetWeightKg = Self.number(target)
        let kg = Self.number(weight)
        let changed = kg != nil && kg != profile.weightKg
        profile.weightKg = kg
        let merged = store.profile.applying(edits: profile, since: base)
        if merged != store.profile { store.save(merged) }
        // Ein neues Gewicht wandert zugleich in den Verlauf, wie in der Web-App.
        if changed, let kg { store.saveWeight(kg) }
        dismiss()
    }
}

/// Ein Gewicht eintragen.
struct WeightEditor: View {
    @Environment(DogStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var day = Date()
    @FocusState private var focused: Bool
    /// Ein vertippter Eintrag aus dem Verlauf, der gelöscht werden soll (nach Rückfrage).
    @State private var deleting: WeightEntry?
    @State private var confirmsDiscard = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Gewicht") {
                        HStack(spacing: 4) {
                            TextField("0", text: $text).keyboardType(.decimalPad).multilineTextAlignment(.trailing).focused($focused)
                            Text("kg").foregroundStyle(Palette.ink2)
                        }
                    }
                    DatePicker("Am", selection: $day, in: ...Date(), displayedComponents: .date)
                } footer: {
                    if !ProfileEditor.valid(text) {
                        Text("Bitte ein Gewicht zwischen 0,1 und 150 kg eintragen.").foregroundStyle(Palette.danger)
                    }
                }
                let past = store.weights.sorted { $0.d > $1.d }
                if !past.isEmpty {
                    Section {
                        ForEach(past.prefix(20), id: \.d) { w in
                            HStack {
                                Text("\(DogScreen.kg(w.kg)) kg").foregroundStyle(Palette.ink)
                                Spacer()
                                Text(Day(iso: w.d)?.shortText ?? w.d).foregroundStyle(Palette.ink2)
                                Button { deleting = w } label: { LineIcon("muell", size: 18) }
                                    .buttonStyle(.symbol(outlined: false))
                                    .accessibilityLabel(String(localized: "Eintrag vom \(Day(iso: w.d)?.shortText ?? w.d) löschen"))
                            }
                        }
                    } header: { Text("Bisher eingetragen") }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.paper)
            .glassBar(String(localized: "Gewicht eintragen")) {
                BarTextItem(title: String(localized: "Abbrechen"), cancel: true) { if text.isEmpty { dismiss() } else { confirmsDiscard = true } }
                BarTextItem(title: String(localized: "Sichern"), disabled: ProfileEditor.number(text) == nil, icon: "haken") { _ = save() }
            }
            .onAppear { focused = true }
            .confirmationDialog("Gewicht löschen?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible, presenting: deleting) { w in
                Button("Löschen", role: .destructive) { store.deleteWeight(day: w.d) }
            } message: { w in
                Text("\(DogScreen.kg(w.kg)) kg vom \(Day(iso: w.d)?.shortText ?? w.d) verschwindet aus dem Verlauf – im ganzen Rudel.")
            }
        }
        .tint(Palette.accentText)
        .presentationDetents([.medium, .large])
        .discardGuard(hasChanges: !text.isEmpty, confirm: $confirmsDiscard, save: { save() }) { dismiss() }
    }

    /// `false` ohne gültiges Gewicht (der Hinweis steht unter dem Feld).
    private func save() -> Bool {
        guard let kg = ProfileEditor.number(text) else { return false }
        store.saveWeight(kg, on: Day(date: day))
        dismiss()
        return true
    }
}

/// Impfung, Entwurmung oder Medikament anlegen und bearbeiten.
struct HealthEditor: View {
    enum Item: Identifiable {
        case vaccination(Vaccination), deworming(Deworming), medication(Medication)
        var id: String {
            switch self { case .vaccination(let v): v.id; case .deworming(let d): d.id; case .medication(let m): m.id }
        }
    }

    @Environment(DogStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let item: Item

    @State private var title = ""
    @State private var detail = ""
    @State private var date = Date()
    @State private var hasNext = false
    @State private var next = Date()
    @State private var confirmsDelete = false
    /// Medikament: Uhrzeiten der Gaben („HH:mm“).
    @State private var times: [String] = []
    @State private var opened: [String]?
    @State private var confirmsDiscard = false

    private var snapshot: [String] {
        [title, detail, Day(date: date).iso, String(hasNext), hasNext ? Day(date: next).iso : ""] + times
    }
    private var hasChanges: Bool { opened.map { $0 != snapshot } ?? false }
    private var isMedication: Bool { if case .medication = item { true } else { false } }

    private var isNew: Bool {
        switch item {
        case .vaccination(let v): !store.vaccinations.contains { $0.id == v.id }
        case .deworming(let d): !store.dewormings.contains { $0.id == d.id }
        case .medication(let m): !store.meds.contains { $0.id == m.id }
        }
    }

    private var labels: (title: String, placeholder: String, detail: String?, date: String, next: String) {
        switch item {
        case .vaccination: (String(localized: "Impfung"), String(localized: "z. B. Tollwut, SHPPi"), String(localized: "Notiz"), String(localized: "Geimpft am"), String(localized: "Nächste fällig"))
        case .deworming: (String(localized: "Entwurmung"), String(localized: "Präparat, z. B. Milbemax"), nil, String(localized: "Am"), String(localized: "Nächste fällig"))
        case .medication: (String(localized: "Medikament"), String(localized: "Name, z. B. Schmerzmittel"), String(localized: "Dosierung, z. B. 1 Tablette morgens"), String(localized: "Gabe ab"), String(localized: "Enddatum"))
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(labels.placeholder, text: $title).font(.body.weight(.semibold))
                    if let d = labels.detail { TextField(d, text: $detail) }
                }
                Section {
                    DatePicker(labels.date, selection: $date, displayedComponents: .date)
                    Toggle(labels.next, isOn: $hasNext.animation())
                    if hasNext {
                        DatePicker(isMedication ? String(localized: "Gabe endet am") : String(localized: "Fällig am"),
                                   selection: $next, in: date..., displayedComponents: .date)
                    }
                } footer: {
                    if case .medication = item {} else { Text("Die Fälligkeit erscheint im Kalender und unter „Was ansteht“.") }
                }
                if case .medication = item {
                    Section {
                        ForEach(times.indices, id: \.self) { i in
                            DatePicker("Gabe \(i + 1)", selection: timeBinding(i), displayedComponents: .hourAndMinute)
                        }
                        .onDelete { times.remove(atOffsets: $0) }
                        Button { addTime() } label: { Label("Uhrzeit hinzufügen", icon: "plus") }
                    } header: { Text("Uhrzeiten") } footer: {
                        Text(times.isEmpty
                             ? String(localized: "Mit Uhrzeiten steht jede Gabe unter „Heute“ zum Abhaken, und ThisDog erinnert daran.")
                             : String(localized: "Jede Gabe steht unter „Heute“ zum Abhaken. Zum Entfernen nach links wischen."))
                    }
                }
                if !isNew {
                    Section {
                        Button("Löschen", role: .destructive) { confirmsDelete = true }
                            .foregroundStyle(Palette.danger)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.paper)
            .glassBar(isNew ? String(localized: "\(labels.title) hinzufügen") : labels.title) {
                BarTextItem(title: String(localized: "Abbrechen"), cancel: true) { if hasChanges { confirmsDiscard = true } else { dismiss() } }
                // Ein Medikament ohne Namen hieße nur „Medikament“ – unter „Heute“ wüsste niemand, was zu geben ist.
                BarTextItem(title: String(localized: "Sichern"), disabled: !canSave, icon: "haken") { save() }
            }
            .confirmationDialog("Eintrag löschen?", isPresented: $confirmsDelete, titleVisibility: .visible) {
                Button("Löschen", role: .destructive) { delete() }
            }
            .onAppear { if opened == nil { load(); opened = snapshot } }
        }
        .tint(Palette.accentText)
        .discardGuard(hasChanges: hasChanges, confirm: $confirmsDiscard, save: {
            guard canSave else { return false }
            save()
            return true
        }) { dismiss() }
    }

    private var canSave: Bool { !(isMedication && title.trimmingCharacters(in: .whitespaces).isEmpty) }

    private func load() {
        func set(_ t: String, _ d: String, _ day: String, _ nx: String) {
            title = t; detail = d
            if let x = Day(iso: day) { date = x.date }
            if let x = Day(iso: nx) { hasNext = true; next = x.date } else { next = date.addingTimeInterval(365 * 86400) }
        }
        switch item {
        case .vaccination(let v): set(v.name, v.notes, v.date, v.next)
        case .deworming(let d):
            set(d.product, "", d.date, d.next)
            if Day(iso: d.next) == nil { next = date.addingTimeInterval(91 * 86400) }
        case .medication(let m): set(m.name, m.dose, m.from, m.to); times = m.times
        }
    }

    private func timeBinding(_ i: Int) -> Binding<Date> {
        Binding(get: {
            guard times.indices.contains(i), let (h, m) = SystemCalendar.clock(times[i]) else { return HandoverEditor.at(8, 0) }
            return HandoverEditor.at(h, m)
        }, set: { if times.indices.contains(i) { times[i] = HandoverEditor.clock($0) } })
    }

    /// Die erste Gabe um acht, jede weitere zwölf Stunden später (höchstens 22 Uhr).
    private func addTime() {
        let last = times.compactMap(SystemCalendar.clock).max { $0.0 * 60 + $0.1 < $1.0 * 60 + $1.1 }
        let h = last.map { min(22, $0.0 + 12) } ?? 8
        times.append(String(format: "%02d:%02d", h, last?.1 ?? 0))
    }

    private func save() {
        let t = title.trimmingCharacters(in: .whitespaces)
        let d = Day(date: date).iso, nx = hasNext ? Day(date: next).iso : ""
        switch item {
        case .vaccination(var v): v.name = t; v.notes = detail; v.date = d; v.next = nx; store.save(v)
        case .deworming(var x): x.product = t; x.date = d; x.next = nx; store.save(x)
        case .medication(var m):
            m.name = t; m.dose = detail; m.from = d; m.to = nx
            m.times = Array(Set(times)).sorted()
            store.save(m)
        }
        dismiss()
    }

    private func delete() {
        switch item {
        case .vaccination(let v): store.deleteVaccination(id: v.id)
        case .deworming(let d): store.deleteDeworming(id: d.id)
        case .medication(let m): store.deleteMedication(id: m.id)
        }
        dismiss()
    }
}


/// Ein Gewichtsfeld mit fester Einheit dahinter – „kg“ steht nicht nur als Platzhalter da.
private struct KgField: View {
    @Binding var text: String

    var body: some View {
        HStack(spacing: 4) {
            TextField("0", text: $text).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
            Text("kg").foregroundStyle(Palette.ink2)
        }
    }
}
