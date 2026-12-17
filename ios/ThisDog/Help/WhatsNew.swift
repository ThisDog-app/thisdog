import SwiftUI

/// „Was ist neu“: das Änderungsprotokoll der Beta, aus `changelog.json` (Quelle: `public/data/changelog.json` im Repo,
/// Kopien in Resources und in den Android-Assets – dieselbe Datei, Gegenstück: WhatsNew.kt).
///
/// Jede Fassung nennt ihren iOS-Bau und ihre Android-Fassung; fehlt eine davon, gab es sie auf dieser Plattform nicht.
/// Punkte mit „[iOS] “ oder „[Android] “ vorn gelten nur dort. Steht `beta` auf `false`, verschwinden Eintrag und Hinweis.
struct Changelog: Decodable, Sendable {
    var beta: Bool
    var releases: [Release]

    struct Release: Decodable, Sendable {
        var date: String
        var ios: Int?
        var android: String?
        var items: [String]
    }

    /// Eine Fassung, wie iOS sie zeigt.
    struct Entry: Identifiable, Equatable, Sendable {
        var build: Int
        var day: Day
        var items: [String]
        var id: Int { build }
    }

    static let iosMarker = "[iOS] "
    static let androidMarker = "[Android] "

    /// Der Punkt, wie iOS ihn zeigt: ohne Markierung, oder `nil`, wenn er nur Android betrifft.
    static func iosText(_ item: String) -> String? {
        if item.hasPrefix(androidMarker) { return nil }
        if item.hasPrefix(iosMarker) { return String(item.dropFirst(iosMarker.count)) }
        return item
    }

    /// Die Fassungen für iOS, in der Reihenfolge der Datei (neueste zuerst).
    var iosEntries: [Entry] {
        releases.compactMap { r in
            guard let build = r.ios, let day = Day(iso: r.date) else { return nil }
            return Entry(build: build, day: day, items: r.items.compactMap(Self.iosText))
        }
    }

    /// Die Fassung, die zu einem installierten Bau gehört: dieselbe oder die jüngste davor.
    func entry(installed: Int) -> Entry? {
        iosEntries.filter { $0.build <= installed }.max { $0.build < $1.build }
    }

    static func decode(_ data: Data) -> Changelog? { try? JSONDecoder().decode(Changelog.self, from: data) }
}

/// Mitgeliefertes Protokoll, installierte Fassung und was davon schon gesehen wurde.
@MainActor
enum WhatsNew {
    static let changelog: Changelog? = Bundle.main.url(forResource: "changelog", withExtension: "json")
        .flatMap { try? Data(contentsOf: $0) }.flatMap(Changelog.decode)

    /// Der iOS-Bau (`CURRENT_PROJECT_VERSION`).
    static let installed = Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0

    /// Nur solange Beta: der Eintrag in den Einstellungen und der Hinweis nach einem Update.
    static var isVisible: Bool { changelog?.beta == true && !(changelog?.iosEntries.isEmpty ?? true) }

    /// Wie lange der Hinweis höchstens stehen bleibt, wenn man ihn nicht antippt.
    static let hintLifetime: TimeInterval = 3 * 86400

    private static let seenKey = "wasIstNeu.gesehen"
    private static let hintKey = "wasIstNeu.hinweisSeit"

    /// Zeigt die Startseite den Hinweis „Neu in dieser Fassung“? Einmal je Fassung, und nur bis zu drei Tage lang.
    static func shouldHint(now: Date = Date(), defaults: UserDefaults = .standard) -> Bool {
        guard isVisible, let changelog else { return false }
        let seen = defaults.object(forKey: seenKey) as? Int
        guard needsHint(changelog, installed: installed, seen: seen) else { return false }
        // Der Hinweis merkt sich, seit wann er steht; nach drei Tagen gilt die Fassung als gesehen.
        let mark = "\(installed)"
        if let since = defaults.string(forKey: hintKey)?.split(separator: ":"), since.count == 2, String(since[0]) == mark,
           let start = TimeInterval(since[1]) {
            // Nicht `markSeen`: Das setzt `hintPending`, und dessen Startwert entsteht gerade hier – ein Zugriff von innen
            // heraus sperrt rekursiv und bringt die App beim Start zum Absturz.
            if now.timeIntervalSince1970 - start > hintLifetime { storeSeen(defaults: defaults); return false }
        } else {
            defaults.set("\(mark):\(Int(now.timeIntervalSince1970))", forKey: hintKey)
        }
        return true
    }

    /// Reine Regel (testbar): Gibt es zur installierten Fassung einen Eintrag, der noch nicht gesehen wurde?
    nonisolated static func needsHint(_ log: Changelog, installed: Int, seen: Int?) -> Bool {
        guard log.beta, let current = log.entry(installed: installed) else { return false }
        return (seen ?? 0) < current.build
    }

    /// Einmal je Start entschieden, damit der Hinweis beim Wechsel der Reiter nicht wiederkommt oder springt.
    static var hintPending: Bool = shouldHint() || DebugArgs.has("-wasIstNeu") || DebugArgs.has("-wasIstNeuListe")

    static func markSeen(defaults: UserDefaults = .standard) {
        hintPending = false
        storeSeen(defaults: defaults)
    }

    /// Die Fassung gilt als gesehen – ohne `hintPending` anzufassen.
    private static func storeSeen(defaults: UserDefaults) {
        defaults.set(installed, forKey: seenKey)
        defaults.removeObject(forKey: hintKey)
    }
}

// MARK: - Ansichten

/// Abschnitt in den Einstellungen (nur solange Beta).
struct WhatsNewSection: View {
    @State private var opens = false

    var body: some View {
        if WhatsNew.isVisible {
            VStack(alignment: .leading, spacing: 10) {
                Text("Was ist neu").font(.display(20, weight: .semibold)).foregroundStyle(Palette.ink)
                Text("ThisDog ist noch in der Beta. Hier steht, was sich mit jeder Fassung geändert hat. Auf diesem Telefon: Fassung \(WhatsNew.installed).")
                    .font(.subheadline).foregroundStyle(Palette.ink2)
                Button(String(localized: "Alle Fassungen ansehen"), icon: "sauber") { opens = true }
                    .buttonStyle(.level(.secondary))
            }
            .sheet(isPresented: $opens) { WhatsNewScreen() }
        }
    }
}

/// Der Hinweis auf der Startseite nach einem Update: eine kleine Kapsel unter dem Gruß, mit Schließen daneben.
/// Er erscheint einmal je Fassung und geht nach dem Antippen, dem Schließen oder spätestens nach drei Tagen.
struct WhatsNewHint: View {
    @State private var shows = WhatsNew.hintPending
    /// `-wasIstNeuListe` öffnet die Liste gleich (Bildschirmfotos).
    @State private var opens = DebugArgs.has("-wasIstNeuListe")

    var body: some View {
        if shows {
            HStack(spacing: 0) {
                Button { opens = true } label: {
                    HStack(spacing: 8) {
                        LineIcon("sauber", size: 18)
                        Text("Neu in dieser Fassung")
                        LineIcon("chevron-rechts", size: 12)
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Palette.accentText)
                    .padding(.leading, 14)
                    .padding(.trailing, 4)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Button { close() } label: {
                    LineIcon("kreuz", size: 12)
                        .foregroundStyle(Palette.ink2)
                        .frame(width: 40, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "Hinweis ausblenden"))
            }
            .background(SelectionPill())
            .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .leading)))
            .sheet(isPresented: $opens, onDismiss: close) { WhatsNewScreen() }
        }
    }

    private func close() {
        WhatsNew.markSeen()
        withAnimation(.snappy) { shows = false }
    }
}

/// Alle Fassungen untereinander, die neueste oben. Die installierte ist markiert, neuere heißen „In Arbeit“.
struct WhatsNewScreen: View {
    @Environment(\.dismiss) private var dismiss
    var entries = WhatsNew.changelog?.iosEntries ?? []
    var installed = WhatsNew.installed

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("Was ist neu")
                        .font(.display(44))
                        .foregroundStyle(Palette.ink)
                    Text("ThisDog ist noch in der Beta. Mit jeder Fassung kommt etwas dazu oder wird besser.")
                        .font(.body).foregroundStyle(Palette.ink2)
                    let current = entries.filter { $0.build <= installed }.map(\.build).max()
                    ForEach(entries) { entry in
                        card(entry, isCurrent: entry.build == current, isComing: entry.build > installed)
                    }
                }
                .frame(maxWidth: 560, alignment: .leading)
                .padding(24)
                .frame(maxWidth: .infinity)
            }
            .background(Palette.paper)
            .glassBar { BarCloseItem { dismiss() } }
        }
        .tint(Palette.accentText)
        .onAppear { WhatsNew.markSeen() }
    }

    private func card(_ entry: Changelog.Entry, isCurrent: Bool, isComing: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 10) { heading(entry, isCurrent: isCurrent, isComing: isComing) }
                VStack(alignment: .leading, spacing: 6) { heading(entry, isCurrent: isCurrent, isComing: isComing) }
            }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(entry.items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Circle().fill(Palette.accent).frame(width: 6, height: 6).alignmentGuide(.firstTextBaseline) { $0[.bottom] + 1 }
                        Text(item).font(.subheadline).foregroundStyle(Palette.ink).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            if isCurrent { RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Palette.accent.opacity(0.5), lineWidth: 1.5) }
        }
        .opacity(isComing ? 0.85 : 1)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func heading(_ entry: Changelog.Entry, isCurrent: Bool, isComing: Bool) -> some View {
        Text(isComing ? String(localized: "In Arbeit") : String(localized: "Fassung \(entry.build)"))
            .font(.display(20, weight: .semibold)).foregroundStyle(Palette.ink)
        Text(isComing ? String(localized: "kommt mit Fassung \(entry.build)") : entry.day.date.formatted(.dateTime.day().month(.wide).locale(AppLocale.current)))
            .font(.subheadline).foregroundStyle(Palette.ink2)
        if isCurrent {
            Text("Deine Fassung")
                .font(.caption.weight(.semibold)).foregroundStyle(Palette.accentText)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(Palette.soft, in: Capsule())
        }
    }
}
