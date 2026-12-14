import CryptoKit
import Foundation
import Intents
import Observation
import UIKit
import UserNotifications

/// Anmeldung, Rudel und Abgleich.
///
/// Ein Konto entsteht ohne E-Mail und ohne Passwort, sobald es gebraucht wird: beim Einladen oder wenn
/// eine Einladung ankommt (`ensureAccount`). Die Sitzung gehört diesem Gerät. Eine E-Mail-Adresse lässt
/// sich jederzeit hinzufügen – nur mit ihr kommt man von einem neuen Telefon wieder an dasselbe Konto.
/// Mit Adresse meldet man sich wie bisher per Link oder Code aus der Mail an.
@MainActor
@Observable
final class Account {
    /// `signedIn(email: nil)`: Konto nur auf diesem Gerät, ohne Adresse.
    enum State: Equatable { case unknown, signedOut, linkSent(email: String), signedIn(email: String?) }

    private(set) var state: State = .unknown
    private(set) var packs: [Pack] = []
    private(set) var me: Int?
    private(set) var syncing = false
    private var resyncRequested = false
    /// Ließ sich beim letzten Abgleich alles öffnen? Nur dann ist klar, was das Rudel nicht hat.
    private(set) var lastSyncComplete = false
    private(set) var lastSync: Date?
    private(set) var lastError: String?

    /// Der Bildschirm „Rudel“ ist offen (von überall aus zu öffnen, auch durch einen Link).
    var presentsPack = false
    /// Eine Mitteilung, die ankam, während die App offen ist – die App zeigt sie selbst an.
    var notice: Notice?
    /// Wohin eine angetippte Mitteilung führt. Bleibt stehen, bis die Oberfläche es aufnimmt – beim Start über eine
    /// Mitteilung gibt es sie noch nicht.
    var target: NoticeTarget?
    /// „Gefüttert · Rückgängig“ nach dem Abhaken der Versorgung (unten, sechs Sekunden).
    var undo: CareUndo?
    /// Der Server hat heute schon Versorgungs-Einträge dieser Hundesitter:in abgelehnt und das Gerät hat es gesagt –
    /// einmal je Hund und Tag genügt („<Hund>|<Tag>“).
    @ObservationIgnored private var refusedHinted: Set<String> = []
    /// Eine Einladung, die ankam, bevor jemand angemeldet war. Sie wird nach dem Anmelden eingelöst.
    private(set) var pendingInvite: String?
    /// Der Rudel-Schlüssel aus dem Einladungslink (hinter dem `#`, nie beim Server).
    @ObservationIgnored private var pendingKey: SymmetricKey?
    /// Das Geheimnis aus einem kurzen Einladungslink (thisdog.app/rudel/#…): Es öffnet den Rudel-Schlüssel, den der
    /// Server beim Beitreten verschlossen mitschickt.
    @ObservationIgnored private var pendingSecret: InviteSecret?
    private(set) var joinMessage: String?
    /// Die Mail mit dem Code ist an diese Adresse unterwegs – auch, wenn man schon angemeldet ist und nur
    /// eine Adresse hinzufügt (dann läuft der Abgleich weiter).
    private(set) var codeFor: String?
    /// Gerade per Einladung ins Rudel gekommen: Der Rudel-Bildschirm fragt dann nach dem Namen.
    var justJoined = false
    /// Rudel, die verschlüsselt sind, für die es auf diesem Gerät aber keinen Schlüssel gibt.
    private(set) var packsMissingKey: Set<Int> = []
    /// Dem Rudel des gewählten Hundes fehlt hier der Schlüssel.
    var keyMissing: Bool { store.packID.map(packsMissingKey.contains) ?? false }

    /// Das Rudel des gewählten Hundes. Ohne Rudel (noch nicht abgeglichen) und mit nur einem Hund das erste.
    var currentPack: Pack? { packs.first { $0.id == store.packID } ?? (dogs.hasSeveral ? nil : packs.first) }

    /// Ein Hund auf diesem Gerät könnte derselbe sein wie einer aus einem Rudel (beim Einrichten getippt, dann
    /// eingeladen). Die App fragt, statt zu raten: zusammenführen oder zwei Hunde.
    struct SameDogQuestion: Identifiable {
        let id = UUID()
        let candidate: DogStore
        let targets: [DogStore]
    }
    var sameDogQuestion: SameDogQuestion?

    @ObservationIgnored let api = Api()
    @ObservationIgnored let dogs: Dogs
    /// Der gewählte Hund: Ihm gelten Rudel-Bildschirm, Einladungen, Notfallpass und Hundefreunde.
    var store: DogStore { dogs.active }
    @ObservationIgnored private var pendingSync: Task<Void, Never>?
    /// Hunde, die ein Rudel übernommen haben: Was das Rudel nach dem ersten vollständigen Abgleich nicht hat
    /// (Profil, Hundebild), gehört dann ihm (`DogStore.claimUnanswered`).
    @ObservationIgnored private var unclaimed: Set<String> = []
    /// Hunde, die in dieser Sitzung vollständig abgeglichen wurden: Nur bei ihnen ist sicher, dass „leer“ auch im Rudel leer heißt.
    @ObservationIgnored private var syncedComplete: Set<String> = []

    /// Hundefreunde: wer befreundet ist, wer gerade unterwegs ist.
    @ObservationIgnored private(set) lazy var friends = Friends(account: self)

    init(dogs: Dogs) {
        self.dogs = dogs
    }

    // MARK: Anmelden

    func refresh() async {
        // Neu installiert: Die Anmeldung kommt aus dem Schlüsselbund zurück, bevor die erste Anfrage geht.
        SessionVault.restore(into: api.session.configuration.httpCookieStorage ?? .shared)
        do {
            let me: Me = try await api.get("auth.php", ["action": "me"])
            if me.signedIn {
                state = .signedIn(email: me.email)
                await loadPacks()
                await sync()
                // Bei jedem Start: Apple kann die Kennung ändern, und der Server soll das Gerät kennen.
                PushRegistration.register()
            } else if case .linkSent = state {
                // bleibt, bis der Link oder der Code kommt
            } else {
                state = .signedOut
                // Der Server kennt die Sitzung nicht mehr: Auch die Sicherung ist dann wertlos.
                SessionVault.clear()
            }
        } catch {
            if state == .unknown { state = .signedOut }
        }
    }

    func requestLink(email: String) async throws {
        struct Body: Encodable { let email: String; let app = true; let hasData: Bool }
        let _: Ok = try await api.post("auth.php", ["action": "request"], body: Body(email: email, hasData: !store.events.isEmpty))
        codeFor = email
        if !isSignedIn { state = .linkSent(email: email) }
    }

    var isSignedIn: Bool { if case .signedIn = state { true } else { false } }
    var hasEmail: Bool { if case .signedIn(let mail?) = state { !mail.isEmpty } else { false } }

    /// Ein Konto für dieses Gerät, falls es noch keins gibt – ohne E-Mail, ohne Mail, ohne Warten.
    func ensureAccount() async throws {
        if state == .unknown { await refresh() }
        if isSignedIn { return }
        struct Started: Decodable { let signedIn: Bool; let email: String? }
        let s: Started = try await api.post("auth.php", ["action": "start"], body: [String: String]())
        state = .signedIn(email: s.email)
        codeFor = nil
        await afterSignIn()
    }

    /// Den Link aus der Mail einlösen (kommt als Universal Link herein).
    func confirm(secret: String) async throws {
        struct Body: Encodable { let t: String }
        struct Answer: Decodable { let email: String? }
        let a: Answer = try await api.post("auth.php", ["action": "confirm"], body: Body(t: secret))
        state = .signedIn(email: a.email)
        codeFor = nil
        await afterSignIn()
    }

    func enterCode(_ code: String) async throws {
        guard let email = codeFor else { return }
        struct Body: Encodable { let email: String; let code: String }
        let _: Ok = try await api.post("auth.php", ["action": "code"], body: Body(email: email, code: code))
        state = .signedIn(email: email)
        codeFor = nil
        await afterSignIn()
    }

    /// Abmelden: Die Gerätekennung für Mitteilungen geht mit, damit dieses Telefon keine Mitteilungen des Kontos mehr
    /// bekommt. Das Cookie verschwindet auch ohne Netz – sonst wäre man beim nächsten Start wieder angemeldet.
    func signOut() async {
        struct Body: Encodable { let token: String? }
        let _: Ok? = try? await api.post("auth.php", ["action": "logout"], body: Body(token: PushRegistration.token))
        forgetLocalSession()
    }

    func startOver() {
        codeFor = nil
        if case .linkSent = state { state = .signedOut }
    }

    /// Konto löschen: E-Mail, Anmeldungen und Gerätekennungen auf dem Server, dazu Rudel, in denen sonst
    /// niemand ist. Die Daten auf diesem Gerät bleiben; die Schlüssel der eigenen Rudel verschwinden.
    /// `transfer`: je Rudel, in dem nur ich Besitzer:in bin, das Mitglied, das Besitzer:in werden soll.
    func deleteAccount(transfer: [Int: Int] = [:]) async throws {
        struct Body: Encodable { let transfer: [String: Int]? }
        let map = Dictionary(uniqueKeysWithValues: transfer.map { (String($0.key), $0.value) })
        let _: Ok = try await api.post("auth.php", ["action": "delete"], body: Body(transfer: map.isEmpty ? nil : map))
        for p in packs { KeyStore.removePackKey(p.id) }
        forgetLocalSession()
    }

    /// Was nach Abmelden oder Konto löschen nicht auf dem Gerät bleiben soll: Sitzung, Cookie, Namen und Bilder der
    /// Rudelmitglieder, Spuren in Siri-Vorschlägen, Wochenwerte im Widget.
    private func forgetLocalSession() {
        SessionVault.clear()
        let jar = api.session.configuration.httpCookieStorage ?? .shared
        for c in jar.cookies ?? [] where c.domain.hasSuffix("thisdog.app") { jar.deleteCookie(c) }
        state = .signedOut
        codeFor = nil
        packs = []
        upcoming = []
        packsMissingKey = []
        joinOffer = nil
        for s in dogs.stores { s.resetSync() }
        PackDirectory.clear()
        INInteraction.deleteAll(completion: nil)
        DigestShelf.clear()
        forgetInvite()
    }

    /// Ein Universal Link: thisdog.app/anmelden/<Geheimnis>, thisdog.app/rudel/#<Geheimnis> (kurz) oder
    /// thisdog.app/rudel/<Geheimnis>#k=<Schlüssel> (alt, noch gültig), dasselbe für /freund/.
    /// Gibt zurück, ob der Link der App gehörte.
    @discardableResult
    func open(_ url: URL) -> Bool {
        if let short = InviteSecret.parse(url) {
            switch short.purpose {
            case .rudel:
                pendingKey = nil
                pendingSecret = short.secret
                startJoin(short.secret.lookup)
            case .freund:
                Task {
                    try? await ensureAccount()
                    await friends.accept(secret: short.secret.lookup, key: nil, short: short.secret)
                }
            }
            return true
        }
        let parts = url.pathComponents.filter { $0 != "/" }
        // /rudel/ oder /freund/ ohne gültiges Geheimnis: abgeschnitten (Messenger, Zeilenumbruch). Das sagen, statt still nichts zu tun.
        if url.host() == "thisdog.app", parts.count == 1, ["rudel", "freund"].contains(parts[0]) {
            presentsPack = true
            joinMessage = String(localized: "Dieser Link ist unvollständig. Bitte um einen neuen.")
            return true
        }
        guard url.host() == "thisdog.app", parts.count == 2 else { return false }
        let secret = parts[1]
        let key = Sealing.key(fromFragment: url)
        switch parts[0] {
        case "anmelden":
            presentsPack = true
            Task { do { try await confirm(secret: secret) } catch { joinMessage = PackScreen.text(for: error) } }
        case "rudel":
            pendingKey = key
            pendingSecret = nil
            startJoin(secret)
        case "freund":
            guard let key else { return true }
            Task {
                try? await ensureAccount()
                await friends.accept(secret: secret, key: key)
            }
        default:
            return false
        }
        return true
    }

    /// Eine Einladung, die auf Bestätigung wartet: Wer lädt ein, als was, für welchen Zeitraum. Erst „Beitreten“ löst sie
    /// ein – ein Link aus einem Gruppenchat oder von einem Fremden macht sonst still einen Hund zum Hund eines fremden Rudels.
    struct JoinOffer: Identifiable {
        let id = UUID()
        let secret: String
        /// `nil`: Der Server kennt die Vorschau nicht (älterer Stand) – dann nur die allgemeine Frage.
        let preview: InvitePreview?
    }
    private(set) var joinOffer: JoinOffer?

    /// Einladung ansehen: Der Server sagt, wer einlädt und als was – beigetreten wird erst nach „Beitreten“.
    private func startJoin(_ secret: String) {
        presentsPack = true
        joinMessage = nil
        joinOffer = nil
        Task {
            struct Body: Encodable { let invite: String }
            do {
                let p: InvitePreview = try await api.post("pack.php", ["action": "peek"], body: Body(invite: secret))
                // Schon dabei (eigener Link, zweites Gerät): Es ändert sich nichts außer dem Schlüssel – nicht fragen.
                if p.already == true, isSignedIn { joinNow(secret); return }
                joinOffer = JoinOffer(secret: secret, preview: p)
            } catch Api.Failure.server(let code) where code.hasPrefix("invite_") {
                forgetPending()
                joinMessage = PackScreen.text(for: Api.Failure.server(code))
            } catch Api.Failure.server("status_404") {
                joinOffer = JoinOffer(secret: secret, preview: nil)
            } catch {
                joinOffer = JoinOffer(secret: secret, preview: nil)
                joinMessage = PackScreen.text(for: error)
            }
        }
    }

    /// „Beitreten“ in der Vorschau.
    func confirmJoin() {
        guard let o = joinOffer else { return }
        joinOffer = nil
        joinMessage = nil
        joinNow(o.secret)
    }

    /// „Abbrechen“ in der Vorschau: nichts eingelöst, nichts gemerkt.
    func declineJoin() {
        joinOffer = nil
        forgetPending()
    }

    private func forgetPending() {
        pendingKey = nil
        pendingSecret = nil
        pendingInvite = nil
    }

    /// Beitreten – mit Konto sofort, ohne eins erst anlegen (das löst die Einladung in afterSignIn ein).
    private func joinNow(_ secret: String) {
        presentsPack = true
        if isSignedIn {
            Task { await acceptInvite(secret) }
        } else {
            pendingInvite = secret
            Task {
                do {
                    try await ensureAccount()
                    // War schon ein Konto da (nur noch nicht geprüft), ist die Einladung noch offen.
                    if let invite = pendingInvite { await acceptInvite(invite) }
                } catch { joinMessage = PackScreen.text(for: error) }
            }
        }
    }

    private func acceptInvite(_ secret: String) async {
        do {
            try await join(secret: secret)
            justJoined = true
        } catch {
            joinMessage = PackScreen.text(for: error)
        }
        pendingInvite = nil
    }

    /// Nach dem Anmelden bekommt jedes Rudel des Kontos seinen Hund (`loadPacks`). Was vorher nur hier lag, geht
    /// in das eigene Rudel, in dem sonst niemand ist – wie beim Beitreten gelten Profil und Hundebild des Rudels,
    /// sonst überschriebe ein neues Gerät mit dem beim Einrichten Getippten alles. Gibt es nur Rudel mit anderen,
    /// fragt die App, ob der Hund von hier einer davon ist.
    private func afterSignIn() async {
        if let invite = pendingInvite { await acceptInvite(invite) }
        await loadPacks()
        await syncNow()
        await settleLooseDogs(ask: true)
        PushRegistration.register()
    }

    /// Hunde ohne Rudel, während man angemeldet ist: Leere verschwinden, wenn es andere gibt. Die anderen bekommen ein
    /// eigenes Rudel – oder, mit `ask`, zuerst die Frage, ob sie einer der Hunde aus den Rudeln sind.
    private func settleLooseDogs(ask: Bool) async {
        guard isSignedIn else { return }
        for s in dogs.stores where s.packID == nil {
            if s.isEmpty, dogs.hasSeveral { dogs.remove(s); continue }
            let shared = dogs.stores.filter { $0.packID != nil }
            if (ask || askBeforeJoining.contains(s.id)), !shared.isEmpty, !s.isEmpty {
                sameDogQuestion = SameDogQuestion(candidate: s, targets: shared)
                return
            }
            await giveOwnPack(s)
        }
    }

    /// Ein eigenes Rudel für einen Hund, der noch keins hat.
    private func giveOwnPack(_ s: DogStore) async {
        struct Created: Decodable { let pack: Int }
        guard let c: Created = try? await api.post("pack.php", ["action": "create"], body: [String: String]()) else { return }
        s.switchPack(to: c.pack, keepLocal: true)
        await loadPacks()
        await syncNow()
    }

    /// Die Antwort auf `sameDogQuestion`: `target` ist der Hund aus dem Rudel, der es ist – oder `nil`: ein eigener Hund.
    func answerSameDog(_ q: SameDogQuestion, target: DogStore?) async {
        sameDogQuestion = nil
        askBeforeJoining.remove(q.candidate.id)
        if let target {
            target.absorb(q.candidate)
            if let old = q.candidate.packID, packs.first(where: { $0.id == old })?.members.count ?? 0 <= 1 {
                // Das alte Rudel hatte nur dieses Konto: Es verschwindet mit dem Verlassen ganz.
                struct Body: Encodable { let pack: Int }
                let _: Ok? = try? await api.post("pack.php", ["action": "leave"], body: Body(pack: old))
                KeyStore.removePackKey(old)
            }
            dogs.remove(q.candidate)
            dogs.activate(target)
            await loadPacks()
            await syncNow()
        } else if q.candidate.packID == nil {
            await giveOwnPack(q.candidate)
        }
        await settleLooseDogs(ask: true)
    }

    // MARK: Rudel

    /// Holt die Rudel des Kontos und bringt die Hunde auf dem Gerät auf denselben Stand: je Rudel ein Hund.
    func loadPacks() async {
        guard let list: PackList = try? await api.get("pack.php", ["action": "list"]) else { return }
        // Ein anderes Konto als zuletzt (anderer Anmeldelink, E-Mail eines bestehenden Kontos, gemeinsames Gerät):
        // Die Hunde von hier gehören nicht automatisch dazu – nichts löschen, nichts ungefragt in dessen Rudel schieben.
        let last = UserDefaults.standard.object(forKey: Self.lastAccountKey) as? Int
        let switched = last != nil && last != list.me
        packs = list.packs
        upcoming = list.upcoming ?? []
        me = list.me
        reconcileDogs(switched: switched)
        UserDefaults.standard.set(list.me, forKey: Self.lastAccountKey)
        rememberRoles()
        publishSpans()
        publishDirectory()
    }

    private static let lastAccountKey = "lastAccountID"
    private static let rolesKey = "packRoles"

    /// Rudel, in denen die Betreuung noch nicht begonnen hat: Mitglied, aber noch ohne Zugriff.
    private(set) var upcoming: [UpcomingPack] = []

    /// Hunde, die nach einem Kontowechsel ohne Rudel dastehen: Sie kommen nur nach Rückfrage in ein Rudel.
    @ObservationIgnored private var askBeforeJoining: Set<String> = []

    /// Die eigene Rolle je Rudel – gemerkt, damit beim Verlust eines Rudels klar ist, ob es nur betreut war.
    private func rememberRoles() {
        var roles = UserDefaults.standard.dictionary(forKey: Self.rolesKey) as? [String: String] ?? [:]
        for p in packs { roles[String(p.id)] = p.members.first { $0.id == me }?.isOwner == false ? "sitter" : "owner" }
        for u in upcoming { roles[String(u.id)] = u.role ?? "sitter" }
        UserDefaults.standard.set(roles, forKey: Self.rolesKey)
    }

    /// Die Betreuungszeiträume für Kalender und Startseite: als Besitzer:in die aller Hundesitter:innen, als Hundesitter:in der eigene.
    private func publishSpans() {
        var out: [SitterSpan] = []
        for s in dogs.stores {
            guard let p = pack(of: s) else { continue }
            let owner = p.members.first { $0.id == me }?.isOwner ?? true
            for m in p.members where !m.isOwner && m.hasSpan && (owner || m.id == me) {
                out.append(SitterSpan(dog: s.id, member: m.id, name: m.name, from: m.fromDay, until: m.untilDay, isMe: m.id == me))
            }
        }
        if out != dogs.sitterSpans { dogs.sitterSpans = out }
    }

    /// Rudel, in denen nur ich Besitzer:in bin und in denen noch andere sind – beim Gehen oder Konto löschen
    /// fragt die App, an wen sie das Rudel übertragen soll.
    var packsWhereLastOwner: [(pack: Pack, dog: String, others: [Member])] {
        packs.compactMap { p in
            guard p.members.first(where: { $0.id == me })?.isOwner == true,
                  !p.members.contains(where: { $0.id != me && $0.isOwner }) else { return nil }
            let others = p.members.filter { $0.id != me }
            guard !others.isEmpty else { return nil }
            let dog = dogs.store(pack: p.id).map { dogs.name(of: $0) } ?? String(localized: "dein Hund")
            return (p, dog, others)
        }
    }

    /// Bin ich bei diesem Hund Besitzer:in? Ohne Rudel: ja.
    func isOwner(of s: DogStore) -> Bool { pack(of: s)?.members.first { $0.id == me }?.isOwner ?? true }

    /// Hundesitter:innen bei einem Rudel mit „Nur das Nötige“: Tagebuch, Gewicht, Impfungen, Entwurmung, Dokumente und
    /// Läufigkeit kommen nicht an – die App zeigt dafür keine leeren Bereiche und keine Buttons, die nichts bewirken.
    func seesLess(_ s: DogStore) -> Bool { !isOwner(of: s) && pack(of: s)?.isLimited == true }

    /// Gibt es bei diesem Hund (ohne Angabe: irgendeinem) andere im Rudel?
    func hasOthers(_ s: DogStore? = nil) -> Bool {
        if let s { return (pack(of: s)?.members.count ?? 0) > 1 }
        return dogs.stores.contains { (pack(of: $0)?.members.count ?? 0) > 1 }
    }

    /// Als Besitzer:in: was Hundesitter:innen dieses Rudels sehen („all“, „limited“).
    func setScope(_ scope: String) async throws {
        struct Body: Encodable { let pack: Int; let scope: String }
        guard let id = currentPack?.id else { return }
        let _: Ok = try await api.post("pack.php", ["action": "scope"], body: Body(pack: id, scope: scope))
        await loadPacks()
    }

    /// Als Besitzer:in: Betreuungszeitraum von Hundesitter:innen ändern; `nil` heißt offen.
    func setAccess(of member: Int, from: Day?, until: Day?) async throws {
        struct Body: Encodable {
            let pack: Int; let member: Int; let from: String?; let until: String?
            // Ausdrücklich `null` schicken: Ein fehlendes Feld ließe den alten Zeitraum stehen.
            func encode(to encoder: Encoder) throws {
                var c = encoder.container(keyedBy: CodingKeys.self)
                try c.encode(pack, forKey: .pack); try c.encode(member, forKey: .member)
                try c.encode(from, forKey: .from); try c.encode(until, forKey: .until)
            }
            enum CodingKeys: String, CodingKey { case pack, member, from, until }
        }
        guard let id = currentPack?.id else { return }
        let _: Ok = try await api.post("pack.php", ["action": "access"], body: Body(pack: id, member: member, from: from?.iso, until: until?.iso))
        await loadPacks()
    }

    /// Je Rudel ein Hund. Ein Hund, dessen Rudel es für dieses Konto nicht mehr gibt (verlassen, herausgenommen),
    /// verschwindet – außer er ist der letzte, dann bleiben seine Daten ohne Rudel hier. Ein Rudel, in dem nur dieses
    /// Konto ist, übernimmt ein Hund ohne Rudel (neues Gerät, frisch angemeldet); sonst kommt ein neuer Hund dazu.
    ///
    /// Nach einem Kontowechsel (`switched`) wird nichts gelöscht: Die Hunde bleiben ohne Rudel hier und kommen erst nach
    /// Rückfrage in ein Rudel des neuen Kontos. Wer ein Rudel nur als Hundesitter:in hatte und es verliert (Zeitraum vorbei,
    /// herausgenommen), behält die Daten des fremden Hundes nicht – sie gehören den Besitzer:innen.
    private func reconcileDogs(switched: Bool = false) {
        let ids = Set(packs.map(\.id)).union(upcoming.map(\.id))
        let roles = UserDefaults.standard.dictionary(forKey: Self.rolesKey) as? [String: String] ?? [:]
        if switched { for s in dogs.stores where s.packID == nil { askBeforeJoining.insert(s.id) } }
        for s in dogs.stores {
            guard let p = s.packID, !ids.contains(p) else { continue }
            if switched {
                s.switchPack(to: nil, keepLocal: true)
                askBeforeJoining.insert(s.id)
            } else if roles[String(p)] == "sitter" {
                if dogs.hasSeveral { dogs.remove(s) } else { s.switchPack(to: nil, keepLocal: false) }
            } else if dogs.hasSeveral {
                dogs.remove(s)
            } else {
                s.switchPack(to: nil, keepLocal: true)
            }
        }
        for p in packs where dogs.store(pack: p.id) == nil {
            if p.members.count <= 1, let loose = dogs.stores.first(where: { $0.packID == nil && !askBeforeJoining.contains($0.id) }) {
                loose.joinPack(p.id)
                unclaimed.insert(loose.id)
            } else {
                dogs.add(pack: p.id)
            }
        }
    }

    /// Der Einladungslink trägt den Rudel-Schlüssel hinter dem `#` – so kommt er beim neuen Mitglied an,
    /// ohne je beim Server zu liegen. Derselbe Link holt den Schlüssel auch auf ein weiteres eigenes Gerät.
    /// Ich bin Besitzer:in im aktuellen Rudel (ohne Rudel oder auf älteren Servern: ja).
    var isOwner: Bool { currentPack?.members.first { $0.id == me }?.isOwner ?? true }

    func setRole(_ role: String, of member: Int) async throws {
        struct Body: Encodable { let pack: Int; let member: Int; let role: String }
        guard let id = currentPack?.id else { return }
        let _: Ok = try await api.post("pack.php", ["action": "role"], body: Body(pack: id, member: member, role: role))
        await loadPacks()
    }

    /// `allowed` dürfen nur Besitzer:innen setzen, `wanted` nur man selbst.
    func setNotify(of member: Int, allowed: [String]? = nil, wanted: [String]? = nil) async throws {
        struct Body: Encodable { let pack: Int; let member: Int; let allowed: [String]?; let wanted: [String]? }
        guard let id = currentPack?.id else { return }
        let _: Ok = try await api.post("pack.php", ["action": "notify"], body: Body(pack: id, member: member, allowed: allowed, wanted: wanted))
        await loadPacks()
    }

    /// `from`/`until`: Betreuungszeitraum für Hundesitter:innen (nur gesetzt, wenn es einen gibt).
    /// Ein kurzer Link (thisdog.app/rudel/#<Geheimnis>, siehe `InviteSecret`): Der Server bekommt nur die Kennung und den
    /// verschlossenen Rudel-Schlüssel; das Geheimnis steht allein im Link.
    func invite(role: String = "owner", from: Day? = nil, until: Day? = nil) async throws -> Invite {
        struct Body: Encodable { let pack: Int; let role: String; let from: String?; let until: String?; let lookup: String; let sealedKey: String }
        try await ensureAccount()
        if currentPack == nil { await loadPacks() }
        guard let id = currentPack?.id else { throw Api.Failure.notSignedIn }
        guard let key = await packKey(id) else { throw Api.Failure.server("key_missing") }
        let secret = InviteSecret()
        let invite: Invite = try await api.post("pack.php", ["action": "invite"],
                                                body: Body(pack: id, role: role, from: from?.iso, until: until?.iso,
                                                           lookup: secret.lookup, sealedKey: try secret.seal(key, for: .rudel)))
        await PushRegistration.askPermission()
        let short = InviteSecret.isShortBase(invite.url)
        let url = short ? secret.link(base: invite.url) : URL(string: invite.url.absoluteString + "#k=" + Sealing.encode(key)) ?? invite.url
        // Gemerkt, damit der Link wieder da ist, solange er gilt: das Geheimnis im Schlüsselbund, der Rest hier.
        KeyStore.setInviteSecret(short ? secret : nil, for: id)
        let saved = SavedInvite(pack: id, url: invite.url, role: role, expiresAt: invite.expiresAt, short: short)
        UserDefaults.standard.set(try? JSONEncoder().encode(saved), forKey: SavedInvite.key)
        // Damit „Einladungslinks ungültig machen“ den neuen Link mitzählt.
        await loadPacks()
        return Invite(url: url, expiresAt: invite.expiresAt)
    }

    struct SavedInvite: Codable {
        static let key = "lastInvite"
        let pack: Int
        let url: URL
        let role: String
        let expiresAt: Double
        /// Kurzer Link: `url` ist nur der Pfad, das Geheimnis liegt im Schlüsselbund. Ältere gemerkte Einladungen: nil.
        var short: Bool?
    }

    /// Die letzte Einladung in dieses Rudel, wenn sie noch mindestens eine Stunde gilt – mit Schlüssel.
    func lastInvite() async -> (url: URL, role: String, expires: Date)? {
        guard let data = UserDefaults.standard.data(forKey: SavedInvite.key),
              let s = try? JSONDecoder().decode(SavedInvite.self, from: data),
              s.pack == currentPack?.id else { return nil }
        let expires = Date(timeIntervalSince1970: s.expiresAt / 1000)
        guard expires.timeIntervalSinceNow > 3600 else { return nil }
        if s.short == true {
            guard let secret = KeyStore.inviteSecret(s.pack) else { return nil }
            return (secret.link(base: s.url), s.role, expires)
        }
        guard let key = await packKey(s.pack), let url = URL(string: s.url.absoluteString + "#k=" + Sealing.encode(key)) else { return nil }
        return (url, s.role, expires)
    }

    func forgetInvite() {
        if let data = UserDefaults.standard.data(forKey: SavedInvite.key), let s = try? JSONDecoder().decode(SavedInvite.self, from: data) {
            KeyStore.setInviteSecret(nil, for: s.pack)
        }
        UserDefaults.standard.removeObject(forKey: SavedInvite.key)
    }

    /// Als Besitzer:in: alle noch gültigen Einladungslinks des Rudels ungültig machen. Der hier gemerkte gehört dazu.
    func revokeInvites() async throws {
        struct Body: Encodable { let pack: Int }
        struct Revoked: Decodable { let revoked: Int? }
        guard let id = currentPack?.id else { return }
        let _: Revoked = try await api.post("pack.php", ["action": "revoke_invites"], body: Body(pack: id))
        forgetInvite()
        await loadPacks()
    }

    /// Als Besitzer:in: ein anderes Mitglied aus dem Rudel nehmen. Es kommt sofort nicht mehr an die Daten des
    /// Rudels; was schon auf seinem Telefon liegt, bleibt dort.
    func remove(member: Int) async throws {
        struct Body: Encodable { let pack: Int; let member: Int }
        guard let id = currentPack?.id else { return }
        let _: Ok = try await api.post("pack.php", ["action": "remove"], body: Body(pack: id, member: member))
        await loadPacks()
    }

    /// Mit einem Einladungslink beitreten. Das Rudel kommt als eigener Hund dazu; die Hunde, die schon hier sind,
    /// bleiben, wie sie sind. Wer als Besitzer:in eingeladen wird und hier schon einen Hund ohne andere hat (beim
    /// Einrichten getippt), wird gefragt, ob es derselbe Hund ist – dann wandern dessen Daten ins Rudel.
    func join(secret: String) async throws {
        struct Body: Encodable { let invite: String }
        let r: JoinResult = try await api.post("pack.php", ["action": "join"], body: Body(invite: secret))
        if let starts = r.startsOn { joinMessage = Self.notStartedText(starts) }
        // Kurzer Link: Der Rudel-Schlüssel kommt verschlossen vom Server, das Geheimnis aus dem Link öffnet ihn.
        if let short = pendingSecret, let sealed = r.sealedKey { pendingKey = short.open(sealed, for: .rudel) }
        pendingSecret = nil
        // Ein Schlüssel, der hier schon die Daten öffnet, bleibt: Ein Link mit einem alten Schlüssel überschriebe ihn sonst
        // auf allen eigenen Geräten.
        if let key = pendingKey, KeyStore.packKey(r.pack) == nil || packsMissingKey.contains(r.pack) { KeyStore.setPackKey(key, for: r.pack) }
        pendingKey = nil
        // Schon dabei (eigener Link, zweites Gerät): nichts verwerfen, nur abgleichen.
        if r.already, let s = dogs.store(pack: r.pack) { dogs.activate(s); await syncNow(); return }
        // Ein leerer Hund (gerade installiert, das Konto entstand schon vorher) wird einfach dieser Hund – sonst stünde ein
        // leerer „Hund 1“ daneben. Hatte er ein eigenes Rudel, in dem sonst niemand ist, verschwindet es; das gilt aber
        // nur, wenn es in dieser Sitzung vollständig abgeglichen wurde, denn ein anderes eigenes Gerät könnte dort Daten haben.
        let blank = dogs.stores.first { s in
            s.isEmpty && isAlone(in: s) && (s.packID == nil || syncedComplete.contains(s.id))
        }
        let dog: DogStore
        if let blank {
            if let old = blank.packID {
                struct Body: Encodable { let pack: Int }
                let _: Ok? = try? await api.post("pack.php", ["action": "leave"], body: Body(pack: old))
                KeyStore.removePackKey(old)
            }
            blank.joinPack(r.pack)
            unclaimed.insert(blank.id)
            dog = blank
        } else {
            dog = dogs.add(pack: r.pack)
        }
        dogs.activate(dog)
        await loadPacks()
        await syncNow()
        let pack = packs.first { $0.id == r.pack }
        let role = r.role ?? pack?.members.first { $0.id == me }?.role
        // Wer nicht schon Besitzer:in eines anderen Rudels mit anderen ist, fragt man: Ist es derselbe Hund?
        if role != "sitter", let candidate = dogs.stores.first(where: { $0 !== dog && !$0.isEmpty && isAlone(in: $0) }) {
            sameDogQuestion = SameDogQuestion(candidate: candidate, targets: [dog])
        } else {
            await settleLooseDogs(ask: false)
        }
        // Hundesitter:innen bekommen erst Mitteilungen, wenn sie welche einschalten – dann wird auch erst gefragt.
        if isOwner { await PushRegistration.askPermission() }
    }

    /// Der Hund hat kein Rudel oder eins, in dem nur dieses Konto ist.
    private func isAlone(in s: DogStore) -> Bool {
        guard let p = s.packID else { return true }
        return (packs.first { $0.id == p }?.members.count ?? 1) <= 1
    }

    func setName(_ name: String) async {
        struct Body: Encodable { let pack: Int; let name: String }
        guard let id = currentPack?.id else { return }
        let _: Ok? = try? await api.post("pack.php", ["action": "name"], body: Body(pack: id, name: name))
        await loadPacks()
    }

    /// Rudel verlassen. `transferTo`: Dieses Mitglied wird vorher Besitzer:in (wenn sonst niemand Besitzer:in ist). Ohne Übertragen
    /// bleibt ein Rudel ohne Besitzer:innen zurück – niemand kann dann mehr einladen oder Rollen ändern.
    func leave(transferTo: Int? = nil) async throws {
        struct Body: Encodable { let pack: Int; let transferTo: Int? }
        guard let id = currentPack?.id else { return }
        let _: Ok = try await api.post("pack.php", ["action": "leave"], body: Body(pack: id, transferTo: transferTo))
        KeyStore.removePackKey(id)
        // Mit mehreren Hunden geht der Hund dieses Rudels vom Gerät; der letzte bleibt leer zurück.
        if dogs.hasSeveral { dogs.remove(store) } else { store.switchPack(to: nil, keepLocal: false) }
        await loadPacks()
        await sync()
    }

    /// Wer im Rudel einen Datensatz zuletzt geändert hat – mit Bild. `includeMe`: auch eigene Änderungen
    /// (dann gilt, was kein anderer geändert hat, als eigenes). Ohne Rudel mit anderen: `nil`.
    /// `in`: der Hund, zu dem der Datensatz gehört (ohne Angabe der gewählte).
    func author(of item: some SyncedItem, in dog: DogStore? = nil, includeMe: Bool = false) -> (name: String, image: UIImage?)? {
        let s = dog ?? store
        guard let pack = pack(of: s), pack.members.count > 1 else { return nil }
        let id = s.changer(of: item) ?? (includeMe ? me : nil)
        guard let id, let m = pack.members.first(where: { $0.id == id }) else { return nil }
        return (m.name, s.avatarImage(Avatar.member(id)))
    }

    func pack(of s: DogStore) -> Pack? {
        s === store ? currentPack : packs.first { $0.id == s.packID }
    }

    /// Namen und Bilder der anderen aus allen Rudeln und die Namen der Hunde je Rudel für die Mitteilungs-Erweiterung
    /// (bleibt auf dem Gerät).
    func publishDirectory() {
        var people: [PackDirectory.Person] = []
        var images: [Int: Data] = [:]
        var names: [Int: String] = [:]
        for s in dogs.stores {
            guard let p = pack(of: s) else { continue }
            names[p.id] = dogs.name(of: s)
            for m in p.members where m.id != me && !people.contains(where: { $0.id == m.id }) {
                people.append(PackDirectory.Person(id: m.id, name: m.name))
                if let jpeg = s.avatars.first(where: { $0.id == Avatar.member(m.id) })?.jpeg, let data = Data(base64Encoded: jpeg) { images[m.id] = data }
            }
        }
        PackDirectory.save(people: people, images: images, dogs: names, several: dogs.hasSeveral)
    }

    func name(of accountID: Int?, in dog: DogStore? = nil) -> String? {
        guard let accountID, accountID != me else { return nil }
        return pack(of: dog ?? store)?.members.first { $0.id == accountID }?.name
    }

    // MARK: Abgleich

    /// Nach einer Änderung kurz warten: Wer drei Felder ändert, löst einen Abgleich aus, nicht drei.
    func scheduleSync() {
        pendingSync?.cancel()
        let delay = Self.syncDelay(dogs.stores.flatMap(\.dirty))
        pendingSync = Task {
            try? await Task.sleep(for: .seconds(delay))
            if !Task.isCancelled { await sync() }
        }
    }

    /// Sekunden bis zum Abgleich. Steht Versorgung aus, so lange, wie „Rückgängig“ zu sehen ist: Wer sich vertippt und
    /// gleich zurücknimmt, schickt dem Rudel dann gar nichts – keine Mitteilung „hat gefüttert.“.
    static func syncDelay(_ dirty: [String]) -> Double {
        dirty.contains { $0.hasPrefix("\(Care.kind):") } ? CareUndo.seconds : 2
    }

    /// Wartet einen laufenden Abgleich ab und gleicht dann selbst ab – für Beitreten, Anmelden und Verlassen,
    /// die sich auf das Ergebnis verlassen.
    func syncNow() async {
        while syncing { try? await Task.sleep(for: .milliseconds(100)) }
        await sync()
    }

    /// Gleicht alle Hunde ab, jeden mit seinem Rudel und seinem Schlüssel – nacheinander, nie vermischt.
    func sync() async {
        guard case .signedIn = state else { return }
        // Läuft schon einer, kommt dieser gleich danach – sonst wartete eine Änderung bis zum nächsten Anlass.
        guard !syncing else { resyncRequested = true; return }
        syncing = true
        defer {
            syncing = false
            if resyncRequested { resyncRequested = false; Task { await sync() } }
        }
        var complete = true
        var errors: [String] = []
        var lostPack = false
        for s in dogs.stores {
            guard let pack = s.packID else { continue }
            switch await sync(s, pack: pack) {
            case .done: break
            case .incomplete(let message): complete = false; errors.append(message)
            case .signedOut: state = .signedOut; return
            case .notMember: lostPack = true
            }
        }
        if lostPack { await loadPacks() }
        lastSyncComplete = complete
        lastSync = Date()
        lastError = errors.first
        await friends.refreshCardsIfNeeded()
        publishDirectory()
    }

    private enum SyncOutcome { case done, incomplete(String), signedOut, notMember }

    private func sync(_ s: DogStore, pack: Int) async -> SyncOutcome {
        guard let key = await packKey(pack), s.packID == pack else {
            return packsMissingKey.contains(pack) ? .incomplete(String(localized: "Auf diesem Gerät fehlt der Schlüssel des Rudels.")) : .incomplete(String(localized: "Abgleich nicht möglich, die Änderungen bleiben auf dem Gerät."))
        }
        let outgoing = s.outgoingRecords()
        do {
            let sealed = try outgoing.map { try Self.seal($0, pack: pack, key: key) }
            var r: SyncResponse = try await api.post("sync.php", ["action": "push", "pack": String(pack)],
                                                     body: PushBody(since: s.rev, records: sealed))
            var sent = outgoing
            var since = s.rev
            if (r.refused ?? 0) > 0 || r.rejected?.contains(where: { $0.reason == "limit" }) == true { refusedCare(s, sent: outgoing) }
            var failed = false
            while true {
                // Inzwischen verlassen oder zusammengeführt: Die Antwort gehört zu keinem Hund mehr.
                guard s.packID == pack, dogs.stores.contains(where: { $0 === s }) else { return .done }
                let (opened, pageFailed) = Self.open(r.records, pack: pack, key: key)
                failed = failed || pageFailed
                // Abgelehnt, weil der Server eine andere Fassung hat (oder eine Grenze greift): Seine gilt. Zu groß oder
                // unbekannt: bleibt hier, geht aber nicht immer wieder hinaus – und wer die App nutzt, erfährt es.
                let rejected = r.rejected ?? []
                let forced = Set(rejected.filter { ["stale", "limit"].contains($0.reason) }.map { "\($0.kind):\($0.id)" })
                let dropped = Set(rejected.filter { !["stale", "limit"].contains($0.reason) }.map { "\($0.kind):\($0.id)" })
                let adjusted = Dictionary((r.adjusted ?? []).map { ("\($0.kind):\($0.id)", $0.updatedAt) }, uniquingKeysWith: { a, _ in a })
                if let tooBig = rejected.first(where: { ["too_large", "quota"].contains($0.reason) }) { rejectedNotice(tooBig.reason) }
                // Ließ sich etwas nicht öffnen (anderer Schlüssel), bleibt die Revision stehen: Mit dem richtigen
                // Schlüssel kommt es beim nächsten Mal wieder.
                s.applyIncoming(opened, rev: failed ? s.rev : r.rev, sent: sent, forced: forced, adjusted: adjusted, dropped: dropped)
                sent = []
                // Eine volle Seite: Der Rest kommt seitenweise nach, erst danach ist der Abgleich vollständig.
                // Die Revision muss weiterkommen, sonst holte die Schleife dieselbe Seite immer wieder.
                guard r.more == true, r.rev > since else { break }
                since = r.rev
                r = try await api.post("sync.php", ["action": "push", "pack": String(pack)],
                                       body: PushBody(since: since, records: []))
            }
            if failed { return .incomplete(String(localized: "Einige Daten im Rudel lassen sich mit dem Schlüssel dieses Geräts nicht öffnen.")) }
            // Erst wenn das Rudel geantwortet hat, ist klar, was es nicht hat – offline bleibt es beim Stand des Rudels.
            if unclaimed.remove(s.id) != nil {
                s.claimUnanswered()
                resyncRequested = true
            }
            syncedComplete.insert(s.id)
            await refreshEmergencyIfNeeded(of: s)
            return .done
        } catch Api.Failure.notSignedIn {
            return .signedOut
        } catch Api.Failure.notStarted(let from) {
            // Hundesitter:innen vor Betreuungsbeginn: Hund und Rudel bleiben, abgeglichen wird ab dem Beginn.
            return .incomplete(Self.notStartedText(from))
        } catch Api.Failure.server("not_a_member") {
            // Das Rudel gibt es für dieses Konto nicht mehr (verlassen auf einem anderen Gerät, herausgenommen).
            return .notMember
        } catch {
            // Auch mitten im Seitenholen: Was fehlt, kommt beim nächsten Mal – bis dahin ist nichts vollständig.
            return .incomplete(String(localized: "Abgleich nicht möglich, die Änderungen bleiben auf dem Gerät."))
        }
    }

    private struct PushBody: Encodable { let since: Int; let records: [SyncRecord] }

    /// Der Server hat Einträge abgelehnt und den Stand des Rudels zurückgegeben. Waren es neue Versorgungs-Einträge von
    /// Hundesitter:innen (höchstens zwölf je Tag), sagt die App einmal am Tag, warum – sonst verschwände das Abgehakte stumm.
    private func refusedCare(_ s: DogStore, sent: [SyncRecord]) {
        guard !isOwner(of: s), sent.contains(where: { $0.kind == Care.kind && $0.payload != nil }) else { return }
        let key = "\(s.id)|\(Day.today.iso)"
        guard refusedHinted.insert(key).inserted else { return }
        notice = Notice(title: String(localized: "Nicht eingetragen"),
                        body: String(localized: "Heute sind schon sehr viele Einträge da. Wenn etwas fehlt, sag den Besitzer:innen Bescheid."),
                        fromPack: false, symbol: "napf")
    }

    /// Ein Eintrag war zu groß für das Rudel oder der Speicher des Rudels ist voll – einmal je Sitzung sagen.
    private func rejectedNotice(_ reason: String) {
        guard refusedHinted.insert("rejected|\(reason)").inserted else { return }
        notice = Notice(title: String(localized: "Nicht geteilt"),
                        body: reason == "quota"
                            ? String(localized: "Der Speicher eures Rudels ist voll. Lösch alte Dokumente oder Fotos, dann geht es weiter.")
                            : String(localized: "Ein Eintrag ist zu lang, um ihn mit dem Rudel zu teilen. Kürz den Text oder nimm ein kleineres Foto."),
                        fromPack: false, symbol: "napf")
    }

    /// „Deine Betreuung beginnt am …“ – für Hundesitter:innen, deren Zeitraum noch nicht angefangen hat.
    static func notStartedText(_ from: String?) -> String {
        guard let day = from.flatMap(Day.init(iso:)) else { return String(localized: "Deine Betreuung hat noch nicht begonnen.") }
        return String(localized: "Deine Betreuung beginnt am \(day.date.formatted(.dateTime.day().month(.wide))). Ab dann siehst du alles hier.")
    }

    /// Der Wiederherstellungsschlüssel des aktuellen Rudels, falls dieses Gerät den Schlüssel hat.
    /// Nur für Besitzer:innen: Hundesitter:innen brauchen ihn nicht, und wer ihn hat, behält Zugang zu allem, was beim Server liegt.
    var recoveryCode: String? {
        guard isOwner else { return nil }
        return currentPack.flatMap { KeyStore.packKey($0.id) }.map(RecoveryCode.encode)
    }

    /// Holt den Schlüssel mit dem Wiederherstellungsschlüssel zurück. Geprüft wird an den Daten des Rudels,
    /// bevor er gespeichert wird: Mit dem falschen Schlüssel ließe sich sonst nichts mehr abgleichen.
    func restore(code: String) async throws {
        guard let pack = currentPack?.id else { throw Api.Failure.server("key_missing") }
        guard let key = RecoveryCode.decode(code) else { throw RecoveryCode.Failure.invalid }
        let r: SyncResponse = try await api.post("sync.php", ["action": "push", "pack": String(pack)],
                                                 body: PushBody(since: 0, records: []))
        // Ohne Verschlüsseltes passte jeder Schlüssel – ein falscher würde dann still zum Schlüssel dieses Geräts.
        guard r.records.contains(where: { Sealing.isSealed($0.payload) }) else { throw RecoveryCode.Failure.cannotCheck }
        guard RecoveryCode.fits(key, records: r.records, pack: pack) else { throw RecoveryCode.Failure.wrongPack }
        guard KeyStore.setPackKey(key, for: pack) else { throw Api.Failure.server("keychain") }
        packsMissingKey.remove(pack)
        lastError = nil
        await sync()
    }

    /// Der Schlüssel des Rudels – aus dem Schlüsselbund, sonst (einmalig) neu angelegt.
    ///
    /// Neu angelegt wird nur, solange das Rudel noch nicht verschlüsselt ist. Vorher holt das Gerät alles,
    /// was im Klartext auf dem Server liegt, damit beim Umzug nichts verloren geht, und fragt den Server,
    /// ob es das erste Gerät ist. Danach lädt es alles verschlüsselt hoch; den Klartext löscht der Server.
    func packKey(_ pack: Int) async -> SymmetricKey? {
        if let k = KeyStore.packKey(pack) { packsMissingKey.remove(pack); return k }
        if packs.first(where: { $0.id == pack })?.sealed == true { packsMissingKey.insert(pack); return nil }
        guard let s = dogs.store(pack: pack) else { return nil }
        struct SealBody: Encodable { let pack: Int }
        struct Granted: Decodable { let granted: Bool }
        // Versiegeln dürfen nur Besitzer:innen: Hundesitter:innen warten, bis jemand mit dieser Rolle das Rudel verschlüsselt hat.
        if let p = packs.first(where: { $0.id == pack }), p.members.first(where: { $0.id == me })?.isOwner == false { return nil }
        do {
            // Alles, was noch im Klartext liegt – seitenweise, denn danach löscht der Server den Klartext.
            var since = s.rev
            while true {
                let r: SyncResponse = try await api.post("sync.php", ["action": "push", "pack": String(pack)],
                                                         body: PushBody(since: since, records: []))
                let open = r.records.filter { !Sealing.isSealed($0.payload) }
                // Wurde Verschlüsseltes ausgelassen, bleibt die Revision stehen – sonst käme es mit dem Schlüssel nie mehr.
                s.applyIncoming(open, rev: open.count == r.records.count ? r.rev : s.rev, sent: [])
                guard r.more == true, r.rev > since else { break }
                since = r.rev
            }
            let g: Granted = try await api.post("pack.php", ["action": "seal"], body: SealBody(pack: pack))
            guard g.granted else { packsMissingKey.insert(pack); return nil }
            let key = SymmetricKey(size: .bits256)
            // Nur versiegeln, wenn der Schlüssel sicher im Schlüsselbund liegt.
            guard KeyStore.setPackKey(key, for: pack) else { return nil }
            s.markAllChanged()
            packsMissingKey.remove(pack)
            await loadPacks()
            return key
        } catch {
            return nil
        }
    }

    static func seal(_ r: SyncRecord, pack: Int, key: SymmetricKey) throws -> SyncRecord {
        guard let payload = r.payload else { return r }
        let sealed = try Sealing.seal(payload, key: key, context: Sealing.recordContext(pack: pack, kind: r.kind, id: r.id))
        return SyncRecord(kind: r.kind, id: r.id, updatedAt: r.updatedAt, by: r.by, payload: sealed)
    }

    /// Öffnet, was vom Server kommt. Grabsteine bleiben, wie sie sind; was sich nicht öffnen lässt, fällt heraus.
    static func open(_ records: [SyncRecord], pack: Int, key: SymmetricKey) -> ([SyncRecord], Bool) {
        var failed = false
        let out = records.compactMap { r -> SyncRecord? in
            guard let payload = r.payload else { return r }
            guard Sealing.isSealed(payload) else { return nil }  // Klartext gilt nicht mehr
            do {
                let plain = try Sealing.open(payload, key: key, context: Sealing.recordContext(pack: pack, kind: r.kind, id: r.id))
                return SyncRecord(kind: r.kind, id: r.id, updatedAt: r.updatedAt, by: r.by, payload: plain)
            } catch {
                failed = true
                return nil
            }
        }
        return (out, failed)
    }
}

/// Anmeldung für Mitteilungen. Die Kennung geht an den Server, damit er bei Änderungen im Rudel weckt.
@MainActor
enum PushRegistration {
    static func register() { UIApplication.shared.registerForRemoteNotifications() }

    private static let tokenKey = "apnsToken"
    /// Die zuletzt gemeldete Kennung dieses Geräts – beim Abmelden trägt der Server sie aus.
    static var token: String? { UserDefaults.standard.string(forKey: tokenKey) }

    /// Fragt einmal nach der Erlaubnis für Mitteilungen – sobald es ein Rudel mit anderen gibt (Einladen, Beitreten).
    /// Ohne sie meldet sich das Gerät zwar an, iOS zeigt die Mitteilungen aber nicht. Wurde schon gefragt, passiert nichts.
    static func askPermission() async {
        let center = UNUserNotificationCenter.current()
        guard await center.notificationSettings().authorizationStatus == .notDetermined else { return }
        _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
    }

    static func send(token: Data) async {
        struct Body: Encodable { let token: String; let environment: String }
        let hex = token.map { String(format: "%02x", $0) }.joined()
        UserDefaults.standard.set(hex, forKey: tokenKey)
        let env = PushEnvironment.current
        let _: Ok? = try? await Api().post("push.php", ["action": "register"], body: Body(token: hex, environment: env))
    }
}

#if DEBUG
extension Account {
    /// Für Bildschirmfotos (`-einladung`): die Vorschau einer Einladung als Hundesitter:in, ohne Server.
    func demoJoinOffer() {
        let t = Day.today
        joinOffer = JoinOffer(secret: "demo", preview: InvitePreview(pack: 9, role: "sitter", from: t.adding(days: 3).iso,
                                                                     until: t.adding(days: 10).iso, invitedBy: "Maria", members: 2))
    }

    /// Für Bildschirmfotos (`-rudeldemo`): ein Rudel mit Alex und Anna, ohne Server.
    func demoPack(annaPhoto: Data?) {
        let all = NotifyKind.allCases.map(\.rawValue)
        packs = [Pack(id: 1, members: [Member(id: 1, name: "Alex", joinedAt: 1_755_000_000, role: "owner", notifyAllowed: all, notifyWanted: all),
                                       Member(id: 2, name: "Anna", joinedAt: 1_756_000_000, role: "sitter", notifyAllowed: all, notifyWanted: ["notfall"])], sealed: true)]
        me = 1
        state = .signedIn(email: "alex@example.org")
        if ProcessInfo.processInfo.arguments.contains("-keinschluessel") { store.demoSetPack(1); packsMissingKey = [1] }
        if let annaPhoto, let jpeg = Avatar.prepare(annaPhoto) {
            store.demoSetAvatar(Avatar(id: Avatar.member(2), jpeg: jpeg))
        }
        let walk = store.walks.sorted { $0.start > $1.start }.dropFirst().first
        let event = store.events.first { $0.title.hasPrefix(String(localized: "Tierarzt")) }
        let vac = store.vaccinations.first
        store.demoChangedBy(2, keys: [walk.map { "walk:\($0.id)" }, event.map { "event:\($0.id)" }, vac.map { "vaccinations:\($0.id)" }].compactMap { $0 })
    }

    /// Für Bildschirmfotos (`-zweihunde`): Stella mit Alex (Besitzer) und Anna (Hundesitterin), Luna mit Maria
    /// (Besitzerin) und Alex als Hundesitter bis in drei Tagen. Anna hat heute gefüttert und einen Bericht
    /// geschickt, Maria war mit Luna unterwegs – ohne Server.
    func demoTwoDogs(reportPhoto: Data?) {
        let all = NotifyKind.allCases.map(\.rawValue)
        guard let stella = dogs.stores.first, let luna = dogs.store(pack: 2) else { return }
        stella.demoSetPack(1)
        let until = Day.today.adding(days: 3)
        packs = [
            Pack(id: 1, members: [Member(id: 1, name: "Alex", joinedAt: 1_755_000_000, role: "owner", notifyAllowed: all, notifyWanted: all),
                                  Member(id: 2, name: "Anna", joinedAt: 1_756_000_000, role: "sitter", notifyAllowed: all, notifyWanted: ["notfall"],
                                         from: Day.today.adding(days: 10).iso, until: Day.today.adding(days: 17).iso)],
                 sealed: true, sitterScope: "all"),
            Pack(id: 2, members: [Member(id: 3, name: "Maria", joinedAt: 1_757_000_000, role: "owner", notifyAllowed: all, notifyWanted: all),
                                  Member(id: 1, name: "Alex", joinedAt: 1_758_000_000, role: "sitter", notifyAllowed: all, notifyWanted: all,
                                         from: Day.today.adding(days: -2).iso, until: until.iso)],
                 sealed: true, sitterScope: "limited"),
        ]
        me = 1
        state = .signedIn(email: "alex@example.org")
        publishSpans()
        // Anna: die erste Mahlzeit von heute, ein Bericht mit Foto.
        let t = Day.today
        let fed = Care(id: stella.mealID(0, on: t), d: t.iso, what: Care.feed, slot: stella.handover.meals.first?.time ?? "07:00",
                       at: Calendar.gregorianLocal.date(bySettingHour: 7, minute: 12, second: 0, of: t.date)!.timeIntervalSince1970 * 1000)
        var noted = fed
        noted.note = String(localized: "Alles aufgefressen, danach Wasser getrunken.")
        stella.save(noted)
        // Für den Verlauf: die letzten Tage, abwechselnd Alex und Anna, und die Gaben des Medikaments.
        var annas: [String] = ["\(Care.kind):\(fed.id)"]
        for back in 1...5 {
            let d = t.adding(days: -back)
            for (i, meal) in stella.handover.meals.enumerated() {
                guard let (h, m) = SystemCalendar.clock(meal.time) else { continue }
                let when = Calendar.gregorianLocal.date(bySettingHour: h, minute: min(59, m + 3 * back + 2 * i), second: 0, of: d.date)!
                let c = Care(id: stella.mealID(i, on: d), d: d.iso, what: Care.feed, slot: meal.time, at: when.timeIntervalSince1970 * 1000)
                stella.save(c)
                if (back + i) % 2 == 0 { annas.append("\(Care.kind):\(c.id)") }
            }
            for med in stella.meds where med.runs(on: d) {
                for slot in med.times {
                    guard let (h, m) = SystemCalendar.clock(slot) else { continue }
                    let when = Calendar.gregorianLocal.date(bySettingHour: h, minute: m + back, second: 0, of: d.date)!
                    stella.save(Care(id: Care.medID(d, med: med.id, slot: slot), d: d.iso, what: Care.med, slot: slot,
                                     at: when.timeIntervalSince1970 * 1000, medID: med.id))
                }
            }
        }
        // Maria hat Luna heute früh gefüttert – als Hundesitter sieht Alex das nur lesend.
        if let first = luna.handover.meals.first, luna.care(id: luna.mealID(0, on: t)) == nil {
            var c = Care(id: luna.mealID(0, on: t), d: t.iso, what: Care.feed, slot: first.time,
                         at: Calendar.gregorianLocal.date(bySettingHour: 7, minute: 48, second: 0, of: t.date)!.timeIntervalSince1970 * 1000)
            c.note = String(localized: "Nur die Hälfte gefressen.")
            luna.save(c)
            luna.demoChangedBy(3, keys: ["\(Care.kind):\(c.id)"])
        }
        let jpeg = reportPhoto.flatMap { SyncImage.prepare($0, side: Report.maxSide, maxLength: Report.maxLength) } ?? ""
        let at = min(Date().addingTimeInterval(-25 * 60), Calendar.gregorianLocal.date(bySettingHour: 14, minute: 10, second: 0, of: t.date)!)
        let report = stella.reports.first { $0.d == t.iso } ?? Report(at: at, text: String(localized: "Alles gut. Lange im Augarten getobt, danach hat sie brav gefressen und schläft jetzt."), jpeg: jpeg)
        if stella.reports.isEmpty { stella.save(report) }
        stella.demoChangedBy(2, keys: annas + ["\(Report.kind):\(report.id)"])
        // Das Gespräch darunter: Herzen, ein Sticker und zwei Kommentare.
        let on = FeedRef(.report, report.id)
        if stella.replies(on: on).isEmpty {
            stella.react(on: on, who: 2, emoji: "❤️")
            stella.react(on: on, who: 1, emoji: "😍")
            let a = Reply(on: on, text: String(localized: "Sie war heute richtig ausgelassen 🐾"), at: at.addingTimeInterval(4 * 60))
            let b = Reply(on: on, text: "", sticker: "icon:herz", at: at.addingTimeInterval(9 * 60))
            let c = Reply(on: on, text: String(localized: "Danke dir! Sieht nach einem perfekten Tag aus."), at: at.addingTimeInterval(11 * 60))
            for r in [a, b, c] { stella.save(r) }
        }
        // Wer was geschrieben hat, merkt sich das Gerät nicht über einen Neustart – darum bei jedem Start.
        let annaSays = stella.replies(on: on).filter { $0.text.hasPrefix(String(localized: "Sie war")) }.map { "\(Reply.kind):\($0.id)" }
        stella.demoChangedBy(2, keys: ["\(Reaction.kind):\(on.key)@2"] + annaSays)
        // Maria: eine Runde mit Luna und der Tierarzttermin.
        if luna.walks.count == 1, let w = luna.walks.first {
            var mine = w
            mine.id = Walk.newID()
            mine.start = Date().addingTimeInterval(-5 * 3600).timeIntervalSince1970 * 1000
            mine.end = mine.start + 42 * 60_000
            mine.seconds = 42 * 60
            luna.save(mine)
        }
        for w in luna.walks where !stella.walks.contains(where: { $0.id == w.id }) { luna.demoChangedBy(3, keys: ["\(Walk.kind):\(w.id)"]) }
        if let ev = luna.events.first(where: { $0.title.hasPrefix(String(localized: "Tierarzt")) }) {
            luna.demoChangedBy(3, keys: ["\(DogEvent.kind):\(ev.id)"] + luna.comments.filter { $0.eventID == ev.id }.map { "\(EventComment.kind):\($0.id)" })
        }
        // Anna hat den Tierarzt von Stella übernommen und dazu geschrieben.
        stella.demoChangedBy(2, keys: stella.takes.filter { $0.who == 2 }.map { "\(EventTake.kind):\($0.id)" } + ["\(EventComment.kind):cmt_demo_anna"])
        if ProcessInfo.processInfo.arguments.contains("-hundesitter") { dogs.activate(luna) }
    }
}
#endif
