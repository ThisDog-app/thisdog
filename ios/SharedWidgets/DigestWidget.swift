import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
import WidgetKit

/// Widget (iPhone) und Komplikation (Watch): was heute beim Hund erledigt ist und von wem, die Woche als Leine,
/// Hitze, was ansteht und der letzte Bericht. Liegt in beiden Erweiterungen; die Daten legt die jeweilige App in der
/// App-Gruppe ab (`DigestShelf`).
struct DigestEntry: TimelineEntry {
    let date: Date
    let digest: WatchLink.Digest
}

struct DigestProvider: TimelineProvider {
    func placeholder(in context: Context) -> DigestEntry { DigestEntry(date: .now, digest: Self.sample) }

    func getSnapshot(in context: Context, completion: @escaping (DigestEntry) -> Void) {
        let d = DigestShelf.load()
        completion(DigestEntry(date: .now, digest: context.isPreview && d.weekWalks == 0 && d.today == nil ? Self.sample : d))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<DigestEntry>) -> Void) {
        let now = Date.now
        // Um Mitternacht beginnt ein neuer Tag (die Liste von gestern gilt nicht mehr) und vielleicht eine neue Woche.
        let midnight = Calendar.current.startOfDay(for: now).addingTimeInterval(86400 + 60)
        completion(Timeline(entries: [DigestEntry(date: now, digest: DigestShelf.load())], policy: .after(min(midnight, now.addingTimeInterval(3600)))))
    }

    static let sample: WatchLink.Digest = {
        var d = WatchLink.Digest()
        d.dogName = String(localized: "Stella")
        d.weekMeters = 12_400
        d.weekWalks = 6
        d.weekDays = [2100, 3400, 0, 2800, 1900, 2200, 0]
        let now = Date.now
        d.todayOf = now
        d.today = [
            .init(id: "meal_0", title: String(localized: "Füttern"), detail: "", time: "07:30", done: true, symbol: "napf", by: "Anna", at: now.addingTimeInterval(-4 * 3600)),
            .init(id: "walk", title: String(localized: "Runde"), detail: "", time: "", done: true, symbol: "gassi", by: String(localized: "Du"), at: now.addingTimeInterval(-2 * 3600)),
            .init(id: "dose", title: String(localized: "Tablette"), detail: "", time: "12:00", done: false, symbol: "tablette"),
            .init(id: "meal_1", title: String(localized: "Füttern"), detail: "", time: "18:00", done: false, symbol: "napf"),
        ]
        d.lastReport = .init(text: String(localized: "Hat im Park mit Balu getobt und danach brav gefressen. Jetzt schläft sie."), by: "Anna",
                             date: now.addingTimeInterval(-1800), hasPhoto: true)
        return d
    }()
}

// MARK: Farben

/// Wie `Palette` der App. Mandarine als Schrift ist im Hellen dunkler, damit sie ≥ 4,5:1 erreicht. Die Watch ist immer dunkel.
private enum Tone {
    #if os(watchOS)
    static let accent = Color(red: 0xFF / 255, green: 0x87 / 255, blue: 0x46 / 255)
    static let accentText = accent
    static let ink = Color.white
    static let ink2 = Color(white: 0.72)
    static let line = Color(white: 0.3)
    static let soft = Color(red: 0x3A / 255, green: 0x25 / 255, blue: 0x19 / 255)
    #else
    static let accent = dynamic(0xEE6A24, 0xFF8746)
    static let accentText = dynamic(0xB5470F, 0xFF8746)
    static let ink = dynamic(0x241E2B, 0xF1EEF4)
    static let ink2 = dynamic(0x69627A, 0xB3ACBF)
    static let line = dynamic(0xF2C7AE, 0x5A3A28)
    static let soft = dynamic(0xFDEADF, 0x3A2519)
    static let surface = dynamic(0xFFFBF8, 0x211E26)

    private static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        func ui(_ v: UInt32) -> UIColor {
            UIColor(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
        }
        return Color(UIColor { $0.userInterfaceStyle == .dark ? ui(dark) : ui(light) })
    }
    #endif
}

struct DigestWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "thisdog.woche", provider: DigestProvider()) { entry in
            DigestWidgetView(entry: entry)
                .containerBackground(for: .widget) { DigestBackground() }
        }
        .configurationDisplayName("Heute beim Hund")
        .description("Wer gefüttert hat und mit wem er draußen war, die Woche als Leine, Hitze und der letzte Bericht.")
        #if os(watchOS)
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline, .accessoryCorner])
        #else
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryCircular, .accessoryRectangular, .accessoryInline])
        #endif
    }
}

/// Auf dem Home-Bildschirm warm wie die Karte der Startseite; auf dem Sperrbildschirm und der Watch das System.
private struct DigestBackground: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        #if os(watchOS)
        Color.clear
        #else
        switch family {
        case .systemSmall, .systemMedium, .systemLarge:
            LinearGradient(colors: [Tone.soft, Tone.surface], startPoint: .topLeading, endPoint: .bottomTrailing)
        default:
            Color.clear
        }
        #endif
    }
}

struct DigestWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: DigestEntry

    private var d: WatchLink.Digest { entry.digest }
    /// Für die Woche reicht eine Nachkommastelle.
    private var km: String { (d.weekMeters / 1000).formatted(.number.precision(.fractionLength(1)).locale(AppLocale.current)) }
    private var chores: [WatchLink.Digest.Chore] { d.chores(at: entry.date) }
    private var doneCount: Int { chores.filter(\.done).count }
    private var heat: Asphalt.Paws? { d.heat(at: entry.date) }
    private var name: String { d.dogName.isEmpty ? String(localized: "Gassi") : d.dogName }

    var body: some View {
        switch family {
        case .accessoryInline: inline
        case .accessoryCircular: circular
        case .accessoryRectangular: rectangular
        #if os(watchOS)
        case .accessoryCorner: corner
        #endif
        case .systemMedium: medium
        case .systemLarge: large
        default: small
        }
    }

    // MARK: Sperrbildschirm und Watch

    @ViewBuilder
    private var inline: some View {
        if chores.isEmpty {
            Label("\(km) km diese Woche", systemImage: "pawprint.fill")
        } else {
            Label(String(localized: "\(doneCount) von \(chores.count) erledigt · \(km) km"), systemImage: "pawprint.fill")
        }
    }

    /// Ein Ring: wie viel von heute erledigt ist – ohne Liste die Kilometer der Woche.
    @ViewBuilder
    private var circular: some View {
        if chores.isEmpty {
            VStack(spacing: 0) {
                Image(systemName: heat != nil ? "sun.max.fill" : "pawprint.fill").font(.caption)
                Text(km).font(.system(.headline, design: .rounded)).monospacedDigit().minimumScaleFactor(0.6)
                Text("km").font(.caption2)
            }
            .widgetAccentable()
        } else {
            Gauge(value: Double(doneCount), in: 0...Double(chores.count)) {
                Image(systemName: "pawprint.fill")
            } currentValueLabel: {
                VStack(spacing: -2) {
                    Image(systemName: doneCount == chores.count ? "checkmark" : "pawprint.fill").font(.system(size: 11, weight: .bold))
                    Text("\(doneCount)/\(chores.count)").font(.system(.body, design: .rounded, weight: .semibold)).monospacedDigit()
                        .minimumScaleFactor(0.6)
                }
            }
            .gaugeStyle(.accessoryCircularCapacity)
            .widgetAccentable()
            .accessibilityLabel(String(localized: "Heute \(doneCount) von \(chores.count) erledigt"))
        }
    }

    #if os(watchOS)
    private var corner: some View {
        Image(systemName: heat != nil ? "sun.max.fill" : "pawprint.fill").font(.title3).widgetAccentable()
            .widgetLabel {
                if chores.isEmpty {
                    Text("\(km) km")
                } else {
                    Gauge(value: Double(doneCount), in: 0...Double(chores.count)) { Text("Heute") } currentValueLabel: { Text("\(doneCount)/\(chores.count)") }
                        .tint(Tone.accent)
                }
            }
    }
    #endif

    /// Name und Stand, das Nächste, was offen ist, darunter die Woche als kleine Leine.
    private var rectangular: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: "pawprint.fill")
                Text(chores.isEmpty ? name : String(localized: "\(name) · \(doneCount)/\(chores.count)"))
            }
            .font(.caption2.weight(.semibold)).widgetAccentable().lineLimit(1)
            Text(nextLine).font(.system(.headline, design: .rounded)).lineLimit(1).minimumScaleFactor(0.75)
            if let days = d.weekDays, days.count == 7 {
                DigestLeash(days: days, today: entry.date, dots: 3.5, compact: true).frame(height: 12)
            } else {
                Text("\(km) km diese Woche").font(.caption2).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Das Wichtigste in einer Zeile: Hitze, dann was als Nächstes offen ist, sonst die Woche.
    private var nextLine: String {
        if heat != nil, let air = d.air { return String(localized: "\(Int(air.rounded())) °C – Asphalt heiß") }
        if let open = chores.first(where: { !$0.done }) {
            return open.time.isEmpty ? open.title : String(localized: "\(open.title) um \(open.time)")
        }
        if !chores.isEmpty { return String(localized: "Alles erledigt") }
        if let due = d.dues.first { return Self.dueLine(due, now: entry.date) }
        return String(localized: "\(km) km diese Woche")
    }

    // MARK: Home-Bildschirm

    private var small: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            if chores.isEmpty {
                weekNumber(size: 30)
                Spacer(minLength: 0)
                if let note { Text(note).font(.caption.weight(.semibold)).foregroundStyle(heat != nil ? .red : Tone.accentText).lineLimit(2) }
            } else {
                Text(doneCount == chores.count ? String(localized: "Alles erledigt") : String(localized: "\(doneCount) von \(chores.count) erledigt"))
                    .font(.system(.headline, design: .rounded)).foregroundStyle(Tone.ink)
                ChoreDots(chores: Array(chores.prefix(5)))
                Spacer(minLength: 0)
                if let last = chores.filter({ $0.done && $0.at != nil }).max(by: { $0.at! < $1.at! }) {
                    Text(Self.whoLine(last)).font(.caption2).foregroundStyle(Tone.ink2).lineLimit(2)
                }
            }
            if let days = d.weekDays, days.count == 7 {
                DigestLeash(days: days, today: entry.date, dots: 3.2, compact: true).frame(height: 12)
            }
        }
    }

    private var medium: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                header
                weekNumber(size: 30)
                Spacer(minLength: 0)
                if let days = d.weekDays, days.count == 7 {
                    DigestLeash(days: days, today: entry.date, dots: 4, compact: false).frame(height: 30)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 7) {
                if chores.isEmpty {
                    extras(limit: 2)
                } else {
                    ForEach(chores.prefix(4)) { ChoreRow(chore: $0) }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var large: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                header
                Spacer()
                Text("\(km) km · \(d.weekWalks) Runden").font(.caption.weight(.semibold)).foregroundStyle(Tone.ink2).monospacedDigit()
            }
            if let days = d.weekDays, days.count == 7 {
                DigestLeash(days: days, today: entry.date, dots: 5, compact: false).frame(height: 40)
            }
            if !chores.isEmpty {
                Text(doneCount == chores.count ? String(localized: "Heute: alles erledigt") : String(localized: "Heute: \(doneCount) von \(chores.count) erledigt"))
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Tone.ink)
                VStack(alignment: .leading, spacing: 7) { ForEach(chores.prefix(5)) { ChoreRow(chore: $0) } }
            }
            Spacer(minLength: 0)
            extras(limit: chores.isEmpty ? 3 : 1)
        }
    }

    private var header: some View {
        HStack(spacing: 5) {
            Image("icon-hund").resizable().renderingMode(.template).scaledToFit().frame(width: 15, height: 15)
            Text(name).lineLimit(1)
        }
        .font(.caption.weight(.semibold)).foregroundStyle(Tone.accentText)
    }

    private func weekNumber(size: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(km).font(.system(size: size, weight: .bold, design: .rounded)).monospacedDigit().minimumScaleFactor(0.6).foregroundStyle(Tone.ink)
            Text(d.weekWalks == 1 ? String(localized: "km, 1 Runde") : String(localized: "km, \(d.weekWalks) Runden"))
                .font(.caption).foregroundStyle(Tone.ink2)
        }
    }

    /// Was neben der Liste wichtig ist: Bericht, Hitze, was ansteht – höchstens `limit` davon.
    @ViewBuilder
    private func extras(limit: Int) -> some View {
        let report = d.lastReport.map { r in AnyView(ReportQuote(note: r, now: entry.date)) }
        let heatV = heat.map { AnyView(heatView($0)) }
        let dueV = d.dues.first.map { AnyView(dueView($0)) }
        let all = [heatV, report, dueV].compactMap { $0 }
        if all.isEmpty {
            Text(d.weekWalks == 1 ? String(localized: "1 Runde seit Montag") : String(localized: "\(d.weekWalks) Runden seit Montag"))
                .font(.subheadline).foregroundStyle(Tone.ink2)
        } else {
            ForEach(Array(all.prefix(limit).enumerated()), id: \.offset) { $0.element }
        }
    }

    private var note: String? {
        if heat != nil, let air = d.air { return String(localized: "\(Int(air.rounded())) °C – Asphalt heiß") }
        if let due = d.dues.first { return Self.dueLine(due, now: entry.date) }
        return nil
    }

    private func heatView(_ p: Asphalt.Paws) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Label("\(Int((d.air ?? 0).rounded())) °C", systemImage: "sun.max.fill").font(.subheadline.weight(.semibold))
                .foregroundStyle(p == .bad ? .red : .orange)
            Text("Asphalt etwa \(Int((d.surface(at: entry.date) ?? 0).rounded())) °C").font(.caption).foregroundStyle(Tone.ink2)
        }
    }

    private func dueView(_ due: WatchLink.Digest.Due) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(due.title).font(.subheadline.weight(.semibold)).foregroundStyle(Tone.ink).lineLimit(1)
            Text(Self.dueLine(due, now: entry.date)).font(.caption).foregroundStyle(Tone.ink2).lineLimit(1)
        }
    }

    /// „Anna, 8:12“
    static func whoLine(_ c: WatchLink.Digest.Chore) -> String {
        let time = c.at?.formatted(date: .omitted, time: .shortened) ?? ""
        let what = c.symbol == "gassi" ? String(localized: "Zuletzt draußen") : c.symbol == "napf" ? String(localized: "Zuletzt gefüttert") : c.title
        guard let by = c.by else { return "\(what): \(time)" }
        return "\(what): \(by), \(time)"
    }

    static func dueLine(_ due: WatchLink.Digest.Due, now: Date) -> String {
        let cal = Calendar.current
        let n = cal.dateComponents([.day], from: cal.startOfDay(for: now), to: cal.startOfDay(for: due.due)).day ?? 0
        switch n {
        case ..<(-1): return String(localized: "\(due.kind), seit \(-n) Tagen fällig")
        case -1: return String(localized: "\(due.kind), seit gestern fällig")
        case 0: return String(localized: "\(due.kind), heute fällig")
        case 1: return String(localized: "\(due.kind), morgen fällig")
        default: return String(localized: "\(due.kind), in \(n) Tagen fällig")
        }
    }
}

// MARK: Bausteine

/// Die Woche als Leine: Montag bis Sonntag hängt sie zwischen den Tagen locker durch; ein Punkt je Tag, umso größer,
/// je weiter ihr gegangen seid. Heute ist umrandet.
private struct DigestLeash: View {
    let days: [Double]
    let today: Date
    var dots: CGFloat
    var compact: Bool

    var body: some View {
        let todayIndex = (Calendar.current.component(.weekday, from: today) + 5) % 7
        let labels = Self.weekdayLabels
        GeometryReader { g in
            let labelSpace: CGFloat = compact ? 0 : 13
            let y = (g.size.height - labelSpace) / 2
            let inset = dots * 2.4
            let step = (g.size.width - inset * 2) / 6
            let sag = min(step * 0.18, compact ? 2.5 : 5)
            let points = (0..<13).map { i in
                CGPoint(x: inset + CGFloat(i) * step / 2, y: y + (i % 2 == 1 ? sag : 0))
            }
            ZStack(alignment: .topLeading) {
                LeashShape(points: points)
                    .stroke(Tone.accent.opacity(0.55), style: StrokeStyle(lineWidth: compact ? 1.2 : 1.8, lineCap: .round))
                    .widgetAccentable()
                ForEach(0..<7, id: \.self) { i in
                    let km = days[i] / 1000
                    let r = km > 0 ? dots + CGFloat(min(km, 6)) * dots * 0.28 : dots * 0.75
                    let x = inset + CGFloat(i) * step
                    Group {
                        if km > 0 {
                            Circle().fill(Tone.accent.opacity(i > todayIndex ? 0.3 : 1)).widgetAccentable()
                        } else {
                            Circle().strokeBorder(Tone.accent.opacity(i > todayIndex ? 0.3 : 0.7), lineWidth: 1.2)
                        }
                    }
                    .frame(width: r * 2, height: r * 2)
                    .overlay { if i == todayIndex { Circle().strokeBorder(Tone.ink, lineWidth: 1.2).padding(-2.5) } }
                    .position(x: x, y: y)
                    if !compact {
                        Text(labels[i]).font(.system(size: 9, weight: i == todayIndex ? .bold : .medium)).foregroundStyle(Tone.ink2)
                            .position(x: x, y: g.size.height - 5)
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Diese Woche \(WalkText.km(days.reduce(0, +))) km"))
    }

    /// „M D M D F S S“, Montag zuerst.
    static var weekdayLabels: [String] {
        var cal = Calendar.current
        cal.locale = AppLocale.current
        let s = cal.veryShortStandaloneWeekdaySymbols
        return Array(s[1...]) + [s[0]]
    }
}

/// Icon, was, und wer es wann gemacht hat – oder wann es ansteht.
private struct ChoreRow: View {
    let chore: WatchLink.Digest.Chore

    var body: some View {
        HStack(spacing: 8) {
            ZStack(alignment: .bottomTrailing) {
                Image("icon-\(chore.symbol)").resizable().renderingMode(.template).scaledToFit()
                    .frame(width: 15, height: 15)
                    .foregroundStyle(chore.done ? Tone.accentText : Tone.ink2)
                    .frame(width: 26, height: 26)
                    .background(chore.done ? Tone.soft : Color.clear, in: Circle())
                    .overlay { if !chore.done { Circle().strokeBorder(Tone.line, lineWidth: 1.2) } }
                if chore.done {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Tone.accent).background(Circle().fill(.background).padding(1)).offset(x: 3, y: 3)
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(chore.title).font(.caption.weight(.semibold)).foregroundStyle(Tone.ink).lineLimit(1)
                Text(sub).font(.caption2).foregroundStyle(Tone.ink2).lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var sub: String {
        if chore.done {
            let time = chore.at?.formatted(date: .omitted, time: .shortened)
            switch (time, chore.by) {
            case let (t?, by?): return "\(t) · \(by)"
            case let (t?, nil): return t
            case let (nil, by?): return by
            default: return String(localized: "Erledigt")
            }
        }
        return chore.time.isEmpty ? (chore.detail.isEmpty ? String(localized: "Offen") : chore.detail) : String(localized: "um \(chore.time)")
    }
}

/// Für „klein“: je Aufgabe ein Kreis mit Icon, gefüllt wenn erledigt.
private struct ChoreDots: View {
    let chores: [WatchLink.Digest.Chore]

    var body: some View {
        HStack(spacing: 5) {
            ForEach(chores) { c in
                Image("icon-\(c.symbol)").resizable().renderingMode(.template).scaledToFit()
                    .frame(width: 13, height: 13)
                    .foregroundStyle(c.done ? Color.white : Tone.ink2)
                    .frame(width: 25, height: 25)
                    .background(c.done ? Tone.accent : Color.clear, in: Circle())
                    .overlay { if !c.done { Circle().strokeBorder(Tone.line, lineWidth: 1.2) } }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Der letzte Bericht als Zitat an einem Stück Leine.
private struct ReportQuote: View {
    let note: WatchLink.Digest.Note
    let now: Date

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Capsule().fill(Tone.accent).frame(width: 3).widgetAccentable()
            VStack(alignment: .leading, spacing: 2) {
                Text(note.text).font(.caption).foregroundStyle(Tone.ink).lineLimit(3)
                Text("\(note.by) · \(note.date.formatted(.relative(presentation: .named, unitsStyle: .abbreviated).locale(AppLocale.current)))")
                    .font(.caption2).foregroundStyle(Tone.ink2).lineLimit(1)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
