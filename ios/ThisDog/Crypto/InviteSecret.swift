import CryptoKit
import Foundation

/// Das Geheimnis eines kurzen Einladungslinks: thisdog.app/rudel/#<Geheimnis> (Rudel) und thisdog.app/freund/#<Geheimnis>.
///
/// Früher trug der Link zwei Teile – das Geheimnis für den Server im Pfad und den Schlüssel hinter dem „#“ – und war
/// gut hundert Zeichen lang. Jetzt sind es 16 Zufallsbytes (22 Zeichen) hinter dem „#“, die nie beim Server ankommen.
/// Daraus entstehen zwei Dinge, die sich nicht ineinander umrechnen lassen:
/// - `lookup`: die Kennung, unter der der Server die Einladung findet (er speichert davon nur den Hash);
/// - `wrapKey`: der Schlüssel, mit dem der Rudel- bzw. Freundschaftsschlüssel verschlossen beim Server liegt.
/// Der Server sieht also nur die Kennung und den verschlossenen Schlüssel – öffnen kann ihn allein, wer den Link hat.
/// Dasselbe Verfahren, byte-genau, auf Android (`crypto/InviteSecret.kt`).
struct InviteSecret: Equatable {
    enum Purpose: String { case rudel, freund }

    let bytes: Data

    init() {
        bytes = Data(SymmetricKey(size: .bits128).withUnsafeBytes { Array($0) })
    }

    init?(text: String) {
        guard text.count == 22, text.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }),
              let data = Base64URL.decode(text), data.count == 16,
              // Nur die kanonische Schreibweise (wie Android): Ein verfälschtes letztes Zeichen gilt nicht als dasselbe Geheimnis.
              Base64URL.encode(data) == text else { return nil }
        bytes = data
    }

    init(bytes: Data) { self.bytes = bytes }

    var text: String { Base64URL.encode(bytes) }

    var lookup: String {
        Base64URL.encode(Data(SHA256.hash(data: Data("thisdog/einladung/kennung".utf8) + bytes)))
    }

    var wrapKey: SymmetricKey {
        SymmetricKey(data: Data(SHA256.hash(data: Data("thisdog/einladung/schluessel".utf8) + bytes)))
    }

    private static func context(_ p: Purpose) -> Data { Data("thisdog/einladung/\(p.rawValue)".utf8) }

    /// Den Schlüssel verschließen, der mit der Einladung reist.
    func seal(_ key: SymmetricKey, for purpose: Purpose) throws -> String {
        let raw = key.withUnsafeBytes { Data($0) }
        guard let combined = try AES.GCM.seal(raw, using: wrapKey, authenticating: Self.context(purpose)).combined else {
            throw CryptoKitError.incorrectParameterSize
        }
        return Base64URL.encode(combined)
    }

    /// Den verschlossenen Schlüssel vom Server öffnen; `nil`, wenn er nicht zu diesem Geheimnis (oder Zweck) gehört.
    func open(_ sealed: String, for purpose: Purpose) -> SymmetricKey? {
        guard let data = Base64URL.decode(sealed), let box = try? AES.GCM.SealedBox(combined: data),
              let raw = try? AES.GCM.open(box, using: wrapKey, authenticating: Self.context(purpose)), raw.count == 32 else { return nil }
        return SymmetricKey(data: raw)
    }

    /// Ein kurzer Link: genau der Pfad /rudel/ bzw. /freund/ und 22 Zeichen hinter dem „#“.
    static func parse(_ url: URL) -> (purpose: Purpose, secret: InviteSecret)? {
        guard url.host() == "thisdog.app" else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count == 1, let purpose = Purpose(rawValue: parts[0]),
              let fragment = url.fragment(percentEncoded: false), let secret = InviteSecret(text: fragment) else { return nil }
        return (purpose, secret)
    }

    /// Der Link zum Teilen: was der Server als Adresse nennt („https://thisdog.app/rudel/“), dahinter das Geheimnis.
    func link(base: URL) -> URL {
        URL(string: base.absoluteString + "#" + text) ?? base
    }

    /// Hat der Server den kurzen Weg genommen? Er nennt dann nur den Pfad. Ein älterer Server liefert einen
    /// vollständigen Link mit eigenem Geheimnis – dahinter darf dann nur der alte Schlüsselteil (#k=…).
    static func isShortBase(_ url: URL) -> Bool {
        url.pathComponents.filter { $0 != "/" }.count == 1
    }
}

/// Base64 in der Schreibweise für Adressen, ohne „=“ am Ende.
enum Base64URL {
    static func encode(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ text: String) -> Data? {
        var b64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        return Data(base64Encoded: b64)
    }
}
