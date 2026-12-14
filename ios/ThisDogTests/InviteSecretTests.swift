import CryptoKit
import Foundation
import Testing
@testable import ThisDog

/// Kurze Einladungslinks: dieselbe Ableitung wie auf Android (Testvektor gemeinsam, berechnet mit Python/hashlib).
@Suite("Kurze Einladungslinks")
struct InviteSecretTests {
    private let vector = InviteSecret(bytes: Data(0..<16))

    @Test("Testvektor: Text, Kennung und Schlüssel wie auf Android")
    func vectorMatches() {
        #expect(vector.text == "AAECAwQFBgcICQoLDA0ODw")
        #expect(vector.lookup == "RmMxe53BDheII8p3poVGjMAQasMnnV6cnanylX9uu_g")
        let hex = vector.wrapKey.withUnsafeBytes { $0.map { String(format: "%02x", $0) }.joined() }
        #expect(hex == "94e0c12a5e8f4b8ad01ef1c65fa7fb4036d84e4c94ea77835273d50969ca843c")
    }

    @Test("Verschließen und Öffnen; ein anderes Geheimnis oder ein anderer Zweck öffnet nicht")
    func sealRoundTrip() throws {
        let key = SymmetricKey(size: .bits256)
        let secret = InviteSecret()
        let sealed = try secret.seal(key, for: .rudel)
        #expect(sealed.count == 80)
        let opened = try #require(secret.open(sealed, for: .rudel))
        #expect(opened == key)
        #expect(InviteSecret().open(sealed, for: .rudel) == nil)
        #expect(secret.open(sealed, for: .freund) == nil)
    }

    @Test("Link: kurz, 22 Zeichen hinter dem #, rund 50 Zeichen insgesamt")
    func linkShape() throws {
        let secret = InviteSecret()
        let link = secret.link(base: URL(string: "https://thisdog.app/rudel/")!)
        #expect(link.absoluteString.count <= 50)
        let parsed = try #require(InviteSecret.parse(link))
        #expect(parsed.purpose == .rudel && parsed.secret == secret)
        let friend = try #require(InviteSecret.parse(secret.link(base: URL(string: "https://thisdog.app/freund/")!)))
        #expect(friend.purpose == .freund)
    }

    @Test("Alte und kaputte Links sind keine kurzen")
    func notShort() {
        #expect(InviteSecret.parse(URL(string: "https://thisdog.app/rudel/abcdefghijklmnopqrstuvwxyz012345#k=AAAA")!) == nil)
        #expect(InviteSecret.parse(URL(string: "https://thisdog.app/rudel/#AAECAwQFBgcICQoLDA0OD")!) == nil)
        #expect(InviteSecret.parse(URL(string: "https://example.org/rudel/#AAECAwQFBgcICQoLDA0ODw")!) == nil)
        #expect(InviteSecret.parse(URL(string: "https://thisdog.app/anmelden/#AAECAwQFBgcICQoLDA0ODw")!) == nil)
        #expect(InviteSecret.isShortBase(URL(string: "https://thisdog.app/rudel/")!))
        #expect(!InviteSecret.isShortBase(URL(string: "https://thisdog.app/rudel/abcdefghijklmnopqrstuvwxyz012345")!))
    }

    @Test("Nur die kanonische Schreibweise gilt (wie Android)")
    func canonical() {
        let ok = "AAECAwQFBgcICQoLDA0ODw"
        #expect(InviteSecret(text: ok) != nil)
        #expect(InviteSecret(text: "AAECAwQFBgcICQoLDA0ODx") == nil)
        #expect(InviteSecret(text: "AAECAwQFBgcICQoLDA0OD_") == nil)
    }
}
