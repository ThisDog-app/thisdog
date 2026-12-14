import SwiftUI

/// Ein Mitglied des Rudels: Rolle und Mitteilungen.
///
/// Besitzer:innen legen für jedes Mitglied fest, welche Mitteilungen es bekommen *darf*, und vergeben Rollen. Jedes
/// Mitglied schaltet für sich ein, welche es *will*. Hundesitter:innen haben anfangs nichts eingeschaltet – sie bekommen nur, was sie selbst wollen.
struct MemberSheet: View {
    let memberID: Int
    @Environment(Account.self) private var account
    @Environment(\.dismiss) private var dismiss
    @State private var working = false
    @State private var message: String?
    @State private var confirmsRemove = false
    /// Zeitraum in Bearbeitung (`nil`: wie im Rudel).
    @State private var spanOn: Bool?
    @State private var spanFrom: Date?
    @State private var spanUntil: Date?
    @State private var confirmsDiscard = false

    private var member: Member? { account.currentPack?.members.first { $0.id == memberID } }
    private var isMe: Bool { memberID == account.me }
    /// Ein geänderter, noch nicht gesicherter Zeitraum: Er ginge beim Schließen sonst still verloren.
    private var spanPending: Bool { account.isOwner && (spanFrom != nil || spanUntil != nil) }

    var body: some View {
        NavigationStack {
            Form {
                if let m = member {
                    if account.isOwner {
                        Section {
                            Picker("Rolle", selection: Binding(get: { m.isOwner ? "owner" : "sitter" }, set: { role in
                                run {
                                    // Besitzer:innen haben keinen Zeitraum: Sonst flöge, wer vom Hundesitten befördert wurde, nach
                                    // dem alten Ende still aus dem Rudel.
                                    if role == "owner", m.hasSpan { try? await account.setAccess(of: m.id, from: nil, until: nil) }
                                    spanOn = nil; spanFrom = nil; spanUntil = nil
                                    try await account.setRole(role, of: m.id)
                                }
                            })) {
                                Text("Besitzer:in").tag("owner")
                                Text("Hundesitter:in").tag("sitter")
                            }
                            .pickerStyle(.segmented)
                        } header: { Text("Rolle") } footer: {
                            Text(m.isOwner
                                 ? String(localized: "Besitzer:innen laden ein, vergeben Rollen und legen fest, wer welche Mitteilungen bekommen darf.")
                                 : PackScreen.roleText(limited: account.currentPack?.isLimited == true))
                        }
                    }
                    if !m.isOwner, account.isOwner || m.hasSpan { spanSection(m) }
                    if isMe { mine(m) } else if account.isOwner { allowed(m); removeSection(m) }
                    if let message {
                        Section { Text(message).foregroundStyle(Palette.danger) }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.paper)
            .disabled(working)
            .glassBar(member.map { isMe ? String(localized: "Du im Rudel") : $0.name } ?? "") {
                BarTextItem(title: String(localized: "Fertig")) { if spanPending { confirmsDiscard = true } else { dismiss() } }
            }
        }
        .discardGuard(hasChanges: spanPending, confirm: $confirmsDiscard, wording: .span, save: {
            guard let m = member, await saveSpan(m) else { return false }
            dismiss()
            return true
        }) { dismiss() }
        .tint(Palette.accentText)
        .presentationDetents([.medium, .large])
    }

    /// Der Betreuungszeitraum von Hundesitter:innen. Besitzer:innen ändern ihn; Hundesitter:innen sehen ihn nur.
    @ViewBuilder
    private func spanSection(_ m: Member) -> some View {
        if account.isOwner {
            Section {
                Toggle("Zeitraum", isOn: Binding(get: { spanOn ?? m.hasSpan }, set: { on in
                    spanOn = on
                    if !on, m.hasSpan { run { try await account.setAccess(of: m.id, from: nil, until: nil) } }
                    if on { spanFrom = m.fromDay?.date ?? Date(); spanUntil = m.untilDay?.date ?? Date().addingTimeInterval(6 * 86400) }
                }))
                if spanOn ?? m.hasSpan {
                    DatePicker("Von", selection: Binding(get: { spanFrom ?? m.fromDay?.date ?? Date() }, set: { spanFrom = $0 }), displayedComponents: .date)
                    DatePicker("Bis", selection: Binding(get: { spanUntil ?? m.untilDay?.date ?? Date() }, set: { spanUntil = $0 }),
                               in: (spanFrom ?? m.fromDay?.date ?? Date())..., displayedComponents: .date)
                    if spanFrom != nil || spanUntil != nil {
                        Button("Zeitraum sichern") { Task { await saveSpan(m) } }
                    }
                }
            } header: { Text("Zeitraum") } footer: {
                Text((spanOn ?? m.hasSpan)
                     ? String(localized: "Nach dem letzten Tag kommt \(m.name) nicht mehr an die Daten.")
                     : String(localized: "Ohne Zeitraum bleibt \(m.name) im Rudel, bis du die Person herausnimmst."))
            }
        } else {
            Section("Zeitraum") { Text(PackScreen.span(m)) }
        }
    }

    /// Die eigenen Mitteilungen. Was die Besitzer:innen nicht freigegeben haben, bleibt aus.
    private func mine(_ m: Member) -> some View {
        Section {
            ForEach(NotifyKind.allCases) { kind in
                let allowed = (m.notifyAllowed ?? []).contains(kind.rawValue)
                // Besitzer:innen dürfen sich selbst alles erlauben; Hundesitter:innen nur, was freigegeben ist.
                let usable = allowed || m.isOwner
                Toggle(isOn: Binding(get: { allowed && (m.notifyWanted ?? []).contains(kind.rawValue) }, set: { on in
                    var wanted = Set(m.notifyWanted ?? [])
                    if on { wanted.insert(kind.rawValue) } else { wanted.remove(kind.rawValue) }
                    let list = NotifyKind.allCases.map(\.rawValue).filter(wanted.contains)
                    var allow: [String]? = nil
                    if on, !allowed, m.isOwner { allow = NotifyKind.allCases.map(\.rawValue).filter { (m.notifyAllowed ?? []).contains($0) || $0 == kind.rawValue } }
                    run {
                        try await account.setNotify(of: m.id, allowed: allow, wanted: list)
                        if on { await PushRegistration.askPermission() }
                    }
                })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(kind.title)
                        Text(usable ? kind.detail : String(localized: "Von den Besitzer:innen nicht freigegeben."))
                            .font(.footnote).foregroundStyle(Palette.ink2)
                    }
                }
                .disabled(!usable)
            }
        } header: { Text("Meine Mitteilungen") } footer: {
            Text("Gilt für dieses Rudel. Ob Mitteilungen überhaupt erscheinen, legst du außerdem in den Einstellungen deines Telefons fest.")
        }
    }

    /// Als Besitzer:in: was dieses Mitglied bekommen darf. Ob es das auch will, entscheidet es selbst.
    private func allowed(_ m: Member) -> some View {
        Section {
            ForEach(NotifyKind.allCases) { kind in
                Toggle(isOn: Binding(get: { (m.notifyAllowed ?? []).contains(kind.rawValue) }, set: { on in
                    var set = Set(m.notifyAllowed ?? [])
                    if on { set.insert(kind.rawValue) } else { set.remove(kind.rawValue) }
                    run { try await account.setNotify(of: m.id, allowed: NotifyKind.allCases.map(\.rawValue).filter(set.contains)) }
                })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(kind.title)
                        Text(kind.detail).font(.footnote).foregroundStyle(Palette.ink2)
                    }
                }
            }
        } header: { Text("Darf Mitteilungen bekommen bei") } footer: {
            let on = m.notifies.map(\.title)
            Text(on.isEmpty
                 ? String(localized: "\(m.name) bekommt gerade keine Mitteilungen. Einschalten kann \(m.name) sie selbst.")
                 : String(localized: "\(m.name) bekommt gerade: \(on.joined(separator: ", ")). Was davon, entscheidet \(m.name) selbst."))
        }
    }

    /// Als Besitzer:in: jemanden aus dem Rudel nehmen – mit Rückfrage.
    private func removeSection(_ m: Member) -> some View {
        Section {
            Button(String(localized: "Aus dem Rudel entfernen"), role: .destructive) { confirmsRemove = true }
                .buttonStyle(.destructiveText)
                .accessibilityIdentifier("mitglied-entfernen")
        }
        .confirmationDialog(String(localized: "\(m.name) aus dem Rudel entfernen?"), isPresented: $confirmsRemove, titleVisibility: .visible) {
            Button(String(localized: "Entfernen"), role: .destructive) {
                run {
                    try await account.remove(member: m.id)
                    dismiss()
                }
            }
        } message: {
            Text("\(m.name) kommt sofort nicht mehr an die Daten des Rudels. Was schon auf dem Telefon von \(m.name) ist, bleibt dort.")
        }
    }

    /// Sichert den geänderten Zeitraum. `false`, wenn es nicht geklappt hat (der Hinweis steht dann unten).
    @discardableResult
    private func saveSpan(_ m: Member) async -> Bool {
        let a = Day(date: spanFrom ?? m.fromDay?.date ?? Date())
        let b = max(a, Day(date: spanUntil ?? m.untilDay?.date ?? Date()))
        working = true
        message = nil
        defer { working = false }
        do {
            try await account.setAccess(of: m.id, from: a, until: b)
            spanFrom = nil; spanUntil = nil
            return true
        } catch {
            message = PackScreen.text(for: error)
            return false
        }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        working = true
        message = nil
        Task {
            do { try await work() } catch {
                message = switch error as? Api.Failure {
                case .server("last_owner"): String(localized: "Ein Rudel braucht mindestens eine Person als Besitzer:in. Übertrag es mit „Rudel verlassen“ an jemanden.")
                case .server("not_owner"): String(localized: "Das dürfen nur Besitzer:innen.")
                case .server("use_leave"): String(localized: "Dich selbst nimmst du mit „Rudel verlassen“ heraus.")
                case .server("not_a_member"): String(localized: "Diese Person ist nicht mehr im Rudel.")
                default: PackScreen.text(for: error)
                }
            }
            working = false
        }
    }
}
