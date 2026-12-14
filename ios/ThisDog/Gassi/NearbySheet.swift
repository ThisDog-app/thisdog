import CoreImage.CIFilterBuiltins
import SwiftUI

/// Die Ansicht zu „Hund in der Nähe“: Beide tippen darauf, sehen sich und werden mit einem Tipp Freunde.
/// Klappt das nicht, zeigt einer einen QR-Code, und der andere hält die Kamera drauf.
struct NearbySheet: View {
    @Environment(Account.self) private var account
    @Environment(DogStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var share = NearbyShare()
    /// Der Link, den der QR-Code zeigt.
    @State private var qr: String?
    @State private var loadingQR = false
    @State private var qrFailed = false

    private var dogName: String { store.profile.name.isEmpty ? String(localized: "Dein Hund") : store.profile.name }
    private var signedIn: Bool { if case .signedIn = account.state { true } else { false } }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("Wer spielt da mit \(dogName)?")
                        .font(.display(30, weight: .medium))
                        .foregroundStyle(Palette.ink)
                    if signedIn || isDemo {
                        status
                        qrSection
                    } else {
                        Text("Damit \(dogName) Freunde finden kann, legt ThisDog ein Konto ohne E-Mail an. Das dauert nur einen Moment.")
                            .font(.body).foregroundStyle(Palette.ink2)
                        Button {
                            creating = true
                            Task {
                                do { try await account.ensureAccount(); startSharing() } catch { createFailed = true }
                                creating = false
                            }
                        } label: {
                            Text(creating ? String(localized: "Einen Moment …") : String(localized: "Weiter"))
                        }
                        .buttonStyle(.confirm)
                        .disabled(creating)
                        if createFailed {
                            Text("Das hat nicht geklappt. Prüf die Verbindung und versuch es noch einmal.")
                                .font(.subheadline).foregroundStyle(Palette.danger)
                        }
                    }
                }
                .padding(24)
                .frame(maxWidth: 520, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(Palette.paper)
            .tint(Palette.accentText)
            .glassBar { BarTextItem(title: String(localized: "Fertig")) { dismiss() } }
        }
        .onAppear { startSharing() }
        .onDisappear { share.stop() }
        #if DEBUG
        .onChange(of: share.peers) { _, peers in
            // Für den Test mit zwei Simulatoren: `-hundnah frage` fragt den ersten, den es findet.
            if ProcessInfo.processInfo.arguments.contains("frage"), let p = peers.first, share.phase == .searching { share.ask(p) }
        }
        .onChange(of: share.request?.id) { _, id in
            if ProcessInfo.processInfo.arguments.contains("annehmen"), id != nil { share.answer(true) }
        }
        #endif
        .alert("\(share.request?.name ?? "Ein Hund") möchte \(dogName) kennenlernen",
               isPresented: Binding(get: { share.request != nil }, set: { _ in })) {
            Button("Freunde werden") { share.answer(true) }
            Button("Nein danke", role: .cancel) { share.answer(false) }
        } message: {
            Text("Ihr seht euch dann auf der Karte, solange ihr beide Gassi geht.")
        }
    }

    @State private var creating = false
    @State private var createFailed = false
    @State private var started = false

    private func startSharing() {
        guard signedIn || isDemo, !started else { return }
        started = true
        share.makeLink = { [friends = account.friends] in
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("-hundnah") { return URL(string: "https://thisdog.app/freund/probe#k=probe")! }
                #endif
                return try await friends.invite()
            }
            share.acceptLink = { [account] url in
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("-hundnah") { print("Hund in der Nähe: Link angekommen", url); return }
                #endif
                account.open(url)
            }
        share.start(dogName: dogName, photo: store.avatarImage(Avatar.dog))
    }

    private var isDemo: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-hundnah")
        #else
        false
        #endif
    }

    @ViewBuilder
    private var status: some View {
        switch share.phase {
        case .searching:
            Text("Tippt jetzt beide auf „Hund in der Nähe“. Andere sehen nur den Namen \(dogName), solange diese Ansicht offen ist. Beim ersten Mal fragt dein Telefon, ob ThisDog Geräte im lokalen Netzwerk finden darf – das braucht es dafür.")
                .font(.body).foregroundStyle(Palette.ink2)
            if share.peers.isEmpty {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("Wir schauen, wer in der Nähe ist …").font(.subheadline).foregroundStyle(Palette.ink2)
                }
                .padding(.vertical, 8)
            }
            ForEach(share.peers) { peer in
                Button {
                    share.ask(peer)
                } label: {
                    HStack(spacing: 12) {
                        AvatarView(image: nil, name: peer.name, size: 44, isDog: true)
                        Text(peer.name).font(.display(19, weight: .medium, relativeTo: .body)).foregroundStyle(Palette.ink)
                        Spacer()
                        Text("Hallo sagen").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.accentText)
                    }
                    .padding(12)
                    .background(Palette.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        case .connecting(let name):
            HStack(spacing: 12) {
                ProgressView()
                Text("Wir fragen bei \(name) nach …").font(.body).foregroundStyle(Palette.ink2)
            }
        case .friends(let name):
            Text("\(dogName) und \(name) sind jetzt Freunde.")
                .font(.display(22, weight: .medium)).foregroundStyle(Palette.ink)
            Text("Ihr seht euch auf der Karte, solange ihr beide Gassi geht.")
                .font(.body).foregroundStyle(Palette.ink2)
        case .failed(let text):
            Text(text).font(.body).foregroundStyle(Palette.danger)
        }
    }

    @ViewBuilder
    private var qrSection: some View {
        if case .friends = share.phase {
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: 12) {
                if let qr {
                    Text("Der andere Mensch hält einfach die Kamera seines Telefons drauf. Der Code gilt für einen Hund.")
                        .font(.subheadline).foregroundStyle(Palette.ink2)
                    QRCodeView(text: qr, label: String(localized: "QR-Code zum Freundewerden"))
                        .frame(maxWidth: 288)
                        .frame(maxWidth: .infinity)
                } else {
                    Text("Keiner taucht auf, oder dein Gegenüber hat ein Android-Telefon?")
                        .font(.subheadline).foregroundStyle(Palette.ink2)
                    Button(loadingQR ? String(localized: "Einen Moment …") : String(localized: "QR-Code zeigen")) { makeQR() }
                        .buttonStyle(.secondary)
                        .disabled(loadingQR)
                    if qrFailed {
                        Text("Dafür braucht es gerade eine Internetverbindung.")
                            .font(.subheadline).foregroundStyle(Palette.danger)
                    }
                }
            }
            .padding(.top, 12)
        }
    }

    private func makeQR() {
        loadingQR = true
        qrFailed = false
        Task {
            defer { loadingQR = false }
            if let url = try? await share.makeLink?() {
                qr = url.absoluteString
            } else {
                qrFailed = true
            }
        }
    }
}
