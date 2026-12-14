import SwiftUI
import UIKit

/// Das Button-Konzept von ThisDog: acht Stufen, alle Kontraste ≥ 4,5:1 (hell und dunkel).
///
/// 1 `.accent` – Neues beginnen (Runde starten, Termin anlegen, Einladen). Höchstens einer je Bildschirm.
/// 2 `.confirm` – Abschließen, Fertig, Übernehmen, Sichern als Button.
/// 3 `.secondary` – weitere Wege neben der Hauptaktion (Link teilen, Pause, Verlauf).
/// 4 `.quiet` – Abbrechen, Weiterlaufen, Später.
/// 5 `.textLink` – im Fließtext oder an Zeilen („Mahlzeiten festlegen“, „Alle anzeigen“).
/// 6 `.destructive` – Löschen, Verlassen, Entfernen. Immer mit Rückfrage.
/// 7 `.symbol` – nur ein Symbol (Glocke, Stift, Schließen), mindestens 44 pt.
/// 8 Aus – `.disabled(true)`: 40 % Deckkraft, Beschriftung bleibt lesbar; den Grund daneben schreiben.
///
/// Stufen 1–4 sind Kapseln mit mindestens 52 pt Höhe. Mandarine (`Palette.accent`) bleibt für Flächen, Symbole und
/// Markierungen; als Textfarbe gilt nur `Palette.accentText`.
enum ButtonLevel {
    case accent, confirm, secondary, quiet

    var fill: Color {
        switch self {
        case .accent: Palette.accent
        case .confirm: Palette.ink
        case .secondary: Palette.soft
        case .quiet: .clear
        }
    }

    var text: Color {
        switch self {
        case .accent: Palette.onAccent
        case .confirm: Palette.paper
        case .secondary: Palette.accentText
        case .quiet: Palette.ink
        }
    }
}

/// Stufen 1–4: Kapsel, mindestens 52 pt hoch. `compact`: nur so breit wie die Beschriftung (sonst volle Breite).
struct LevelButtonStyle: ButtonStyle {
    let level: ButtonLevel
    var compact = false
    /// Kleinere Kapsel für Zeilen (Gefüttert, Erledigt): bleibt mindestens 44 pt hoch.
    var small = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(small ? .subheadline.weight(.semibold) : .headline)
            .foregroundStyle(level.text)
            .multilineTextAlignment(.center)
            .padding(.horizontal, small ? 14 : 20)
            .padding(.vertical, small ? 6 : 10)
            .frame(maxWidth: compact ? nil : .infinity, minHeight: small ? 44 : 52)
            .background(level.fill, in: Capsule())
            .overlay {
                if level == .quiet { Capsule().strokeBorder(Palette.line, lineWidth: 1.5) }
            }
            .contentShape(Capsule())
            .contentShape(.hoverEffect, Capsule())
            .hoverEffect(.highlight)
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.4)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Stufe 5: Textlink in `accentText`, Trefferfläche mindestens 44 pt hoch.
struct TextLinkButtonStyle: ButtonStyle {
    var font: Font = .subheadline.weight(.semibold)
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(font)
            .foregroundStyle(Palette.accentText)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .opacity(enabled ? (configuration.isPressed ? 0.6 : 1) : 0.4)
    }
}

/// Stufe 6: zerstörend. `filled: false` als Textzeile (Formular, Liste), sonst als leise Kapsel mit roter Schrift.
struct DestructiveButtonStyle: ButtonStyle {
    var filled = true
    var compact = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        Group {
            if filled {
                configuration.label
                    .font(.headline)
                    .foregroundStyle(Palette.danger)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 20).padding(.vertical, 10)
                    .frame(maxWidth: compact ? nil : .infinity, minHeight: 52)
                    .overlay { Capsule().strokeBorder(Palette.line, lineWidth: 1.5) }
                    .contentShape(Capsule())
            } else {
                configuration.label
                    .foregroundStyle(Palette.danger)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
        }
        .opacity(enabled ? (configuration.isPressed ? 0.6 : 1) : 0.4)
    }
}

/// Stufe 7: nur ein Symbol – Kreis mit feiner Kontur, mindestens 44 pt.
struct SymbolButtonStyle: ButtonStyle {
    var size: CGFloat = 44
    var outlined = true
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Palette.ink2)
            .frame(width: max(size, 44), height: max(size, 44))
            .overlay { if outlined { Circle().strokeBorder(Palette.line, lineWidth: 1) } }
            .contentShape(Circle())
            .contentShape(.hoverEffect, Circle())
            .hoverEffect(.highlight)
            .opacity(enabled ? (configuration.isPressed ? 0.6 : 1) : 0.4)
    }
}

extension ButtonStyle where Self == LevelButtonStyle {
    /// Stufe 1: Neues beginnen. Höchstens einer je Bildschirm.
    static var accent: LevelButtonStyle { LevelButtonStyle(level: .accent) }
    /// Stufe 2: Abschließen, Fertig, Übernehmen.
    static var confirm: LevelButtonStyle { LevelButtonStyle(level: .confirm) }
    /// Stufe 3: weitere Wege neben der Hauptaktion.
    static var secondary: LevelButtonStyle { LevelButtonStyle(level: .secondary) }
    /// Stufe 4: Abbrechen, Weiterlaufen, Später.
    static var quiet: LevelButtonStyle { LevelButtonStyle(level: .quiet) }
    /// Eine Stufe, so breit wie die Beschriftung (`small`: für Zeilen, 44 pt hoch).
    static func level(_ level: ButtonLevel, compact: Bool = true, small: Bool = false) -> LevelButtonStyle {
        LevelButtonStyle(level: level, compact: compact, small: small)
    }
}

extension ButtonStyle where Self == TextLinkButtonStyle {
    /// Stufe 5: Textlink.
    static var textLink: TextLinkButtonStyle { TextLinkButtonStyle() }
    static func textLink(_ font: Font) -> TextLinkButtonStyle { TextLinkButtonStyle(font: font) }
}

extension ButtonStyle where Self == DestructiveButtonStyle {
    /// Stufe 6: Löschen, Verlassen, Entfernen – immer mit Rückfrage.
    static var destructive: DestructiveButtonStyle { DestructiveButtonStyle() }
    /// Stufe 6 als Textzeile (Formular, Liste).
    static var destructiveText: DestructiveButtonStyle { DestructiveButtonStyle(filled: false) }
}

extension ButtonStyle where Self == SymbolButtonStyle {
    /// Stufe 7: nur ein Symbol.
    static var symbol: SymbolButtonStyle { SymbolButtonStyle() }
    static func symbol(size: CGFloat = 44, outlined: Bool = true) -> SymbolButtonStyle { SymbolButtonStyle(size: size, outlined: outlined) }
}

/// Der Weg in die Einstellungen von ThisDog (Standort, Mitteilungen, Kalender) – wenn etwas abgelehnt wurde,
/// kann die App selbst nicht mehr fragen.
@MainActor
enum AppSettings {
    static func open() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

extension View {
    /// Editor mit Eingaben: Wegwischen ist gesperrt, solange etwas geändert wurde; „Abbrechen“ fragt dann nach
    /// (`confirmDiscard` auf `true` setzen, statt direkt zu schließen). Tippt man währenddessen eine Mitteilung an,
    /// fragt der Editor „Erst sichern?“ (`Drafts`): `save` ist die normale Sichern-Aktion des Editors mit allen
    /// Prüfungen und schließt ihn; `false`, wenn nichts gesichert wurde (der Editor zeigt den Fehler wie sonst).
    func discardGuard(hasChanges: Bool, confirm: Binding<Bool>, wording: DraftWording = .save,
                      save: @escaping () async -> Bool, discard: @escaping () -> Void) -> some View {
        modifier(DraftGuard(hasChanges: hasChanges, confirm: confirm, wording: wording, save: save, discard: discard))
    }
}

/// Startargumente für Vorführungen und Bildschirmfotos – nur in der Entwicklerfassung, im Release immer `false`.
enum DebugArgs {
    static func has(_ arg: String) -> Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains(arg)
        #else
        false
        #endif
    }
}

/// Deutsche Texte, die von einer Zahl oder einem Namen abhängen.
enum Wording {
    /// „1 Tag“, „3 Tage“ – `one`/`many` ohne Zahl.
    static func count(_ n: Int, _ one: String, _ many: String) -> String {
        n == 1 ? "1 \(one)" : "\(n) \(many)"
    }

    /// Genitiv eines Namens: „Stellas“, „Max’“, „Luz’“.
    static func genitive(_ name: String) -> String {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard let last = n.lowercased().last else { return n }
        return "sßxz".contains(last) || n.lowercased().hasSuffix("ce") ? n + "’" : n + "s"
    }
}
