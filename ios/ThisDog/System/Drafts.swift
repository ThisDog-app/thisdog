import SwiftUI
import UIKit

/// Offene Bearbeitungen mit ungesicherten Änderungen. Tippt man eine Mitteilung an, schließt die App sonst alle
/// Blätter – ein halb bearbeiteter Termin ginge verloren. So fragt erst der Editor: sichern, verwerfen oder weiter
/// bearbeiten. Angemeldet wird über `discardGuard`, solange es etwas zu verlieren gibt.
///
/// Ablauf: `intercept` hält das Ziel fest und lässt den obersten Editor fragen (`asking`). „Sichern“ und „Verwerfen“
/// schließen den Editor; ist er zu (`closed`), steht das Ziel in `released` und die App führt hin. Scheitert das
/// Sichern oder heißt es „Weiter bearbeiten“, verfällt das Ziel.
@MainActor @Observable
final class Drafts {
    static let shared = Drafts()

    enum Choice { case save, discard, keep }

    private struct Entry {
        let order: Int
        /// Wie tief das Blatt liegt (wie viele Blätter darunter): Bei gestapelten Blättern fragt das oberste.
        let depth: () -> Int
    }

    @ObservationIgnored private var entries: [UUID: Entry] = [:]
    @ObservationIgnored private var counter = 0
    /// Das wartende Ziel und der Editor, der es hält. `leaving`: Er wurde gesichert oder verworfen und schließt gleich.
    @ObservationIgnored private var waiting: (id: UUID, target: NoticeTarget, leaving: Bool)?

    /// Der Editor, der gerade „Erst sichern?“ zeigen soll.
    private(set) var asking: UUID?
    /// Ein Ziel, zu dem die App jetzt führen kann (der Editor ist zu); die App setzt es zurück.
    var released: NoticeTarget?

    /// Anmelden, solange `hasChanges` gilt, sonst abmelden.
    func update(_ id: UUID, hasChanges: Bool, depth: @escaping () -> Int) {
        if hasChanges {
            guard entries[id] == nil else { return }
            counter += 1
            entries[id] = Entry(order: counter, depth: depth)
        } else {
            entries[id] = nil
        }
    }

    /// Der Editor, der fragt: der im obersten Blatt, bei gleicher Tiefe der zuletzt geänderte.
    var top: UUID? {
        entries.max { a, b in
            let da = a.value.depth(), db = b.value.depth()
            return da != db ? da < db : a.value.order < b.value.order
        }?.key
    }

    var hasDrafts: Bool { !entries.isEmpty }

    /// Ein Ziel kommt an. `true`: Ein Editor hat ungesicherte Änderungen und fragt erst – die App wartet auf `released`.
    func intercept(_ target: NoticeTarget) -> Bool {
        guard let top else { return false }
        waiting = (top, target, false)
        asking = top
        return true
    }

    /// Die Antwort im Editor `id`. Bei `.save` sichert der Editor danach selbst und meldet ein Scheitern mit `failed`.
    func choose(_ choice: Choice, by id: UUID) {
        guard waiting?.id == id else { return }
        asking = nil
        switch choice {
        case .save, .discard: waiting?.leaving = true
        case .keep: waiting = nil
        }
    }

    /// Das Sichern hat nicht geklappt (Pflichtfeld, keine Verbindung): Der Editor bleibt offen, das Ziel verfällt.
    func failed(_ id: UUID) {
        guard waiting?.id == id else { return }
        waiting = nil
        asking = nil
    }

    /// Eine Rückfrage nach dem Sichern (bei Serien: welche Termine?) wurde abgebrochen: Das Ziel verfällt.
    func abandon() {
        guard waiting?.leaving == true else { return }
        waiting = nil
    }

    /// Der Editor ist zu. Hielt er ein Ziel, geht es jetzt dorthin – auch wenn er ohne Antwort verschwand.
    func closed(_ id: UUID) {
        entries[id] = nil
        guard let w = waiting, w.id == id else { return }
        waiting = nil
        asking = nil
        released = w.target
    }

    /// Hält gerade ein Editor ein Ziel fest?
    var isWaiting: Bool { waiting != nil }
}

/// Wie die Rückfrage heißt – je nachdem, ob der Editor sichert oder etwas abschickt.
struct DraftWording: Equatable {
    let title: String
    let message: String
    let action: String

    static var save: DraftWording {
        DraftWording(title: String(localized: "Erst sichern?"), message: String(localized: "Deine Änderungen sind noch nicht gesichert."),
                     action: String(localized: "Sichern"))
    }
    static var send: DraftWording {
        DraftWording(title: String(localized: "Erst senden?"), message: String(localized: "Deine Nachricht ist noch nicht gesendet."),
                     action: String(localized: "Senden"))
    }
    static var report: DraftWording {
        DraftWording(title: String(localized: "Erst schicken?"), message: String(localized: "Dein Bericht ist noch nicht geschickt."),
                     action: String(localized: "Schicken"))
    }
    static var lost: DraftWording {
        DraftWording(title: String(localized: "Erst melden?"), message: String(localized: "Die Vermisstmeldung ist noch nicht abgeschickt."),
                     action: String(localized: "Melden"))
    }
    static var place: DraftWording {
        DraftWording(title: String(localized: "Erst eintragen?"), message: String(localized: "Der Ort ist noch nicht eingetragen."),
                     action: String(localized: "Eintragen"))
    }
    static var comment: DraftWording {
        DraftWording(title: String(localized: "Erst senden?"), message: String(localized: "Dein Kommentar ist noch nicht gesendet."),
                     action: String(localized: "Senden"))
    }
    /// Termin geändert und ein Kommentar angefangen: „Sichern und senden“ tut beides.
    static var saveAndComment: DraftWording {
        DraftWording(title: String(localized: "Erst sichern?"),
                     message: String(localized: "Deine Änderungen am Termin sind noch nicht gesichert, dein Kommentar ist noch nicht gesendet."),
                     action: String(localized: "Sichern und senden"))
    }
    static var rating: DraftWording {
        DraftWording(title: String(localized: "Erst sichern?"), message: String(localized: "Deine Bewertung ist noch nicht gesichert."),
                     action: String(localized: "Sichern"))
    }
    static var check: DraftWording {
        DraftWording(title: String(localized: "Erst sichern?"), message: String(localized: "Deine Prüfung mit den Fotos ist noch nicht gesichert."),
                     action: String(localized: "Sichern"))
    }
    static var recovery: DraftWording {
        DraftWording(title: String(localized: "Erst wiederherstellen?"),
                     message: String(localized: "Der Wiederherstellungsschlüssel ist eingegeben, aber noch nicht geprüft."),
                     action: String(localized: "Wiederherstellen"))
    }
    static var span: DraftWording {
        DraftWording(title: String(localized: "Erst sichern?"), message: String(localized: "Der geänderte Zeitraum ist noch nicht gesichert."),
                     action: String(localized: "Zeitraum sichern"))
    }
}

/// Wo ein Editor auf dem Bildschirm sitzt: das Blatt, in dem er steht, und wie tief es liegt.
@MainActor
final class DraftHost {
    weak var view: UIView?
    /// Das Blatt (oberster Controller über dem Editor). Schwach: Ist es weg, ist der Editor zu.
    private weak var sheet: UIViewController?

    /// Merkt sich das Blatt, sobald die Ansicht im Fenster steht.
    func attach() {
        guard sheet == nil, let view else { return }
        var r: UIResponder? = view
        while let next = r?.next, !(r is UIViewController) { r = next }
        var c = r as? UIViewController
        while let p = c?.parent { c = p }
        sheet = c
    }

    /// Anzahl der Blätter darunter.
    var depth: Int {
        attach()
        var n = 0, c = sheet
        while let p = c?.presentingViewController { n += 1; c = p }
        return n
    }

    /// Das Blatt ist geschlossen (nicht nur von einer weiteren Ansicht im Stapel verdeckt).
    var isGone: Bool {
        guard let sheet else { return view?.window == nil }
        return sheet.viewIfLoaded?.window == nil || sheet.isBeingDismissed
    }

    /// Wegwischen trotz Sperre versucht: Das Blatt meldet es hier, der Editor fragt dann nach.
    private var attempt: DismissAttempt?

    /// Hängt sich an das Blatt, um versuchtes Wegwischen mitzubekommen. SwiftUI bleibt Delegate und bekommt alles weiter.
    func watchDismissAttempts(_ onAttempt: @escaping () -> Void) {
        attach()
        guard let pc = sheet?.presentationController else { return }
        if let a = attempt, pc.delegate === a { a.onAttempt = onAttempt; return }
        let a = DismissAttempt(original: pc.delegate, onAttempt: onAttempt)
        attempt = a
        // Der Delegate ist schwach: Das Blatt hält den Stellvertreter, solange es besteht – auch wenn der Editor vorher geht.
        objc_setAssociatedObject(pc, &DismissAttempt.key, a, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        pc.delegate = a
    }

    /// Schließt, was über dem Blatt liegt (etwa eine Fotoauswahl), damit die Rückfrage zu sehen ist. `true`, wenn etwas zuging.
    func dismissAbove() -> Bool {
        attach()
        guard let above = sheet?.presentedViewController else { return false }
        above.dismiss(animated: false)
        return true
    }
}

/// Leitet alles an den Delegate von SwiftUI weiter und meldet zusätzlich, wenn jemand ein gesperrtes Blatt wegwischen will.
final class DismissAttempt: NSObject, UIAdaptivePresentationControllerDelegate {
    // UIKit fragt `responds(to:)` ohne Akteur, aber immer auf dem Hauptthread.
    nonisolated(unsafe) weak var original: UIAdaptivePresentationControllerDelegate?
    var onAttempt: () -> Void
    nonisolated(unsafe) static var key: UInt8 = 0

    init(original: UIAdaptivePresentationControllerDelegate?, onAttempt: @escaping () -> Void) {
        self.original = original
        self.onAttempt = onAttempt
    }

    override func responds(to aSelector: Selector!) -> Bool {
        super.responds(to: aSelector) || (original?.responds(to: aSelector) ?? false)
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        original?.responds(to: aSelector) == true ? original : nil
    }

    func presentationControllerDidAttemptToDismiss(_ presentationController: UIPresentationController) {
        original?.presentationControllerDidAttemptToDismiss?(presentationController)
        onAttempt()
    }
}

/// Nur für `DraftHost`: eine unsichtbare Ansicht, über die der Editor sein Blatt findet.
struct DraftHostReader: UIViewRepresentable {
    let host: DraftHost

    final class Probe: UIView {
        var onWindow: (() -> Void)?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { onWindow?() }
        }
    }

    func makeUIView(context: Context) -> Probe {
        let v = Probe()
        v.isUserInteractionEnabled = false
        v.isHidden = true
        host.view = v
        v.onWindow = { [weak host] in host?.attach() }
        return v
    }

    func updateUIView(_ uiView: Probe, context: Context) {}
}

/// `discardGuard`: sperrt Wegwischen und fragt – bei „Abbrechen“, beim Versuch wegzuwischen und wenn ein Ziel aus einer
/// Mitteilung kommt – immer gleich: „Erst sichern?“ mit Sichern, Verwerfen und Weiter bearbeiten.
struct DraftGuard: ViewModifier {
    let hasChanges: Bool
    @Binding var confirm: Bool
    let wording: DraftWording
    let save: () async -> Bool
    let discard: () -> Void

    @State private var id = UUID()
    @State private var host = DraftHost()
    @State private var asks = false
    /// Die Rückfrage kam von einer Mitteilung (sonst von „Abbrechen“ oder Wegwischen).
    @State private var fromNotice = false

    private var drafts: Drafts { Drafts.shared }

    /// Wegwischen trotz Sperre versucht: dieselbe Rückfrage wie bei „Abbrechen“.
    private func askOnSwipe() {
        guard hasChanges, !asks else { return }
        fromNotice = false
        asks = true
    }

    func body(content: Content) -> some View {
        let host = host, id = id
        content
            .interactiveDismissDisabled(hasChanges)
            // Die Rückfrage hängt an einer eigenen Ansicht: Zwei Rückfragen am selben Editor kämen sich in die Quere.
            // Ein Hinweis (kein Menü am Rand), damit alle drei Wege als Button zu sehen sind.
            .background {
                DraftHostReader(host: host).frame(width: 0, height: 0).accessibilityHidden(true)
                    .alert(wording.title, isPresented: $asks) {
                        Button(wording.action) {
                            let notice = fromNotice
                            if notice { drafts.choose(.save, by: id) }
                            Task {
                                // Erst die Rückfrage zugehen lassen: Eine weitere (bei Serien) käme sonst nicht.
                                try? await Task.sleep(for: .milliseconds(350))
                                if await !save(), notice { drafts.failed(id) }
                            }
                        }
                        Button(String(localized: "Verwerfen"), role: .destructive) {
                            if fromNotice { drafts.choose(.discard, by: id) }
                            discard()
                        }
                        Button(String(localized: "Weiter bearbeiten"), role: .cancel) {
                            if fromNotice { drafts.choose(.keep, by: id) }
                        }
                    } message: {
                        Text(wording.message)
                    }
            }
            .onChange(of: hasChanges, initial: true) { _, now in
                drafts.update(id, hasChanges: now) { host.depth }
                if now { host.watchDismissAttempts(askOnSwipe) }
            }
            .onAppear {
                drafts.update(id, hasChanges: hasChanges) { host.depth }
                // Schon mit Änderungen geöffnet: Das Blatt steht erst gleich im Fenster.
                if hasChanges { Task { try? await Task.sleep(for: .milliseconds(300)); host.watchDismissAttempts(askOnSwipe) } }
            }
            // „Abbrechen“ im Editor: dieselbe Rückfrage.
            .onChange(of: confirm) { _, now in
                guard now else { return }
                confirm = false
                guard !asks else { return }
                fromNotice = false
                asks = true
            }
            .onChange(of: drafts.asking == id) { _, now in
                guard now else { return }
                // Fragt der Editor schon (Abbrechen), gilt die offene Rückfrage jetzt auch für die Mitteilung.
                if asks { fromNotice = true; return }
                let covered = host.dismissAbove()
                Task {
                    if covered { try? await Task.sleep(for: .milliseconds(400)) }
                    fromNotice = true
                    asks = true
                }
            }
            .onChange(of: asks) { _, now in
                // Ohne Antwort zugegangen (daneben getippt): wie „Weiter bearbeiten“.
                guard !now else { return }
                Task { if drafts.asking == id { drafts.choose(.keep, by: id) } }
            }
            .onDisappear {
                // Nur wenn das Blatt wirklich zu ist – eine Ansicht im Navigationsstapel davor zählt nicht.
                Task {
                    try? await Task.sleep(for: .milliseconds(150))
                    if host.isGone { drafts.closed(id) }
                }
            }
    }
}
