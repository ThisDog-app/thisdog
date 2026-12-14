import SwiftUI

/// Einstellungen: Konto, Erinnerungen und Kalender, Support, Datenschutz und Impressum.
struct SettingsScreen: View {
    @Environment(Account.self) private var account
    @Environment(\.dismiss) private var dismiss
    @State private var confirmsDelete = false
    @State private var confirmsSignOut = false
    @State private var showsReminders = false
    /// Nur ich bin Besitzer:in: an wen das jeweilige Rudel vor dem Löschen geht (Rudel → Mitglied).
    @State private var transfer: [Int: Int] = [:]
    @State private var choosesTransfer = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    Text("Einstellungen")
                        .font(.display(44))
                        .foregroundStyle(Palette.ink)
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Konto").font(.display(20, weight: .semibold)).foregroundStyle(Palette.ink)
                        switch account.state {
                        case .unknown: ProgressView()
                        case .signedOut, .linkSent: SignInForm(intro: String(localized: "Ein Konto entsteht von selbst, sobald du jemanden ins Rudel einlädst. Hast du schon eins mit E-Mail-Adresse, melde dich hier an."))
                        case .signedIn(let mail): signedIn(mail)
                        }
                        if let message {
                            Text(message).font(.subheadline).foregroundStyle(Palette.kind(.health))
                        }
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Erinnerungen und Kalender").font(.display(20, weight: .semibold)).foregroundStyle(Palette.ink)
                        Text("Mitteilungen zu Terminen, Impfungen und Medikamenten, dazu die Termine im Kalender des iPhone.")
                            .font(.subheadline).foregroundStyle(Palette.ink2)
                        Button(String(localized: "Erinnerungen einstellen")) { showsReminders = true }
                            .buttonStyle(.level(.secondary))
                    }
                    WhatsNewSection()
                    HelpSection()
                    LegalLinks()
                }
                .frame(maxWidth: 560, alignment: .leading)
                .padding(24)
                .frame(maxWidth: .infinity)
            }
            .background(Palette.paper)
            .glassBar { BarTextItem(title: String(localized: "Fertig")) { dismiss() } }
            .animation(.snappy, value: account.state)
            .sheet(isPresented: $showsReminders) { CalendarSettings() }
            .sheet(isPresented: $choosesTransfer) {
                TransferSheet(title: String(localized: "Vor dem Löschen übertragen"), action: String(localized: "Konto löschen")) { choice in
                    transfer = choice
                    // Erst wenn das Blatt weg ist, kann die Rückfrage erscheinen.
                    Task { try? await Task.sleep(for: .milliseconds(500)); confirmsDelete = true }
                }
            }
        }
        .tint(Palette.accentText)
    }

    private func signedIn(_ mail: String?) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                if let mail, !mail.isEmpty {
                    Text("Angemeldet als").font(.footnote.weight(.semibold)).foregroundStyle(Palette.ink2)
                    Text(mail).font(.body).foregroundStyle(Palette.ink).textSelection(.enabled)
                } else {
                    Text("Angemeldet auf diesem Telefon").font(.body.weight(.semibold)).foregroundStyle(Palette.ink)
                    Text("Ohne E-Mail-Adresse. Alles funktioniert, nur ein neues Telefon findet dieses Konto nicht von selbst.")
                        .font(.subheadline).foregroundStyle(Palette.ink2)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            if mail?.isEmpty ?? true {
                Text("E-Mail hinzufügen (freiwillig)").font(.display(18, weight: .semibold)).foregroundStyle(Palette.ink)
                SignInForm(intro: String(localized: "Damit kommst du auch von einem neuen Telefon wieder an dein Konto."), action: String(localized: "Code schicken"))
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { accountButtons(mail) }
                VStack(alignment: .leading, spacing: 12) { accountButtons(mail) }
            }
        }
        .confirmationDialog("Abmelden?", isPresented: $confirmsSignOut, titleVisibility: .visible) {
            Button("Abmelden", role: .destructive) { Task { await account.signOut() } }
        } message: {
            Text("Zurück kommst du mit einem Code an deine E-Mail-Adresse. Bis dahin gleicht dieses Telefon nichts mit dem Rudel ab und bekommt keine Mitteilungen.")
        }
        .confirmationDialog("Konto löschen?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Konto löschen", role: .destructive) {
                message = nil
                let choice = transfer
                Task {
                    do { try await account.deleteAccount(transfer: choice) } catch { message = PackScreen.text(for: error) }
                }
            }
        } message: {
            Text(deleteText)
        }
    }

    @ViewBuilder
    private func accountButtons(_ mail: String?) -> some View {
        // Ohne Adresse käme man nach dem Abmelden nie wieder an dieses Konto.
        if let mail, !mail.isEmpty {
            Button("Abmelden") { confirmsSignOut = true }
                .buttonStyle(.level(.quiet))
        }
        Button("Konto löschen", role: .destructive) {
            transfer = [:]
            // Nur ich bin Besitzer:in eines Rudels mit anderen: erst fragen, an wen es geht.
            if account.packsWhereLastOwner.isEmpty { confirmsDelete = true } else { choosesTransfer = true }
        }
        .buttonStyle(DestructiveButtonStyle(compact: true))
    }

    private var deleteText: String {
        let base = String(localized: "Deine E-Mail-Adresse und deine Anmeldungen verschwinden vom Server, ebenso Rudel, in denen sonst niemand ist, mit allen Daten, Notfallpass und Freundschaften. Die anderen in einem gemeinsamen Rudel behalten die gemeinsamen Daten. Auf diesem Gerät bleibt alles.")
        let left = account.packsWhereLastOwner.filter { transfer[$0.pack.id] == nil }
        guard !left.isEmpty else { return base }
        return base + "\n\n" + String(localized: "Ohne Übertragen hat das Rudel von \(left.map(\.dog).joined(separator: ", ")) danach keine Besitzer:innen mehr: Niemand kann einladen oder Rollen ändern. Hundesitter:innen behalten den Zugang bis zum Ende ihres Zeitraums.")
    }
}

/// E-Mail-Adresse eingeben, dann den Code aus der Mail. Im Rudel und in den Einstellungen.
struct SignInForm: View {
    @Environment(Account.self) private var account
    let intro: String
    var action = String(localized: "Anmeldecode schicken")
    @State private var email = ""
    @State private var code = ""
    @State private var working = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let mail = account.codeFor { codeEntry(mail) } else { signIn }
            if let message {
                Text(message).font(.subheadline).foregroundStyle(Palette.kind(.health))
            }
        }
    }

    private var signIn: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(intro)
                .font(.body).foregroundStyle(Palette.ink2)
            TextField("E-Mail-Adresse", text: $email)
                .textContentType(.emailAddress)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(14)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            Button {
                run { try await account.requestLink(email: email.trimmingCharacters(in: .whitespaces)) }
            } label: {
                Text(action).frame(maxWidth: .infinity)
            }
            .buttonStyle(.confirm)
            .disabled(working || !email.contains("@"))
            if account.isSignedIn {
                // Gehört die Adresse schon einem Konto, meldet sich dieses Telefon dort an.
                Text("Hast du mit dieser Adresse schon ein Konto, wechselt dieses Telefon dorthin. Deine Hunde bleiben auf dem Gerät, und ThisDog fragt, wohin sie gehören.")
                    .font(.footnote).foregroundStyle(Palette.ink2)
            }
        }
    }

    private func codeEntry(_ mail: String) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Die Mail an \(mail) ist unterwegs. Gib den Code daraus ein, oder öffne den Link darin auf diesem Gerät.")
                .font(.body).foregroundStyle(Palette.ink2)
            TextField("Code", text: $code)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .font(.display(34, weight: .semibold, width: 80))
                .multilineTextAlignment(.center)
                .padding(10)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .onChange(of: code) { _, c in
                    code = String(c.filter(\.isNumber).prefix(6))
                    if code.count == 6 { run { try await account.enterCode(code) } }
                }
            Button("Andere Adresse") { account.startOver() }
                .buttonStyle(.textLink)
        }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        working = true
        message = nil
        Task {
            do { try await work() } catch { message = PackScreen.text(for: error) }
            working = false
        }
    }
}

/// Nur ich bin Besitzer:in: Je Rudel, in dem sonst nur andere sind, wählen, wer Besitzer:in wird – oder niemand.
struct TransferSheet: View {
    let title: String
    let action: String
    /// Rudel → Mitglied, das Besitzer:in wird. Fehlt ein Rudel, bleibt es ohne Besitzer:innen.
    var onDone: ([Int: Int]) -> Void
    @Environment(Account.self) private var account
    @Environment(\.dismiss) private var dismiss
    @State private var choice: [Int: Int] = [:]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Nur du bist Besitzer:in. Übertrag das Rudel an jemanden, sonst kann niemand mehr einladen oder Rollen ändern. Hundesitter:innen behalten den Zugang bis zum Ende ihres Zeitraums.")
                        .font(.subheadline).foregroundStyle(Palette.ink2)
                }
                ForEach(account.packsWhereLastOwner, id: \.pack.id) { entry in
                    Section(String(localized: "Rudel von \(entry.dog)")) {
                        Picker(String(localized: "Wer wird Besitzer:in?"), selection: Binding(get: { choice[entry.pack.id] ?? 0 }, set: { choice[entry.pack.id] = $0 == 0 ? nil : $0 })) {
                            Text("Niemand").tag(0)
                            ForEach(entry.others) { m in Text("\(m.name) (\(m.roleLabel))").tag(m.id) }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.paper)
            .glassBar(title) {
                BarTextItem(title: String(localized: "Abbrechen"), cancel: true) { dismiss() }
                BarTextItem(title: String(localized: "Weiter")) {
                    let c = choice
                    dismiss()
                    onDone(c)
                }
            }
            .onAppear {
                // Vorschlag: das erste andere Mitglied, Besitzer:innen vor Hundesitter:innen.
                for e in account.packsWhereLastOwner where choice[e.pack.id] == nil {
                    choice[e.pack.id] = e.others.first?.id
                }
            }
        }
        .tint(Palette.accentText)
    }
}
