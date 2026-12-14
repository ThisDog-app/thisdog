import Foundation
import Security

/// Die Anmeldung übersteht eine Neuinstallation.
///
/// Angemeldet ist die App über das Sitzungs-Cookie `stella_session`, das `URLSession` im Container der App aufbewahrt.
/// Wird die App gelöscht, ist es weg – und ein Gerätekonto ohne E-Mail ließ sich danach nicht mehr erreichen: Beim
/// nächsten Einladungslink entstand ein zweites Konto, und derselbe Mensch stand zweimal im Rudel. Deshalb liegt das
/// Cookie zusätzlich im Schlüsselbund, der das Löschen der App übersteht. Nur auf diesem Gerät, nicht über iCloud:
/// Ein Gerätekonto gehört zu einem Gerät. Dasselbe auf Android über Google Block Store (`data/SessionVault.kt`).
enum SessionVault {
    static let cookieName = "stella_session"
    static let host = "thisdog.app"
    private static let service = "app.thisDog.sitzung"

    struct Saved: Codable, Equatable {
        let value: String
        /// Ablauf, Sekunden seit 1970.
        let expires: Double
    }

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: cookieName]
    }

    static func load() -> Saved? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return try? JSONDecoder().decode(Saved.self, from: data)
    }

    private static func store(_ saved: Saved) {
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = try? JSONEncoder().encode(saved)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    static func clear() {
        SecItemDelete(query as CFDictionary)
        lastSaved = nil
    }

    /// Was zuletzt gesichert wurde – damit nicht jede Antwort in den Schlüsselbund schreibt.
    nonisolated(unsafe) private static var lastSaved: Saved?

    private static func sessionCookie(in storage: HTTPCookieStorage) -> HTTPCookie? {
        storage.cookies(for: URL(string: "https://\(host)/api/")!)?.first { $0.name == cookieName }
    }

    /// Nach jeder Antwort: Hat der Server ein neues oder erneuertes Cookie gesetzt, kommt es in den Schlüsselbund.
    static func save(from storage: HTTPCookieStorage) {
        guard let c = sessionCookie(in: storage), let expires = c.expiresDate else { return }
        let saved = Saved(value: c.value, expires: expires.timeIntervalSince1970)
        if saved == lastSaved { return }
        if lastSaved == nil, load() == saved { lastSaved = saved; return }
        store(saved)
        lastSaved = saved
    }

    /// Beim Start, vor der ersten Anfrage: Fehlt das Cookie (neu installiert), kommt es aus dem Schlüsselbund zurück.
    @discardableResult
    static func restore(into storage: HTTPCookieStorage, now: Date = Date()) -> Bool {
        guard let cookie = restorable(current: sessionCookie(in: storage), saved: load(), now: now) else { return false }
        storage.setCookie(cookie)
        return true
    }

    /// Die Entscheidung, rein und testbar: wiederherstellen nur, wenn keins da ist und das gesicherte noch gilt.
    static func restorable(current: HTTPCookie?, saved: Saved?, now: Date) -> HTTPCookie? {
        guard current == nil, let saved, saved.expires > now.timeIntervalSince1970 else { return nil }
        return HTTPCookie(properties: [
            .name: cookieName, .value: saved.value, .domain: host, .path: "/",
            .secure: "TRUE", .expires: Date(timeIntervalSince1970: saved.expires),
        ])
    }
}

/// Zuletzt aktiv und doppelte Mitglieder im Rudel.
enum MemberActivity {
    /// „gerade aktiv“, „heute aktiv“, „gestern aktiv“, „vor 3 Tagen aktiv“, „seit über einem Monat nicht aktiv“, „noch nie aktiv“.
    static func text(_ lastSeenAt: Int?, now: Date = Date()) -> String {
        guard let lastSeenAt else { return String(localized: "noch nie aktiv") }
        let seen = Date(timeIntervalSince1970: TimeInterval(lastSeenAt))
        if now.timeIntervalSince(seen) < 30 * 60 { return String(localized: "gerade aktiv") }
        let days = Day(date: seen).days(until: Day(date: now))
        switch days {
        case ...0: return String(localized: "heute aktiv")
        case 1: return String(localized: "gestern aktiv")
        case 2...30: return String(localized: "vor \(days) Tagen aktiv")
        default: return String(localized: "seit über einem Monat nicht aktiv")
        }
    }

    /// Der Kern eines Namens: erstes Wort, nur Buchstaben und Ziffern, klein („Andreas 🐶🐾“ → „andreas“).
    static func core(_ name: String) -> String {
        let first = name.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? ""
        return String(first.filter { $0.isLetter || $0.isNumber }).lowercased()
    }

    struct Duplicate: Equatable {
        let name: String
        let older: Member
        let newer: Member
    }

    /// Steht jemand (nicht man selbst) zweimal im Rudel? „Älter“ ist das länger nicht aktive Konto, bei Gleichstand das
    /// früher beigetretene. Standardnamen („Rudelmitglied“) zählen nicht.
    static func duplicate(in members: [Member], me: Int?) -> Duplicate? {
        let others = members.filter { $0.id != me }
        let groups = Dictionary(grouping: others) { core($0.name) }
        for (key, list) in groups.sorted(by: { $0.key < $1.key }) where !key.isEmpty && key != "rudelmitglied" && list.count > 1 {
            let sorted = list.sorted { a, b in
                let la = a.lastSeenAt ?? 0, lb = b.lastSeenAt ?? 0
                return la != lb ? la < lb : a.joinedAt < b.joinedAt
            }
            return Duplicate(name: sorted.last!.name, older: sorted[0], newer: sorted.last!)
        }
        return nil
    }
}
