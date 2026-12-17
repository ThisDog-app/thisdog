import Foundation
import Testing
@testable import ThisDog

/// „Was ist neu“: Die gemeinsame Datei `public/data/changelog.json` muss lesbar, absteigend sortiert und richtig
/// nach Plattform gefiltert sein. Android liest dieselbe Datei (Gegenstück: ChangelogTest.kt).
@Suite("Was ist neu")
struct ChangelogTests {
    /// Die Quelle im Repo – dieselbe, die die Android-Tests lesen.
    private func source() throws -> Data {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "public/data/changelog.json")
        return try Data(contentsOf: url)
    }

    private func log() throws -> Changelog { try #require(Changelog.decode(try source())) }

    @Test("Die mitgelieferte Datei ist genau die aus public/data")
    func bundledCopyMatches() throws {
        let bundled = try #require(Bundle.main.url(forResource: "changelog", withExtension: "json"))
        #expect(try Data(contentsOf: bundled) == (try source()), "ios/ThisDog/Resources/changelog.json aus public/data/changelog.json neu kopieren")
    }

    @Test("Gültig: Datum, Fassung und Punkte je Eintrag")
    func valid() throws {
        let log = try log()
        #expect(!log.releases.isEmpty)
        for r in log.releases {
            #expect(Day(iso: r.date) != nil, "Datum \(r.date)")
            #expect(r.ios != nil || r.android != nil, "Eintrag vom \(r.date) ohne Fassung")
            #expect(!r.items.isEmpty, "Eintrag vom \(r.date) ohne Punkte")
            for item in r.items {
                #expect(!item.trimmingCharacters(in: .whitespaces).isEmpty)
                // Nur die zwei bekannten Markierungen; eine vertippte („[ios]“) erschiene sonst auf beiden Plattformen.
                if item.hasPrefix("[") { #expect(item.hasPrefix(Changelog.iosMarker) || item.hasPrefix(Changelog.androidMarker), "Markierung in „\(item)“") }
                #expect(!item.contains("Knopf") && !item.contains("Knöpfe"), "Button, nie Knopf: „\(item)“")
            }
        }
    }

    @Test("Absteigend sortiert: Datum und Fassungen beider Plattformen")
    func sortedDescending() throws {
        let log = try log()
        let dates = log.releases.map(\.date)
        #expect(dates == dates.sorted(by: >))
        let ios = log.releases.compactMap(\.ios)
        #expect(ios == ios.sorted(by: >) && Set(ios).count == ios.count, "iOS-Baus: \(ios)")
        let android = log.releases.compactMap(\.android).map { $0.split(separator: ".").map { Int($0) ?? -1 } }
        #expect(android.allSatisfy { !$0.contains(-1) })
        #expect(zip(android, android.dropFirst()).allSatisfy { $0.lexicographicallyPrecedes($1) == false && $0 != $1 }, "Android-Fassungen absteigend")
    }

    @Test("Plattformfilter: Android-Punkte fehlen, iOS-Punkte ohne Markierung")
    func platformFilter() throws {
        let log = try log()
        let entries = log.iosEntries
        #expect(entries.count == log.releases.filter { $0.ios != nil }.count)
        for e in entries {
            #expect(!e.items.isEmpty)
            #expect(e.items.allSatisfy { !$0.hasPrefix("[") })
        }
        #expect(Changelog.iosText("[Android] Nur dort") == nil)
        #expect(Changelog.iosText("[iOS] Nur hier") == "Nur hier")
        #expect(Changelog.iosText("Für alle") == "Für alle")
        // Eine Fassung nur für Android (z. B. 1.18) erscheint auf iOS nicht.
        #expect(!entries.contains { $0.items.contains("Kein Absturz mehr bei „Runde starten“ auf Android 16.0.") })
    }

    @Test("Hinweis „Neu in dieser Fassung“: einmal je Fassung, nur in der Beta")
    func hint() throws {
        var log = try log()
        let newest = try #require(log.iosEntries.first?.build)
        #expect(WhatsNew.needsHint(log, installed: newest, seen: nil))
        #expect(WhatsNew.needsHint(log, installed: newest, seen: newest - 1))
        #expect(!WhatsNew.needsHint(log, installed: newest, seen: newest))
        // Ein Bau ohne eigenen Eintrag gehört zur jüngsten Fassung davor.
        #expect(log.entry(installed: newest + 5)?.build == newest)
        #expect(!WhatsNew.needsHint(log, installed: newest + 5, seen: newest))
        log.beta = false
        #expect(!WhatsNew.needsHint(log, installed: newest, seen: nil))
    }

    /// Nach drei Tagen gilt die Fassung als gesehen – ohne `hintPending` anzufassen. Das lief beim Start der App mitten
    /// in dessen Initialisierung und brachte sie zum Absturz (rekursives Lock, Bau 27).
    @MainActor @Test func hinweisLaeuftNachDreiTagenAbOhneAbsturz() throws {
        guard WhatsNew.isVisible, let log = WhatsNew.changelog, log.entry(installed: WhatsNew.installed) != nil else { return }
        let defaults = try #require(UserDefaults(suiteName: "test.wasIstNeu.\(UUID().uuidString)"))
        let now = Date(timeIntervalSince1970: 1_900_000_000)
        defaults.set("\(WhatsNew.installed):\(Int(now.timeIntervalSince1970 - WhatsNew.hintLifetime - 60))", forKey: "wasIstNeu.hinweisSeit")
        #expect(!WhatsNew.shouldHint(now: now, defaults: defaults))
        #expect(defaults.object(forKey: "wasIstNeu.gesehen") as? Int == WhatsNew.installed)
        #expect(defaults.string(forKey: "wasIstNeu.hinweisSeit") == nil)
    }
}
