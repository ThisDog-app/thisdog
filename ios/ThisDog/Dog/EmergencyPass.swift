import CoreImage.CIFilterBuiltins
import CryptoKit
import SwiftUI
import UIKit

/// Was auf der Seite hinter dem QR-Code steht – genau diese Felder gehen an den Server, sonst nichts.
struct EmergencySnapshot: Codable, Hashable {
    var name = "", breed = "", sex = "", age = "", chip = ""
    var ownerName = "", ownerPhone = "", vetName = "", vetPhone = ""
    var important = "", meds = "", note = ""
    var lostSince = "", lostWhere = "", lostNote = ""

    @MainActor
    init(store: DogStore) {
        let p = store.profile
        name = p.name
        breed = p.breed
        sex = p.sexLabel ?? ""
        age = p.age() ?? ""
        chip = p.chip
        ownerName = p.ownerName
        ownerPhone = p.ownerPhone
        vetName = p.vetName
        vetPhone = p.vetPhone
        important = p.allergies
        lostSince = p.lostSince
        lostWhere = p.lostWhere
        lostNote = p.lostNote
        // Nur, was gerade gegeben wird: ohne Enddatum oder bis heute oder später.
        let today = Day.today
        meds = store.meds
            .filter { m in Day(iso: m.to).map { $0 >= today } ?? true }
            .map { [$0.name, $0.dose].filter { !$0.isEmpty }.joined(separator: ", ") }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}

struct EmergencyStatus: Decodable, Equatable {
    let active: Bool
    var url: URL?
    var updatedAt: Int?
    var views: Int?
    var lastViewAt: Int?
}

extension Account {
    /// Der Notfallpass gehört zum Rudel eines Hundes; ohne Angabe zum gewählten Hund.
    private func stampKey(_ s: DogStore) -> String { "notfallpass.stand.\(s.packID ?? 0)" }

    func emergencyStatus() async throws -> EmergencyStatus {
        try await api.get("emergency.php", ["action": "status", "pack": String(store.packID ?? 0)])
    }

    @discardableResult
    func publishEmergency(of dog: DogStore? = nil) async throws -> EmergencyStatus {
        struct Body: Encodable { let pack: Int?; let card: EmergencySnapshot; let photo: String? }
        let s = dog ?? store
        let card = EmergencySnapshot(store: s)
        let photo = s.avatars.first { $0.id == Avatar.dog }?.jpeg
        let status: EmergencyStatus = try await api.post("emergency.php", ["action": "publish"], body: Body(pack: s.packID, card: card, photo: photo))
        UserDefaults.standard.set(Self.stamp(card, photo), forKey: stampKey(s))
        return status
    }

    func revokeEmergency() async throws {
        struct Body: Encodable { let pack: Int? }
        let _: EmergencyStatus = try await api.post("emergency.php", ["action": "revoke"], body: Body(pack: store.packID))
        UserDefaults.standard.removeObject(forKey: stampKey(store))
    }

    /// Nach jedem Abgleich eines Hundes: Ist sein Pass freigegeben und hat sich etwas geändert (Telefon, Foto,
    /// Medikament), bekommt die Seite den neuen Stand. Der QR-Code bleibt derselbe.
    /// Hundesitter:innen veröffentlichen nur „vermisst“ (der Server nimmt von ihnen nichts anderes) – deshalb hier nur Besitzer:innen.
    func refreshEmergencyIfNeeded(of s: DogStore) async {
        guard s.packID != nil, isOwner(of: s), let saved = UserDefaults.standard.string(forKey: stampKey(s)) else { return }
        let now = Self.stamp(EmergencySnapshot(store: s), s.avatars.first { $0.id == Avatar.dog }?.jpeg)
        guard now != saved else { return }
        _ = try? await publishEmergency(of: s)
    }

    /// Stabil über App-Starts hinweg (SHA-256): `hashValue` ist je Programmstart anders gesät, dann galt der Pass nach
    /// jedem Start als geändert und wurde neu veröffentlicht.
    static func stamp(_ card: EmergencySnapshot, _ photo: String?) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var data = (try? encoder.encode(card)) ?? Data()
        data.append(Data((photo ?? "").utf8))
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

enum QRCode {
    /// Scharf in jeder Größe: ein Pixel je Modul, vergrößert ohne Glätten.
    static func image(_ text: String, scale: CGFloat = 12) -> UIImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: scale, y: scale)),
              let cg = CIContext().createCGImage(out, from: out.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// Der Notfallpass: die Karte, wie Finder:innen sie sehen, und der QR-Code, der dorthin führt.
struct EmergencyPassScreen: View {
    @Environment(DogStore.self) private var store
    @Environment(Account.self) private var account
    @Environment(\.dismiss) private var dismiss

    @State private var status: EmergencyStatus?
    @State private var working = false
    @State private var message: String?
    @State private var confirmsRevoke = false
    @State private var draft = DogProfile()
    /// Der Stand, von dem `draft` ausging: Gesichert wird nur, was hier geändert wurde – sonst schriebe ein offener
    /// Pass einen veralteten Namen zurück, wenn inzwischen das Profil des Rudels angekommen ist.
    @State private var base = DogProfile()
    @State private var reportsLost = false
    /// Der Stand ließ sich nicht laden (offline): nicht als „nicht freigegeben“ zeigen.
    @State private var unknown = false
    /// Hundesitter:innen vor Betreuungsbeginn: ab wann der Pass für sie erreichbar ist.
    @State private var startsOn: Day?

    /// Ändern, freigeben und sperren dürfen nur Besitzer:innen. Hundesitter:innen können „vermisst“ melden.
    private var owner: Bool { account.isOwner(of: store) }

    /// Nur die hier geänderten Felder, auf den aktuellen Stand.
    private func saveDraft() {
        let merged = store.profile.applying(edits: draft, since: base)
        if merged != store.profile { store.save(merged) }
        base = merged
        draft = merged
    }

    private var signedIn: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-notfall") { return true }
        #endif
        if case .signedIn = account.state { return true } else { return false }
    }

    var body: some View {
        TwoPane(parent: store.profile.name, title: String(localized: "Notfallpass"), rightFirst: true, close: { dismiss() }) {
            // Vorschau: Das Wichtigste auf dieser Seite ist der QR-Code in der anderen Spalte.
            VStack(alignment: .leading, spacing: 6) {
                Text("Ich heiße \(draft.name).").font(.display(40)).foregroundStyle(Palette.ink)
                    .lineLimit(2).minimumScaleFactor(0.7)
            }
            preview
        } right: {
            lost
            qr
            if let message { Text(message).font(.subheadline).foregroundStyle(Palette.danger) }
            if owner {
                fields
                Text("Ändert sich etwas, aktualisiert ThisDog die Seite. Der QR-Code bleibt gleich.")
                    .font(.footnote).foregroundStyle(Palette.ink2)
            } else {
                Text("Was im Notfallpass steht, ändern die Besitzer:innen. Du kannst \(draft.name) als vermisst melden.")
                    .font(.footnote).foregroundStyle(Palette.ink2)
            }
        }
        .task { draft = store.profile; base = draft; await load() }
        // Kommt ein neuer Stand an und hier wurde nichts geändert, zeigt der Pass ihn.
        .onChange(of: store.profile) { _, now in if draft == base { draft = now; base = now } }
        // Kurz nach dem Tippen sichern, nicht bei jedem Buchstaben.
        .task(id: draft) {
            guard draft != base else { return }
            try? await Task.sleep(for: .seconds(0.7))
            guard !Task.isCancelled else { return }
            saveDraft()
        }
        .onDisappear { if draft != base { saveDraft() } }
        .interactiveDismissDisabled(working)
        .sheet(isPresented: $reportsLost) {
            LostDogSheet(profile: draft, asksPhone: owner) { whereSeen, note, phone in
                if draft.ownerPhone.isEmpty, owner { draft.ownerPhone = phone }
                draft.lostSince = LostDog.stamp(Date())
                draft.lostWhere = whereSeen
                draft.lostNote = note
                saveDraft()
                run {
                    try await account.ensureAccount()
                    status = try await account.publishEmergency()
                }
            }
        }
        .confirmationDialog("Notfallpass sperren?", isPresented: $confirmsRevoke, titleVisibility: .visible) {
            Button("Sperren", role: .destructive) { run { try await account.revokeEmergency(); status = EmergencyStatus(active: false) } }
        } message: {
            Text("Gedruckte QR-Codes führen dann ins Leere. Gibst du den Pass wieder frei, bekommt er einen neuen Code.")
        }
    }

    // MARK: Entlaufen

    /// Ganz oben: Ist der Hund weg, zählt nur noch der Steckbrief. Sonst ein ruhiger Button für den Ernstfall.
    @ViewBuilder
    private var lost: some View {
        if draft.isLost {
            VStack(alignment: .leading, spacing: 12) {
                Text("\(draft.name) wird vermisst").font(.display(26, weight: .semibold))
                Text(LostDog.since(draft)).font(.subheadline.weight(.medium)).opacity(0.9)
                if working {
                    ProgressView().tint(Palette.onHealth)
                } else {
                    let url = status?.active == true ? status?.url : nil
                    flyerShare(url: url)
                        .buttonStyle(OnHealthButtonStyle())
                    Text(url != nil
                         ? String(localized: "Für Nachbar:innen, Gassi-Gruppen, Tierheim und Tierärzt:innen in der Nähe. Der Link zeigt Foto, Chipnummer und Telefonnummer – und dass \(draft.name) vermisst wird.")
                         : String(localized: "Ohne Verbindung geht der Steckbrief mit Foto als Text. Den Link reichst du nach, sobald der Notfallpass erreichbar ist."))
                        .font(.footnote).opacity(0.9)
                }
                Button("\(draft.name) ist wieder da") {
                    draft.lostSince = ""; draft.lostWhere = ""; draft.lostNote = ""
                    saveDraft()
                    run { status = try await account.publishEmergency() }
                }
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 44)
                .buttonStyle(.plain)
            }
            .foregroundStyle(Palette.onHealth)
            .padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.kind(.health), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        } else {
            Button { reportsLost = true } label: {
                Label("\(draft.name.isEmpty ? String(localized: "Hund") : draft.name) ist entlaufen", icon: "notfall")
            }
            .buttonStyle(.destructive)
            .disabled(working)
        }
    }

    /// Den Steckbrief teilen: mit Link, wenn der Pass erreichbar ist; sonst Text und Foto, damit im Ernstfall nichts wartet.
    @ViewBuilder
    private func flyerShare(url: URL?) -> some View {
        let text = LostDog.flyer(EmergencySnapshot(store: store), url: url)
        let label = Label("Steckbrief teilen", icon: "teilen")
        if url == nil, let photo = store.avatarImage(Avatar.dog) {
            ShareLink(item: Image(uiImage: photo), message: Text(text),
                      preview: SharePreview(String(localized: "\(draft.name) wird vermisst"), image: Image(uiImage: photo))) { label }
        } else {
            ShareLink(item: text) { label }
        }
    }

    // MARK: Bearbeiten

    private var fields: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Was Finder:innen sehen").font(.display(20, weight: .semibold)).foregroundStyle(Palette.ink)
            group(String(localized: "Wen anrufen?")) {
                field(String(localized: "Dein Name"), $draft.ownerName, content: .givenName)
                field(String(localized: "Telefon"), $draft.ownerPhone, keyboard: .phonePad, content: .telephoneNumber)
            }
            group(String(localized: "Wichtig")) {
                field(String(localized: "Allergien, Unverträglichkeiten, Vorerkrankungen"), $draft.allergies)
            }
            group(String(localized: "Chip")) {
                field(String(localized: "Chipnummer"), $draft.chip, keyboard: .numberPad)
            }
            group(String(localized: "Tierarztpraxis")) {
                field(String(localized: "Praxis"), $draft.vetName)
                field(String(localized: "Telefon"), $draft.vetPhone, keyboard: .phonePad)
            }
        }
    }

    private func group<C: View>(_ title: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.footnote.weight(.semibold)).foregroundStyle(Palette.ink2)
            c()
        }
    }

    private func field(_ title: String, _ text: Binding<String>, keyboard: UIKeyboardType = .default, content: UITextContentType? = nil) -> some View {
        TextField(title, text: text)
            .keyboardType(keyboard)
            .textContentType(content)
            .padding(14)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: QR-Code

    @ViewBuilder
    private var qr: some View {
        if !signedIn {
            card {
                Text("Damit Finder:innen die Seite öffnen können, liegt sie auf thisdog.app. Dafür legt ThisDog ein Konto für dieses Telefon an, ohne E-Mail und ohne Passwort.")
                    .font(.subheadline).foregroundStyle(Palette.ink2)
                Button("Weiter") { run { try await account.ensureAccount(); await load() } }
                    .buttonStyle(.confirm)
                    .disabled(working)
            }
        } else if let startsOn {
            card {
                Text("Deine Betreuung beginnt am \(startsOn.shortText). Ab dann siehst du hier den Notfallpass.")
                    .font(.subheadline).foregroundStyle(Palette.ink2)
            }
        } else if unknown {
            card {
                Text("Stand unbekannt").font(.headline).foregroundStyle(Palette.ink)
                Text("Ob der Notfallpass freigegeben ist, ließ sich gerade nicht laden. Prüf die Verbindung und versuch es noch einmal.")
                    .font(.subheadline).foregroundStyle(Palette.ink2)
                Button("Erneut laden") { run { await load() } }
                    .buttonStyle(.level(.secondary))
                    .disabled(working)
            }
        } else if let status, status.active, let url = status.url {
            card {
                // In einer schmalen Spalte untereinander, statt Wörter zu trennen.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: 18) { qrImage(url); qrState(status) }
                    VStack(alignment: .leading, spacing: 12) { qrImage(url); qrState(status) }
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { qrButtons(url) }
                    VStack(alignment: .leading, spacing: 10) { qrButtons(url) }
                }
                if owner {
                    Button("Notfallpass sperren", role: .destructive) { confirmsRevoke = true }
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.destructiveText)
                }
            }
        } else if status != nil, !owner {
            card {
                Text("Den Notfallpass geben die Besitzer:innen frei. Wird \(draft.name) vermisst, kannst du es trotzdem oben melden – das Rudel sieht es sofort.")
                    .font(.subheadline).foregroundStyle(Palette.ink2)
            }
        } else if status != nil {
            card {
                Text("Mit einem QR-Code am Halsband sieht jeder, der \(store.profile.name) findet, wen er anrufen soll – ohne App, ohne Anmeldung. Wenn jemand den Pass öffnet, bekommt das Rudel eine Mitteilung.")
                    .font(.subheadline).foregroundStyle(Palette.ink2)
                Button("Notfallpass freigeben") { run { status = try await account.publishEmergency() } }
                    .buttonStyle(.accent)
                    .disabled(working || store.profile.ownerPhone.isEmpty)
                if store.profile.ownerPhone.isEmpty {
                    Text("Trag zuerst eine Telefonnummer ein, sonst kann dich niemand anrufen.")
                        .font(.footnote).foregroundStyle(Palette.ink2)
                }
            }
        } else {
            ProgressView().frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private func qrImage(_ url: URL) -> some View {
        if let img = QRCode.image(url.absoluteString) {
            Image(uiImage: img).interpolation(.none).resizable().scaledToFit()
                .frame(width: 148, height: 148)
                .padding(10).background(.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .accessibilityLabel("QR-Code zum Notfallpass")
        }
    }

    private func qrState(_ s: EmergencyStatus) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Freigegeben").font(.headline).foregroundStyle(Palette.ink).fixedSize()
            Text(viewsLine(s)).font(.subheadline).foregroundStyle(Palette.ink2).frame(minWidth: 96, alignment: .leading)
        }
    }

    @ViewBuilder
    private func qrButtons(_ url: URL) -> some View {
        if let img = QRCode.image(url.absoluteString, scale: 24) {
            ShareLink(item: Image(uiImage: img), preview: SharePreview(String(localized: "Notfallpass von \(store.profile.name)"), image: Image(uiImage: img))) {
                Label("QR-Code teilen", icon: "teilen").lineLimit(1).fixedSize()
            }
            .buttonStyle(.level(.secondary))
        }
        Link(destination: url) { Label("Seite ansehen", icon: "kompass").lineLimit(1).fixedSize() }.buttonStyle(.level(.quiet))
    }

    private func viewsLine(_ s: EmergencyStatus) -> String {
        guard let n = s.views, n > 0 else { return String(localized: "Noch nicht geöffnet.") }
        let when = s.lastViewAt.map { Date(timeIntervalSince1970: TimeInterval($0)).formatted(.relative(presentation: .named)) } ?? ""
        return n == 1 ? String(localized: "Einmal geöffnet, \(when).") : String(localized: "\(n)-mal geöffnet, zuletzt \(when).")
    }

    // MARK: Vorschau

    private var preview: some View {
        let s = EmergencySnapshot(store: store)
        return VStack(alignment: .leading, spacing: 12) {
            Text("So sehen es Finder:innen").font(.display(20, weight: .semibold)).foregroundStyle(Palette.ink)
            if !s.ownerPhone.isEmpty {
                Text("\(s.ownerName.isEmpty ? String(localized: "Anrufen") : String(localized: "\(s.ownerName) anrufen"))  \(s.ownerPhone)")
                    .font(.headline).foregroundStyle(Palette.onAccent)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(Palette.accent, in: Capsule())
            }
            if !s.important.isEmpty || !s.meds.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    if !s.important.isEmpty { row(String(localized: "Wichtig"), s.important, alarm: true) }
                    if !s.meds.isEmpty { row(String(localized: "Medikamente"), s.meds, alarm: true) }
                }
                .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.kind(.health).opacity(0.12), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 10) {
                row(String(localized: "Chipnummer"), s.chip.isEmpty ? String(localized: "nicht eingetragen") : s.chip)
                row(String(localized: "Tierarztpraxis"), [s.vetName, s.vetPhone].filter { !$0.isEmpty }.joined(separator: "\n").isEmpty ? String(localized: "nicht eingetragen") : [s.vetName, s.vetPhone].filter { !$0.isEmpty }.joined(separator: "\n"))
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }

    private func row(_ label: String, _ value: String, alarm: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.footnote.weight(.semibold)).foregroundStyle(alarm ? Palette.danger : Palette.ink2)
            Text(value).font(.body.weight(.semibold)).foregroundStyle(Palette.ink)
        }
    }

    private func card<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 16, content: c)
            .padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private func load() async {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-notfall") {
            status = EmergencyStatus(active: true, url: URL(string: "https://thisdog.app/notfall/Beispiel4Dv25Q20hzybK"), updatedAt: nil, views: 0, lastViewAt: nil)
            return
        }
        #endif
        guard signedIn else { return }
        do {
            var s = try await account.emergencyStatus()
            if s.active { await account.refreshEmergencyIfNeeded(of: store); s = (try? await account.emergencyStatus()) ?? s }
            status = s
            unknown = false
            startsOn = nil
        } catch Api.Failure.notStarted(let from) {
            // Kein Fehler: Die Betreuung hat nur noch nicht begonnen.
            startsOn = from.flatMap { Day(iso: $0) } ?? .today
        } catch {
            // Nicht „nicht freigegeben“ zeigen: Der Pass kann längst freigegeben sein.
            unknown = true
        }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        working = true
        message = nil
        Task {
            do { try await work() } catch Api.Failure.server("not_owner") {
                message = String(localized: "Den Notfallpass geben die Besitzer:innen frei.")
            } catch { message = String(localized: "Das hat nicht geklappt. Prüf die Verbindung und versuch es gleich noch einmal.") }
            working = false
        }
    }
}

/// „Steckbrief teilen“ auf dem roten Vermisst-Banner: helle Fläche, rote Schrift – hell und dunkel ≥ 4,5:1.
private struct OnHealthButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(Palette.kind(.health))
            .padding(.horizontal, 20).padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(Palette.onHealth, in: Capsule())
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}
