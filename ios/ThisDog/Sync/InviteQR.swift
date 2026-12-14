import CoreImage.CIFilterBuiltins
import SwiftUI
import Vision
import VisionKit

/// Eine Einladung als QR-Code mit dem ThisDog-Zeichen in der Mitte (Rudel, Hundefreunde): Das andere Telefon scannt
/// ihn mit der Kamera (oder in ThisDog).
///
/// In der Mitte sitzt das Zeichen wie auf dem App-Icon – Creme auf dunklem Feld, mit schmalem weißem Rand: So hat es
/// dasselbe Gewicht wie die schwarzen Module; ein feiner Strich daneben wirkte verloren. Es verdeckt rund 7 % der Fläche. Der Code entsteht deshalb mit Fehlerkorrektur „Q“, die bis zu 25 % ersetzt –
/// genug Reserve auch für Spiegelungen oder einen schrägen Blick. Die Ecken mit den Suchmustern bleiben frei.
struct QRCodeView: View {
    let text: String
    var label = String(localized: "QR-Code der Einladung")

    /// Anteil der Kantenlänge, den das Feld mit dem Zeichen samt weißem Rand einnimmt.
    static let logoShare: CGFloat = 0.27

    var body: some View {
        if let image = Self.image(for: text) {
            Image(uiImage: image)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .overlay {
                    GeometryReader { g in
                        let side = g.size.width * Self.logoShare
                        let badge = side * 0.84
                        // QRMark: das Zeichen mit Kontur in derselben Farbe – fetter als StellaMark, das hier zu zart wirkte.
                        Image("QRMark")
                            .resizable()
                            .scaledToFit()
                            .foregroundStyle(Color(red: 0xF8 / 255, green: 0xF0 / 255, blue: 0xE4 / 255))
                            .padding(badge * 0.12)
                            .frame(width: badge, height: badge)
                            // Eckig wie die Quadrate in den Ecken des Codes.
                            .background(Color(red: 0x1A / 255, green: 0x17 / 255, blue: 0x10 / 255))
                            .frame(width: side, height: side)
                            .background(.white)
                            .position(x: g.size.width / 2, y: g.size.height / 2)
                    }
                }
                .padding(14)
                // Immer hell: Scanner lesen dunkle Punkte auf hellem Grund am zuverlässigsten.
                .background(.white, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .accessibilityLabel(label)
        }
    }

    static func image(for text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "Q"
        guard let output = filter.outputImage,
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// Kamera für den QR-Code einer Einladung. Erkennt nur Links von thisdog.app und gibt sie weiter.
struct InviteScannerSheet: View {
    let onLink: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var camera = ScannerHandle()
    @State private var hint: String?

    private var canScan: Bool { DataScannerViewController.isSupported && DataScannerViewController.isAvailable }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                if canScan {
                    DataScannerView(handle: camera, symbologies: [.qr]) { code in
                        guard let url = Self.inviteURL(code) else {
                            hint = String(localized: "Das ist kein Code von ThisDog.")
                            return
                        }
                        dismiss()
                        onLink(url)
                    }
                    .ignoresSafeArea()
                } else {
                    Text("Die Kamera ist hier nicht verfügbar. Öffne stattdessen den Einladungslink, den du bekommen hast.")
                        .font(.body).foregroundStyle(Palette.ink2)
                        .padding(24)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Palette.paper)
                }
                Text(hint ?? String(localized: "Halte die Kamera auf den QR-Code im Rudel des anderen Telefons."))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 18).padding(.vertical, 12)
                    .background(.black.opacity(0.55), in: Capsule())
                    .padding(24)
            }
            .navigationTitle("Einladung scannen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } } }
        }
    }

    /// Nur Einladungen ins Rudel oder unter Freunden – ein fremder QR-Code öffnet nichts.
    static func inviteURL(_ text: String) -> URL? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme == "https", url.host() == "thisdog.app" else { return nil }
        // Kurze Links (thisdog.app/rudel/#…) haben nur einen Pfadteil, alte zwei.
        let parts = url.pathComponents.filter { $0 != "/" }
        guard (1...2).contains(parts.count), ["rudel", "freund"].contains(parts[0]) else { return nil }
        return url
    }
}
