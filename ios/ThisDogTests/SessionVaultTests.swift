import Foundation
import Testing
@testable import ThisDog

/// Kein doppeltes Konto mehr: Anmeldung übersteht die Neuinstallation, verwaiste Konten fallen auf.
@Suite("Anmeldung und doppelte Mitglieder")
struct SessionVaultTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("Neu installiert: ohne Cookie, mit gültiger Sicherung → wiederherstellen")
    func restoresAfterReinstall() throws {
        let saved = SessionVault.Saved(value: "geheim123", expires: now.timeIntervalSince1970 + 86400)
        let c = try #require(SessionVault.restorable(current: nil, saved: saved, now: now))
        #expect(c.name == "stella_session" && c.value == "geheim123" && c.domain == "thisdog.app" && c.isSecure)
    }

    @Test("Nicht wiederherstellen: Cookie schon da, Sicherung abgelaufen oder keine")
    func noRestore() throws {
        let saved = SessionVault.Saved(value: "geheim123", expires: now.timeIntervalSince1970 + 86400)
        let current = try #require(HTTPCookie(properties: [.name: "stella_session", .value: "x", .domain: "thisdog.app", .path: "/"]))
        #expect(SessionVault.restorable(current: current, saved: saved, now: now) == nil)
        #expect(SessionVault.restorable(current: nil, saved: SessionVault.Saved(value: "alt", expires: now.timeIntervalSince1970 - 1), now: now) == nil)
        #expect(SessionVault.restorable(current: nil, saved: nil, now: now) == nil)
    }

    @Test("Zuletzt aktiv als Text")
    func activityText() {
        let t = Int(now.timeIntervalSince1970)
        #expect(MemberActivity.text(nil, now: now) == "noch nie aktiv")
        #expect(MemberActivity.text(t - 600, now: now) == "gerade aktiv")
        #expect(MemberActivity.text(t - 86400, now: now) == "gestern aktiv")
        #expect(MemberActivity.text(t - 3 * 86400, now: now) == "vor 3 Tagen aktiv")
        #expect(MemberActivity.text(t - 40 * 86400, now: now) == "seit über einem Monat nicht aktiv")
    }

    @Test("Namenskern")
    func core() {
        #expect(MemberActivity.core("Andreas 🐶🐾") == "andreas")
        #expect(MemberActivity.core("andreas") == "andreas")
        #expect(MemberActivity.core("🐶") == "")
    }

    @Test("Doppelt: das länger nicht aktive Konto ist das ältere; man selbst und Standardnamen zählen nicht")
    func duplicate() throws {
        let alt = Member(id: 13, name: "Andreas", joinedAt: 100, role: "sitter", lastSeenAt: 1_000)
        let neu = Member(id: 15, name: "Andreas 🐶🐾", joinedAt: 200, role: "sitter", lastSeenAt: 2_000)
        let carsten = Member(id: 14, name: "Carsten", joinedAt: 150, role: "sitter", lastSeenAt: 1_500)
        let me = Member(id: 3, name: "Alex", joinedAt: 1, role: "owner", lastSeenAt: 3_000)
        let dup = try #require(MemberActivity.duplicate(in: [me, alt, carsten, neu], me: 3))
        #expect(dup.older.id == 13 && dup.newer.id == 15)
        // Nie aktiv zählt als ältestes.
        let nie = Member(id: 16, name: "andreas", joinedAt: 300, role: "sitter", lastSeenAt: nil)
        #expect(MemberActivity.duplicate(in: [neu, nie], me: 3)?.older.id == 16)
        #expect(MemberActivity.duplicate(in: [me, carsten, neu], me: 3) == nil)
        let r1 = Member(id: 20, name: "Rudelmitglied", joinedAt: 1, role: "sitter")
        let r2 = Member(id: 21, name: "Rudelmitglied", joinedAt: 2, role: "sitter")
        #expect(MemberActivity.duplicate(in: [r1, r2], me: 3) == nil)
        // Man selbst mit gleichem Namen wie jemand anderes: kein Hinweis.
        let alex2 = Member(id: 22, name: "Alex", joinedAt: 5, role: "sitter", lastSeenAt: 10)
        #expect(MemberActivity.duplicate(in: [me, alex2], me: 3) == nil)
    }
}
