import Foundation
import Testing
import UIKit
@testable import ThisDog

/// Eine Mitteilung wird angetippt, während ein Editor ungesicherte Änderungen hat: erst fragen, dann zum Ziel.
/// Dieselben Fälle prüft Android in `EntwurfTest.kt`.
@Suite("Offene Bearbeitung beim Antippen einer Mitteilung")
@MainActor
struct DraftsTests {
    private let termin = NoticeTarget(tab: .kalender, show: .event(id: "evt_1", day: nil), pack: 7)

    @Test("Ohne ungesicherte Änderungen geht es gleich zum Ziel")
    func nothingOpen() {
        let d = Drafts()
        #expect(!d.intercept(termin))
        let a = UUID()
        d.update(a, hasChanges: false) { 1 }
        #expect(!d.intercept(termin))
        #expect(d.asking == nil)
    }

    @Test("Sichern: Das Ziel wartet, bis der Editor zu ist")
    func save() {
        let d = Drafts(), a = UUID()
        d.update(a, hasChanges: true) { 1 }
        #expect(d.intercept(termin))
        #expect(d.asking == a)
        d.choose(.save, by: a)
        #expect(d.asking == nil)
        #expect(d.released == nil)
        d.update(a, hasChanges: false) { 1 }
        #expect(d.released == nil)
        d.closed(a)
        #expect(d.released == termin)
        #expect(!d.isWaiting)
    }

    @Test("Sichern scheitert (Pflichtfeld): Der Editor bleibt, das Ziel verfällt")
    func saveFails() {
        let d = Drafts(), a = UUID()
        d.update(a, hasChanges: true) { 1 }
        #expect(d.intercept(termin))
        d.choose(.save, by: a)
        d.failed(a)
        #expect(!d.isWaiting)
        d.closed(a)
        #expect(d.released == nil)
    }

    @Test("Bei Serien die Rückfrage abgebrochen: Das Ziel verfällt")
    func abandon() {
        let d = Drafts(), a = UUID()
        d.update(a, hasChanges: true) { 1 }
        #expect(d.intercept(termin))
        d.abandon()
        #expect(d.isWaiting, "Solange gefragt wird, bleibt das Ziel")
        d.choose(.save, by: a)
        d.abandon()
        d.closed(a)
        #expect(d.released == nil)
    }

    @Test("Verwerfen: zum Ziel, sobald der Editor zu ist")
    func discard() {
        let d = Drafts(), a = UUID()
        d.update(a, hasChanges: true) { 1 }
        #expect(d.intercept(termin))
        d.choose(.discard, by: a)
        d.closed(a)
        #expect(d.released == termin)
    }

    @Test("Weiter bearbeiten: Das Ziel verfällt, der Editor bleibt angemeldet")
    func keep() {
        let d = Drafts(), a = UUID()
        d.update(a, hasChanges: true) { 1 }
        #expect(d.intercept(termin))
        d.choose(.keep, by: a)
        #expect(d.asking == nil)
        #expect(!d.isWaiting)
        #expect(d.hasDrafts)
        d.closed(a)
        #expect(d.released == nil)
    }

    @Test("Gestapelte Blätter: Nur der oberste Editor fragt")
    func stacked() {
        let d = Drafts(), unten = UUID(), oben = UUID()
        d.update(oben, hasChanges: true) { 2 }
        d.update(unten, hasChanges: true) { 1 }
        #expect(d.top == oben, "Die Tiefe zählt, nicht die Reihenfolge")
        #expect(d.intercept(termin))
        #expect(d.asking == oben)
        d.choose(.save, by: oben)
        d.closed(oben)
        #expect(d.released == termin)
        // Der darunter hat auch Änderungen: Er fragt als Nächstes.
        d.released = nil
        #expect(d.intercept(termin))
        #expect(d.asking == unten)
    }

    @Test("Gleich tief: Der zuletzt geänderte fragt")
    func sameDepth() {
        let d = Drafts(), a = UUID(), b = UUID()
        d.update(a, hasChanges: true) { 1 }
        d.update(b, hasChanges: true) { 1 }
        #expect(d.top == b)
        d.update(b, hasChanges: false) { 1 }
        #expect(d.top == a)
    }

    @Test("Antworten anderer Editoren zählen nicht")
    func otherEditor() {
        let d = Drafts(), a = UUID(), b = UUID()
        d.update(a, hasChanges: true) { 1 }
        #expect(d.intercept(termin))
        d.choose(.discard, by: b)
        #expect(d.asking == a)
        d.closed(b)
        #expect(d.released == nil)
    }

    @Test("Verschwindet der Editor während der Frage, geht es zum Ziel")
    func vanished() {
        let d = Drafts(), a = UUID()
        d.update(a, hasChanges: true) { 1 }
        #expect(d.intercept(termin))
        d.closed(a)
        #expect(d.released == termin)
        #expect(d.asking == nil)
        #expect(!d.hasDrafts)
    }

    // MARK: Kommentar am Termin und Wortlaut

    @Test("Ein angefangener Kommentar zählt, Leerzeichen nicht")
    func commentPending() {
        #expect(!EventTalk.isPending(""))
        #expect(!EventTalk.isPending("  \n "))
        #expect(EventTalk.isPending("Ich kann erst ab 11."))
    }

    @Test("Termin-Editor: Die Rückfrage sagt, was „Sichern“ tut")
    func eventWording() {
        #expect(EventTalk.wording(eventChanged: true, commentPending: false) == .save)
        #expect(EventTalk.wording(eventChanged: false, commentPending: true) == .comment)
        let both = EventTalk.wording(eventChanged: true, commentPending: true)
        #expect(both == .saveAndComment)
        #expect(both.action == "Sichern und senden")
        #expect(DraftWording.comment.title == "Erst senden?")
        #expect(DraftWording.recovery.action == "Wiederherstellen")
    }

    // MARK: Wegwischen

    /// Steht für den Delegate von SwiftUI: Er sperrt das Wegwischen (`presentationControllerShouldDismiss`).
    private final class SwiftUIDelegate: NSObject, UIAdaptivePresentationControllerDelegate {
        var attempts = 0
        func presentationControllerShouldDismiss(_ presentationController: UIPresentationController) -> Bool { false }
        func presentationControllerDidAttemptToDismiss(_ presentationController: UIPresentationController) { attempts += 1 }
    }

    @Test("Versuchtes Wegwischen: SwiftUI bleibt zuständig, der Editor erfährt es")
    func dismissAttempt() {
        let original = SwiftUIDelegate()
        var asked = 0
        let proxy = DismissAttempt(original: original) { asked += 1 }
        let should = #selector(UIAdaptivePresentationControllerDelegate.presentationControllerShouldDismiss(_:))
        #expect(proxy.responds(to: should), "Die Sperre von SwiftUI muss weiter gelten")
        #expect(proxy.forwardingTarget(for: should) as AnyObject? === original)
        let didDismiss = #selector(UIAdaptivePresentationControllerDelegate.presentationControllerDidDismiss(_:))
        #expect(!proxy.responds(to: didDismiss), "Was SwiftUI nicht kann, kann der Stellvertreter auch nicht")
        let pc = UIPresentationController(presentedViewController: UIViewController(), presenting: nil)
        proxy.presentationControllerDidAttemptToDismiss(pc)
        #expect(asked == 1)
        #expect(original.attempts == 1)
    }
}
