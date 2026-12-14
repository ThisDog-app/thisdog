import SwiftUI

/// Das Rudel: einladen (per Link oder QR-Code), beitreten, Mitglieder sehen, den eigenen Namen setzen, verlassen.
/// Ein Konto entsteht dabei von selbst; eine E-Mail-Adresse braucht nur, wer das Telefon wechseln will.
struct PackScreen: View {
    @Environment(Account.self) private var account
    @Environment(DogStore.self) private var store
    @Environment(Dogs.self) private var dogs
    @Environment(\.dismiss) private var dismiss

    @State private var myName = ""
    @State private var invite: URL?
    @State private var working = false
    @State private var message: String?
    @State private var confirmsLeave = false
    @State private var removingDuplicate: Member?
    @State private var confirmsRevoke = false
    @State private var recovery: String?
    @State private var recoveryInput = ""
    /// Ein halb eingetippter Wiederherstellungsschlüssel geht nicht still verloren: Schließen fragt erst.
    @State private var confirmsRecovery = false
    @State private var scans = false
    @State private var choosesRole = false
    @State private var inviteRole = "sitter"
    @State private var inviteExpires: Date?
    @State private var shownMember: Member?
    @State private var showsEmail = false
    /// Hundesitter:in einladen: auf Wunsch mit Zeitraum.
    @State private var invitesSitter = false
    @FocusState private var nameFocus: Bool
    /// Gemerkt je Rudel: Wurde der Wiederherstellungsschlüssel schon kopiert oder gedruckt?
    @AppStorage("recoverySaved") private var recoverySaved = ""

    var body: some View {
        TwoPane(parent: store.profile.name.isEmpty ? String(localized: "ThisDog") : store.profile.name, title: String(localized: "Rudel"), close: { if recoveryPending { confirmsRecovery = true } else { dismiss() } }) {
            Text("Rudel").font(.display(44)).foregroundStyle(Palette.ink)
            // Mit mehreren Hunden hat jeder sein Rudel: Hier wird das des gewählten verwaltet.
            DogSwitcher()
            switch account.state {
            case .unknown:
                ProgressView()
            case .signedOut, .linkSent:
                Text("Im Rudel habt ihr dieselben Termine und Gesundheitsdaten. Was einer einträgt, haben alle.")
                    .font(.body).foregroundStyle(Palette.ink2)
            case .signedIn:
                memberList
            }
        } right: {
            // Eine Einladung wartet auf „Beitreten“: Das kommt vor allem anderen.
            if let offer = account.joinOffer { joinOfferCard(offer) }
            // Fehlt der Schlüssel, geht ohne ihn nichts: Das steht deshalb ganz oben.
            if account.keyMissing { keyMissingNote }
            if account.currentPack?.ownerless == true { ownerlessNote }
            if account.isOwner, let pack = account.currentPack, let dup = MemberActivity.duplicate(in: pack.members, me: account.me) {
                duplicateNote(dup)
            }
            switch account.state {
            case .signedOut, .linkSent:
                startActions
            case .signedIn:
                packActions
            case .unknown:
                EmptyView()
            }
            if let message = message ?? account.joinMessage {
                Text(message).font(.subheadline).foregroundStyle(Palette.danger)
                    .transition(.opacity)
            }
        }
        .privacyCover()
        .animation(.snappy, value: account.state)
        // „Sichern“ heißt hier: den Schlüssel prüfen und die Daten wiederherstellen; klappt das nicht, bleibt alles offen.
        .discardGuard(hasChanges: recoveryPending, confirm: $confirmsRecovery, wording: .recovery, save: {
            guard await restore() else { return false }
            dismiss()
            return true
        }) { recoveryInput = ""; dismiss() }
        .sheet(item: $shownMember) { m in
            MemberSheet(memberID: m.id)
        }
        .sheet(isPresented: $invitesSitter) {
            SitterInviteSheet { from, until in makeInvite("sitter", from: from, until: until) }
        }
        .sheet(isPresented: $scans) {
            InviteScannerSheet { url in account.open(url) }
        }
        // Die Einladung von vorhin ist wieder da, solange sie gilt – zum Weiterschicken an die nächste Person.
        .task(id: account.currentPack?.id) {
            // Ein anderer Hund, ein anderes Rudel: Die Einladung des vorigen gilt hier nicht.
            invite = nil
            inviteExpires = nil
            guard account.isOwner, let last = await account.lastInvite() else { return }
            invite = last.url
            inviteRole = last.role
            inviteExpires = last.expires
        }
        .onDisappear { saveName() }
        .sheet(isPresented: Binding(get: { recovery != nil }, set: { if !$0 { recovery = nil } })) {
            if let recovery {
                RecoverySheet(code: recovery) { markRecoverySaved() }
            }
        }
        .onAppear {
            #if DEBUG
            // Zum Ansehen: `-schluessel` zeigt den Wiederherstellungsschlüssel mit einem Beispiel.
            if ProcessInfo.processInfo.arguments.contains("-schluessel") { recovery = RecoveryCode.encode(.init(size: .bits256)) }
            if ProcessInfo.processInfo.arguments.contains("-einladung") { account.demoJoinOffer() }
            #endif
        }
    }

    private var recoveryIsSaved: Bool {
        guard let id = account.currentPack?.id else { return false }
        return recoverySaved.split(separator: ",").contains(Substring(String(id)))
    }

    private func markRecoverySaved() {
        guard let id = account.currentPack?.id, !recoveryIsSaved else { return }
        recoverySaved = recoverySaved.isEmpty ? String(id) : recoverySaved + ",\(id)"
    }

    /// Vorschau einer Einladung: wer einlädt, als was, für welchen Zeitraum – beigetreten wird erst mit „Beitreten“.
    private func joinOfferCard(_ offer: Account.JoinOffer) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Einladung", icon: "person-plus").font(.headline).foregroundStyle(Palette.ink)
            Text(Self.offerText(offer.preview)).font(.body).foregroundStyle(Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text("Tritt nur bei, wenn du die Person kennst. Was du zu diesem Hund einträgst, sehen dann alle im Rudel.")
                .font(.subheadline).foregroundStyle(Palette.ink2)
                .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { offerButtons }
                VStack(spacing: 10) { offerButtons }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.soft, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityIdentifier("einladung-vorschau")
    }

    @ViewBuilder
    private var offerButtons: some View {
        Button("Abbrechen") { account.declineJoin() }.buttonStyle(.quiet)
        Button("Beitreten") { account.confirmJoin() }.buttonStyle(.confirm)
    }

    /// „Alex lädt dich als Hundesitter:in ein, vom 12. bis 18. November.“
    static func offerText(_ p: InvitePreview?) -> String {
        guard let p else { return String(localized: "Du hast einen Einladungslink in ein Rudel geöffnet. Möchtest du beitreten?") }
        let who = p.invitedBy.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "Jemand")
        let role = p.isSitter ? String(localized: "als Hundesitter:in") : String(localized: "als Besitzer:in")
        let fmt = Date.FormatStyle.dateTime.day().month(.wide)
        let from = p.from.flatMap(Day.init(iso:)), until = p.until.flatMap(Day.init(iso:))
        let span: String = switch (from, until) {
        case let (a?, b?): String(localized: ", vom \(a.date.formatted(fmt)) bis \(b.date.formatted(fmt))")
        case let (nil, b?): String(localized: ", bis \(b.date.formatted(fmt))")
        case let (a?, nil): String(localized: ", ab \(a.date.formatted(fmt))")
        default: ""
        }
        return String(localized: "\(who) lädt dich \(role) in ein Rudel ein\(span).")
    }

    /// Die letzten Besitzer:innen sind gegangen, ohne das Rudel zu übertragen.
    private var ownerlessNote: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Dieses Rudel hat keine Besitzer:innen mehr").font(.headline).foregroundStyle(Palette.ink)
            Text("Niemand kann einladen oder Rollen ändern. Hundesitter:innen behalten den Zugang bis zum Ende ihres Zeitraums.")
                .font(.subheadline).foregroundStyle(Palette.ink2)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    /// Für den Fall, dass alle Telefone weg sind. Nur Besitzer:innen sehen ihn – `recoveryCode` ist für Hundesitter:innen leer.
    @ViewBuilder
    private var recoverySection: some View {
        if account.isOwner, let code = account.recoveryCode ?? demoRecovery {
            VStack(alignment: .leading, spacing: 8) {
                Text("Falls alle Telefone weg sind").font(.footnote.weight(.semibold)).foregroundStyle(Palette.ink2)
                Text(recoveryIsSaved
                     ? String(localized: "Du hast den Wiederherstellungsschlüssel schon gesichert.")
                     : String(localized: "Sichere den Wiederherstellungsschlüssel. Ohne ihn sind die Daten deines Hundes dann verloren, auch wir kommen nicht heran."))
                    .font(.subheadline)
                    .foregroundStyle(recoveryIsSaved ? Palette.ink2 : Palette.ink)
                Button(recoveryIsSaved ? String(localized: "Noch einmal ansehen") : String(localized: "Schlüssel sichern")) { recovery = code }
                    .buttonStyle(.textLink)
            }
        }
    }

    private var demoRecovery: String? {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-rudeldemo"), !account.keyMissing { return RecoveryCode.encode(.init(size: .bits256)) }
        #endif
        return nil
    }

    /// Das Rudel ist verschlüsselt, der Schlüssel aber noch nicht auf diesem Gerät.
    /// Derselbe Mensch zweimal im Rudel – meist ein altes Telefon oder eine Neuinstallation. Besitzer:innen räumen mit einem Tipp auf.
    private func duplicateNote(_ dup: MemberActivity.Duplicate) -> some View {
        let first = dup.newer.name.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? dup.newer.name
        return VStack(alignment: .leading, spacing: 10) {
            Text("\(first) steht zweimal im Rudel.").font(.headline).foregroundStyle(Palette.ink)
            Text("Das ältere Konto ist \(MemberActivity.text(dup.older.lastSeenAt)). Meist ist das ein altes Telefon oder eine Neuinstallation.")
                .font(.subheadline).foregroundStyle(Palette.ink2)
            Button("Älteres Konto entfernen", role: .destructive) { removingDuplicate = dup.older }
                .buttonStyle(DestructiveButtonStyle(compact: true))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.soft, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .confirmationDialog("Älteres Konto entfernen?", isPresented: Binding(get: { removingDuplicate != nil }, set: { if !$0 { removingDuplicate = nil } }), titleVisibility: .visible) {
            Button("Entfernen", role: .destructive) {
                if let m = removingDuplicate { run { try await account.remove(member: m.id) } }
                removingDuplicate = nil
            }
        } message: {
            Text("„\(dup.older.name)“ wird aus dem Rudel genommen. Seine Einträge bleiben.")
        }
    }

    private var keyMissingNote: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Schlüssel fehlt", icon: "schluessel").font(.headline).foregroundStyle(Palette.ink)
            Text("Die Daten des Rudels sind verschlüsselt, und der Schlüssel liegt nur auf euren Geräten. Tippe auf einem Gerät, das schon dabei ist, auf „Rudelmitglied einladen“ und öffne den Link hier, oder gib euren Wiederherstellungsschlüssel ein. Mit demselben Apple-Account kommt er auch von selbst über den iCloud-Schlüsselbund.")
                .font(.subheadline).foregroundStyle(Palette.ink2)
            TextField("Wiederherstellungsschlüssel", text: $recoveryInput, axis: .vertical)
                .font(.system(.body, design: .monospaced))
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .padding(12)
                .background(Palette.paper, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            Button("Daten wiederherstellen") { Task { await restore() } }
            .buttonStyle(.confirm)
            .disabled(working || recoveryInput.isEmpty)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    // MARK: Mitglieder

    /// Wer dazugehört und wann zuletzt abgeglichen wurde.
    @ViewBuilder
    private var memberList: some View {
        if let pack = account.currentPack {
            VStack(spacing: 0) {
                ForEach(pack.members) { m in
                    // Antippen: Rolle und Mitteilungen. Das eigene Mitglied immer, andere nur als Besitzer:in.
                    let opens = m.id == account.me || account.isOwner
                    Button { if opens { shownMember = m } } label: {
                    HStack(spacing: 14) {
                        if m.id == account.me {
                            AvatarPicker(id: Avatar.member(m.id), name: m.name, size: 46, label: String(localized: "Dein Bild im Rudel"))
                        } else {
                            AvatarView(image: store.avatarImage(Avatar.member(m.id)), name: m.name, size: 46)
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(m.name).font(.body.weight(.semibold)).foregroundStyle(Palette.ink)
                            Text(m.id == account.me ? String(localized: "Du · \(m.roleLabel)") : m.hasSpan ? "\(m.roleLabel) · \(Self.span(m))" : String(localized: "\(m.roleLabel) · seit \(Self.since(m.joinedAt))"))
                                .font(.subheadline).foregroundStyle(Palette.ink2)
                            // Zuletzt aktiv: Ein verwaistes Konto (altes Telefon, Neuinstallation) fällt so auf.
                            if m.id != account.me, m.lastSeenAt != nil || pack.members.contains(where: { $0.lastSeenAt != nil }) {
                                Text(MemberActivity.text(m.lastSeenAt)).font(.footnote).foregroundStyle(Palette.ink3)
                            }
                        }
                        Spacer()
                        if opens {
                            if m.notifies.isEmpty { Image(systemName: "bell.slash").font(.footnote).foregroundStyle(Palette.ink3).accessibilityLabel("keine Mitteilungen") }
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Palette.ink3)
                        }
                    }
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!opens)
                    .accessibilityIdentifier("mitglied-\(m.name)")
                    if m.id != pack.members.last?.id { Divider().overlay(Palette.line).padding(.leading, 60) }
                }
            }
            .transition(.opacity)
        }
        Text(syncLine).font(.footnote).foregroundStyle(Palette.ink3)
    }

    /// Noch kein Konto: einladen oder einer Einladung folgen. Beides legt das Konto selbst an.
    private var startActions: some View {
        VStack(alignment: .leading, spacing: 16) {
            inviteButton
            Button { scans = true } label: {
                Label("Einladung scannen", icon: "kamera")
            }
            .buttonStyle(.secondary)
            Text("Hast du einen Einladungslink bekommen? Öffne ihn einfach auf diesem Telefon.")
                .font(.subheadline).foregroundStyle(Palette.ink2)
            if showsEmail || account.codeFor != nil {
                SignInForm(intro: String(localized: "Mit deiner E-Mail-Adresse kommst du an dein bisheriges Konto. Du bekommst einen Code, ein Passwort brauchst du nicht."))
            } else {
                Button("Ich habe schon ein Konto mit E-Mail") { withAnimation(.snappy) { showsEmail = true } }
                    .buttonStyle(.textLink)
            }
        }
    }

    private var inviteButton: some View {
        Button {
            choosesRole = true
        } label: {
            Label("Rudelmitglied einladen", icon: "person-plus")
        }
        .buttonStyle(.accent)
        .disabled(working)
        .confirmationDialog("Wer kommt dazu?", isPresented: $choosesRole, titleVisibility: .visible) {
            Button("Hundesitter:in") { invitesSitter = true }
            Button("Besitzer:in") { makeInvite("owner") }
        } message: {
            Text(Self.roleText(limited: account.currentPack?.isLimited == true) + " " + String(localized: "Der Link gilt einen Tag."))
        }
    }

    private func makeInvite(_ role: String, from: Day? = nil, until: Day? = nil) {
        inviteRole = role
        run {
            let i = try await account.invite(role: role, from: from, until: until)
            invite = i.url
            inviteExpires = Date(timeIntervalSince1970: i.expiresAt / 1000)
        }
    }

    /// Wer neu dazukommt, heißt beim Server erst „Rudelmitglied“.
    private var needsName: Bool {
        guard let pack = account.currentPack else { return false }
        let mine = pack.members.first { $0.id == account.me }?.name ?? ""
        return account.justJoined || mine.isEmpty || mine == "Rudelmitglied"
    }

    private func saveName() {
        let name = myName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, let pack = account.currentPack,
              name != pack.members.first(where: { $0.id == account.me })?.name else { return }
        Task { await account.setName(name) }
    }

    private var nameField: some View {
        VStack(alignment: .leading, spacing: 8) {
            if needsName {
                Text("Wie heißt du?").font(.display(22, weight: .semibold)).foregroundStyle(Palette.ink)
                Text("Damit die anderen sehen, wer mit \(dogName) unterwegs war.")
                    .font(.subheadline).foregroundStyle(Palette.ink2)
            } else {
                Text("Dein Name im Rudel").font(.footnote.weight(.semibold)).foregroundStyle(Palette.ink2)
            }
            TextField("z. B. Anna", text: $myName)
                .textContentType(.givenName)
                .submitLabel(.done)
                .focused($nameFocus)
                .padding(14)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .onSubmit { saveName(); account.justJoined = false }
        }
    }

    private var dogName: String { store.profile.name.isEmpty ? String(localized: "dem Hund") : store.profile.name }

    /// Einladen (Link und QR-Code), den eigenen Namen ändern, verlassen.
    private var packActions: some View {
        VStack(alignment: .leading, spacing: 24) {
            if let pack = account.currentPack {
                // Frisch dazugekommen: zuerst der Name, alles andere hat Zeit.
                if needsName { nameField }

                if let invite {
                    VStack(spacing: 14) {
                        Text(inviteRole == "sitter" ? String(localized: "Einladung als Hundesitter:in") : String(localized: "Einladung als Besitzer:in"))
                            .font(.headline).foregroundStyle(Palette.ink)
                        QRCodeView(text: invite.absoluteString)
                            .frame(maxWidth: 260)
                        Text(inviteExpires.map { String(localized: "Scannt den Code mit der Kamera, oder teilt den Link. Er gilt bis \($0.formatted(.dateTime.weekday(.wide).hour().minute())) Uhr, für alle, die ihr einladet.") }
                             ?? String(localized: "Scannt den Code mit der Kamera, oder teilt den Link. Er gilt einen Tag, für alle, die ihr einladet."))
                            .font(.subheadline).foregroundStyle(Palette.ink2)
                            .multilineTextAlignment(.center)
                        // Mit persönlichem Bild (Hund und Name): Die Vorschau vom Server kennt den Hund nicht.
                        Button {
                            InviteShare.present(invite, kind: .rudel, name: store.profile.name, photo: store.avatarImage(Avatar.dog),
                                                subject: String(localized: "Komm in mein Rudel bei ThisDog"),
                                                message: Self.shareText(inviteExpires))
                        } label: {
                            Label("Link teilen", icon: "teilen")
                        }
                        .buttonStyle(.confirm)
                        Button("Andere Einladung") { self.invite = nil; account.forgetInvite() }
                            .buttonStyle(.textLink)
                    }
                    .frame(maxWidth: .infinity)
                } else if account.isOwner {
                    inviteButton
                } else {
                    Text("Neue Mitglieder laden die Besitzer:innen ein.")
                        .font(.subheadline).foregroundStyle(Palette.ink2)
                }

                // Ein Link ging an die falsche Person oder ist nicht mehr nötig: alle auf einmal ungültig machen.
                if account.isOwner, (pack.openInvites ?? 0) > 0 {
                    Button("Einladungslinks ungültig machen", role: .destructive) { confirmsRevoke = true }
                        .buttonStyle(.destructiveText)
                        .font(.subheadline)
                        .disabled(working)
                        .accessibilityIdentifier("einladungen-ungueltig")
                }

                if account.isOwner, pack.sitterScope != nil { scopeSection(pack) }

                if !needsName { nameField }

                Button("Einladung für einen weiteren Hund scannen") { scans = true }
                    .buttonStyle(.textLink)
            }

            recoverySection

            if (account.currentPack?.members.count ?? 0) > 1 {
                Button("Rudel verlassen", role: .destructive) { confirmsLeave = true }
                    .buttonStyle(DestructiveButtonStyle(compact: true))
            }
        }
        .onAppear {
            myName = account.currentPack?.members.first { $0.id == account.me }?.name ?? ""
            if myName == "Rudelmitglied" { myName = "" }
        }
        .onChange(of: account.currentPack?.members.first { $0.id == account.me }?.name) { _, name in
            if myName.isEmpty, let name, name != "Rudelmitglied" { myName = name }
        }
        .confirmationDialog("Einladungslinks ungültig machen?", isPresented: $confirmsRevoke, titleVisibility: .visible) {
            Button("Ungültig machen", role: .destructive) {
                run {
                    try await account.revokeInvites()
                    invite = nil
                    inviteExpires = nil
                }
            }
        } message: {
            Text(account.currentPack?.openInvites == 1
                 ? String(localized: "Mit dem offenen Einladungslink kommt dann niemand mehr ins Rudel. Wer schon dabei ist, bleibt.")
                 : String(localized: "Mit den \(account.currentPack?.openInvites ?? 0) offenen Einladungslinks kommt dann niemand mehr ins Rudel. Wer schon dabei ist, bleibt."))
        }
        .confirmationDialog("Rudel verlassen?", isPresented: $confirmsLeave, titleVisibility: .visible) {
            // Nur ich bin Besitzer:in: Das Rudel an jemanden übertragen, sonst bleibt es ohne Besitzer:innen.
            if let last = lastOwnerEntry {
                ForEach(last.others) { m in
                    Button(String(localized: "An \(m.name) übertragen und verlassen")) { run { try await account.leave(transferTo: m.id) } }
                }
                Button(String(localized: "Ohne Übertragen verlassen"), role: .destructive) { run { try await account.leave() } }
            } else {
                Button("Verlassen", role: .destructive) { run { try await account.leave() } }
            }
        } message: {
            Text(leaveText)
        }
    }

    /// Nur ich bin Besitzer:in des aktuellen Rudels, und es sind noch andere darin.
    private var lastOwnerEntry: (pack: Pack, dog: String, others: [Member])? {
        account.packsWhereLastOwner.first { $0.pack.id == account.currentPack?.id }
    }

    private var leaveText: String {
        let base = dogs.hasSeveral
            ? String(localized: "\(dogs.name(of: store)) verschwindet mit Terminen und Runden von diesem Gerät. Die anderen im Rudel behalten alles.")
            : String(localized: "Die gemeinsamen Termine verschwinden von diesem Gerät. Die anderen behalten sie.")
        guard lastOwnerEntry != nil else { return base }
        return String(localized: "Nur du bist Besitzer:in. Übertrag das Rudel an jemanden, sonst kann niemand mehr einladen oder Rollen ändern. Hundesitter:innen behalten den Zugang bis zum Ende ihres Zeitraums.") + "\n\n" + base
    }

    /// Was Hundesitter:innen dürfen – je nachdem, ob sie alles oder nur das Nötige sehen.
    static func roleText(limited: Bool) -> String {
        (limited
         ? String(localized: "Hundesitter:innen sehen das Nötige für den Alltag (ohne Tagebuch, Gewicht, Impfungen, Entwurmung, Dokumente und Läufigkeit) und tragen ein.")
         : String(localized: "Hundesitter:innen sehen alles und tragen ein."))
        + " " + String(localized: "Sie bekommen nur Mitteilungen, die sie selbst einschalten. Besitzer:innen bekommen alle Mitteilungen, laden ein und vergeben Rollen.")
    }

    /// Der Text zum geteilten Link – mit dem Ende, das der Server vergeben hat.
    static func shareText(_ expires: Date?) -> String {
        guard let expires else { return String(localized: "Mit diesem Link kommst du in unser Rudel. Er gilt einen Tag.") }
        return String(localized: "Mit diesem Link kommst du in unser Rudel. Er gilt bis \(expires.formatted(.dateTime.weekday(.wide).hour().minute())) Uhr.")
    }

    /// Als Besitzer:in: was Hundesitter:innen sehen. „Nur das Nötige“ für jemanden, der nur füttert und Gassi geht.
    private func scopeSection(_ pack: Pack) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Was Hundesitter:innen sehen").font(.footnote.weight(.semibold)).foregroundStyle(Palette.ink2)
            Picker("Was Hundesitter:innen sehen", selection: Binding(get: { pack.isLimited ? "limited" : "all" }, set: { scope in
                run { try await account.setScope(scope) }
            })) {
                Text("Alles").tag("all")
                Text("Nur das Nötige").tag("limited")
            }
            .pickerStyle(.segmented)
            .disabled(working)
            Text(pack.isLimited
                 ? String(localized: "Ohne Tagebuch, Gewicht, Impfungen, Entwurmung, Dokumente und Läufigkeit.")
                 : String(localized: "Hundesitter:innen sehen alles, was im Rudel eingetragen ist."))
                .font(.subheadline).foregroundStyle(Palette.ink2)
        }
    }

    private var syncLine: String {
        if account.syncing { return String(localized: "Wird abgeglichen …") }
        if let e = account.lastError { return e }
        guard let d = account.lastSync else { return String(localized: "Noch nicht abgeglichen") }
        return String(localized: "Abgeglichen um \(d.formatted(date: .omitted, time: .shortened)) Uhr")
    }

    /// „12. Nov. – 18. Nov.“, „bis 18. Nov.“, „ab 12. Nov.“
    static func span(_ m: Member) -> String {
        switch (m.fromDay, m.untilDay) {
        case let (a?, b?): "\(a.shortText) – \(b.shortText)"
        case let (nil, b?): String(localized: "bis \(b.shortText)")
        case let (a?, nil): String(localized: "ab \(a.shortText)")
        default: String(localized: "ohne Zeitraum")
        }
    }

    static func since(_ seconds: Int) -> String {
        Day(date: Date(timeIntervalSince1970: TimeInterval(seconds))).shortText
    }

    /// Nur solange der Schlüssel fehlt, zählt eine Eingabe als angefangen.
    private var recoveryPending: Bool { account.keyMissing && !recoveryInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Prüft den eingegebenen Wiederherstellungsschlüssel und stellt die Daten wieder her. `false` mit Hinweis, wenn er nicht passt.
    @discardableResult
    private func restore() async -> Bool {
        guard !working else { return false }
        working = true
        message = nil
        defer { working = false }
        do {
            try await account.restore(code: recoveryInput)
            recoveryInput = ""
            markRecoverySaved()
            return true
        } catch {
            message = Self.text(for: error)
            return false
        }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        working = true
        message = nil
        Task {
            do { try await work() } catch { message = Self.text(for: error) }
            working = false
        }
    }

    static func text(for error: Error) -> String {
        switch error as? RecoveryCode.Failure {
        case .invalid: return String(localized: "Dieser Schlüssel stimmt nicht. Prüf jedes Zeichen noch einmal.")
        case .wrongPack: return String(localized: "Dieser Schlüssel gehört zu einem anderen Rudel.")
        case .cannotCheck: return String(localized: "Im Rudel liegt noch nichts, woran sich der Schlüssel prüfen lässt. Öffne lieber einen Einladungslink von einem Gerät, das schon dabei ist.")
        case nil: break
        }
        return switch error as? Api.Failure {
        case .offline: String(localized: "Keine Verbindung. Prüf dein Netz und versuch es gleich noch einmal.")
        case .server("bad_code"): String(localized: "Der Code stimmt nicht.")
        case .server("too_many_tries"): String(localized: "Zu viele Versuche. Fordere einen neuen Link an.")
        case .server("expired"): String(localized: "Der Link ist abgelaufen. Fordere einen neuen an.")
        case .server("rate_limited"): String(localized: "Zu viele Anfragen. Warte ein paar Minuten.")
        case .server("invalid_email"): String(localized: "Diese Adresse stimmt nicht.")
        case .server("invite_used"): String(localized: "Diese Einladung wurde schon benutzt. Bitte um eine neue.")
        case .server("invite_expired"): String(localized: "Diese Einladung ist abgelaufen. Bitte um eine neue.")
        case .server("invite_revoked"): String(localized: "Dieser Link gilt nicht mehr. Bitte um einen neuen.")
        case .server("not_owner"): String(localized: "Das dürfen nur Besitzer:innen.")
        case .server("not_sitter"): String(localized: "Einen Zeitraum gibt es nur für Hundesitter:innen.")
        case .server("bad_name"): String(localized: "Dieser Name geht nicht. Versuch einen anderen.")
        case .server("keychain"): String(localized: "Der Schlüssel ließ sich auf diesem Gerät nicht sichern. Versuch es noch einmal.")
        case .server("too_large"): String(localized: "Das ist zu groß. Nimm ein kleineres Foto oder kürz den Text.")
        case .notStarted(let from): Account.notStartedText(from)
        case .server("invite_unknown"): String(localized: "Diese Einladung gibt es nicht.")
        case .server("pack_full"): String(localized: "Das Rudel ist voll.")
        case .server("key_missing"): String(localized: "Auf diesem Gerät fehlt der Schlüssel des Rudels.")
        case .server("use_code"): String(localized: "Gib den Code aus der Mail hier in der App ein.")
        default: String(localized: "Das hat nicht geklappt. Versuch es gleich noch einmal.")
        }
    }
}

/// Hundesitter:in einladen, auf Wunsch nur für einen Zeitraum. Danach ist die Person von selbst wieder draußen.
struct SitterInviteSheet: View {
    var onInvite: (Day?, Day?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var limited = false
    @State private var from = Date()
    @State private var until = Date().addingTimeInterval(6 * 86400)

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Zeitraum", isOn: $limited.animation())
                    if limited {
                        DatePicker("Von", selection: $from, in: Calendar.gregorianLocal.startOfDay(for: Date())..., displayedComponents: .date)
                        DatePicker("Bis", selection: $until, in: from..., displayedComponents: .date)
                    }
                } footer: {
                    Text(limited
                         ? String(localized: "Nach dem letzten Tag kommt die Person nicht mehr an die Daten. Ändern lässt sich der Zeitraum jederzeit im Rudel.")
                         : String(localized: "Ohne Zeitraum bleibt die Person im Rudel, bis du sie herausnimmst."))
                }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.paper)
            .glassBar(String(localized: "Hundesitter:in einladen")) {
                BarTextItem(title: String(localized: "Abbrechen"), cancel: true) { dismiss() }
                BarTextItem(title: String(localized: "Einladen")) {
                    onInvite(limited ? Day(date: from) : nil, limited ? max(Day(date: until), Day(date: from)) : nil)
                    dismiss()
                }
            }
        }
        .tint(Palette.accentText)
        .presentationDetents([.medium])
    }
}
