import LinkPresentation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Das persönliche Bild zu einer Einladung (Rudel, Hundefreunde), 1200 × 630 wie die Vorschaubilder der Website
/// (website/src/og-einladung.html). Messenger holen die Vorschau eines Links sonst selbst vom Server – der kennt den Hund
/// nicht (Ende-zu-Ende-verschlüsselt) und zeigt nur das allgemeine Bild. Deshalb entsteht dieses Bild hier auf dem Gerät
/// und geht beim Teilen mit; zum ThisDog-Server gelangt davon nichts.
struct InviteCard: View {
    enum Kind { case rudel, freund }

    let kind: Kind
    /// Name des Hundes; leer, wenn er (noch) keinen hat – dann die allgemeinen Sätze der Website.
    let name: String
    let photo: UIImage?

    static let size = CGSize(width: 1200, height: 630)

    // Maße und Farben wie in og-einladung.html, damit Website und App dieselbe Einladung zeigen.
    private static let ink = Color(UIColor(rgb: 0x241E2B))
    private static let ink2 = Color(UIColor(rgb: 0x6B6478))
    private static let orange = Color(UIColor(rgb: 0xEE6A24))
    private static let left: CGFloat = 72
    private static let headingTop: CGFloat = 170
    private static let headingWidth: CGFloat = 620
    private static let subtitleWidth: CGFloat = 540
    private static let gap: CGFloat = 24
    /// Bis hierhin darf der Text reichen: Darunter beginnt die Leine (Punkt bei y = 500), mit etwas Luft.
    private static let textBottom: CGFloat = 464

    // MARK: Texte

    /// Genitiv eines Namens: „Stellas“, aber „Max’“, „Fritz’“ – Namen auf s, ß, x, z (auch tz) bekommen nur den Apostroph.
    /// Leer bleibt leer: Dann heißt es „unser Rudel“.
    static func genitive(_ name: String) -> String {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = n.lowercased().last else { return "" }
        return "sßxz".contains(last) ? n + "’" : n + "s"
    }

    static func headline(_ kind: Kind, name: String) -> String {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .rudel:
            return n.isEmpty ? String(localized: "Komm in unser Rudel.") : String(localized: "Komm in \(genitive(n)) Rudel.")
        case .freund:
            return n.isEmpty ? String(localized: "Unsere Hunde als Freunde?") : String(localized: "\(n) möchte mit deinem Hund befreundet sein.")
        }
    }

    static func subtitle(_ kind: Kind) -> String {
        switch kind {
        case .rudel: String(localized: "Termine, Gassirunden und Gesundheit – gemeinsam in ThisDog.")
        case .freund: String(localized: "Befreundete Hunde sehen sich in ThisDog auf der Karte, solange beide Gassi gehen.")
        }
    }

    // MARK: Ansicht

    var body: some View {
        let title = Self.headline(kind, name: name), sub = Self.subtitle(kind)
        let subFont = BricolageFont.make(size: 28, weight: .regular, scaled: false, optical: true)
        let subHeight = Self.textHeight(sub, font: subFont, lineHeight: 28 * 1.4, width: Self.subtitleWidth)
        let size = Self.headingSize(title, maxHeight: Self.textBottom - Self.headingTop - Self.gap - subHeight)
        ZStack(alignment: .topLeading) {
            Color.white
            // Zuerst die Leine, damit sie unter Foto bzw. Kachel verschwindet.
            leash.stroke(Self.orange, style: StrokeStyle(lineWidth: 3, lineCap: .round))
            Circle().fill(Self.orange).frame(width: 14, height: 14).position(x: 76, y: 500)

            HStack(spacing: 14) {
                Image("StellaMark").resizable().scaledToFit().frame(width: 44, height: 44).foregroundStyle(Self.orange)
                Text(verbatim: "ThisDog").font(Font(BricolageFont.make(size: 32, weight: .medium, scaled: false, optical: true)))
            }
            .foregroundStyle(Self.ink)
            .offset(x: Self.left, y: 60)

            VStack(alignment: .leading, spacing: Self.gap) {
                Text(title)
                    .font(Font(BricolageFont.make(size: size, weight: .medium, scaled: false, optical: true)))
                    .tracking(-0.012 * size)
                    .lineHeight(.exact(points: size * 1.06))
                    .foregroundStyle(Self.ink)
                    .frame(width: Self.headingWidth, alignment: .leading)
                Text(sub)
                    .font(Font(subFont))
                    .lineHeight(.exact(points: 28 * 1.4))
                    .foregroundStyle(Self.ink2)
                    .frame(width: Self.subtitleWidth, alignment: .leading)
            }
            .fixedSize(horizontal: false, vertical: true)
            .offset(x: Self.left, y: Self.headingTop)

            picture
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .environment(\.colorScheme, .light)
    }

    /// Kante des Hundebilds. Es ist quadratisch, genau der Ausschnitt, den man beim Hochladen gewählt hat – früher stand
    /// es hochkant (348 × 464) und schnitt vom Quadrat links und rechts noch einmal ab.
    static let photoSide: CGFloat = 400
    /// Mitte des Bilds: rechts mit gut 50 px Rand auch nach dem Drehen; links bleibt Luft zur Überschrift (endet bei 692).
    static let photoCenter = CGPoint(x: 940, y: 315)

    /// Rechts der Hund: leicht schräg mit weichem Schatten. Ohne Foto die dunkle Kachel des App-Icons wie im
    /// allgemeinen Bild der Website.
    @ViewBuilder private var picture: some View {
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
        Group {
            if let photo {
                Image(uiImage: photo).resizable().scaledToFill()
                    .frame(width: Self.photoSide, height: Self.photoSide)
                    .clipShape(shape)
            } else {
                // QRMark: die fette Fassung – das feine Zeichen wirkte auf der dunklen Fläche zu zart.
                Image("QRMark").resizable().scaledToFit()
                    .foregroundStyle(Color(UIColor(rgb: 0xF8F0E4)))
                    .padding(45)
                    .frame(width: 300, height: 300)
                    .background(Color(UIColor(rgb: 0x1A1710)), in: shape)
            }
        }
        .shadow(color: Self.ink.opacity(0.20), radius: 18, y: 22)
        .rotationEffect(.degrees(-3))
        .position(photo == nil ? CGPoint(x: 956, y: 300) : Self.photoCenter)
    }

    /// Die Leine aus og-einladung.html; sie endet unter dem Foto bzw. der Kachel – beim Foto knapp innerhalb der
    /// linken unteren Ecke des Quadrats (740…1140 × 115…515), damit sie sichtbar darunter verschwindet.
    private var leash: Path {
        Path { p in
            p.move(to: CGPoint(x: 76, y: 500))
            p.addCurve(to: CGPoint(x: 330, y: 520), control1: CGPoint(x: 150, y: 610), control2: CGPoint(x: 250, y: 470))
            p.addCurve(to: CGPoint(x: 362, y: 596), control1: CGPoint(x: 372, y: 548), control2: CGPoint(x: 392, y: 590))
            p.addCurve(to: CGPoint(x: 392, y: 532), control1: CGPoint(x: 332, y: 600), control2: CGPoint(x: 338, y: 546))
            p.addCurve(to: photo == nil ? CGPoint(x: 840, y: 420) : CGPoint(x: 790, y: 480),
                       control1: CGPoint(x: 470, y: 512), control2: CGPoint(x: 640, y: 560))
        }
    }

    // MARK: Schriftgröße

    /// Die größte Schrift bis 84 (wie auf der Website), bei der die Überschrift in den Platz passt: höchstens drei Zeilen
    /// und kein Wort, das selbst schon breiter als die Spalte ist – SwiftUI bräche es sonst mitten im Wort um.
    /// Lange Namen („Bella-Marie von Wolkenstein“) werden so kleiner statt abgeschnitten.
    static func headingSize(_ text: String, maxHeight: CGFloat) -> CGFloat {
        for size in stride(from: CGFloat(84), through: 36, by: -2) {
            let font = BricolageFont.make(size: size, weight: .medium, scaled: false, optical: true)
            let kern = -0.012 * size
            let words = text.split(whereSeparator: \.isWhitespace)
            let widest = words.map { width(String($0), font: font, kern: kern) }.max() ?? 0
            let height = textHeight(text, font: font, lineHeight: size * 1.06, width: headingWidth, kern: kern)
            if widest <= headingWidth, height <= maxHeight, height <= size * 1.06 * 3 + 1 { return size }
        }
        return 36
    }

    private static func width(_ text: String, font: UIFont, kern: CGFloat) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font, .kern: kern]).width
    }

    /// Höhe des umbrochenen Textes bei fester Zeilenhöhe, wie ihn `.lineHeight(.exact)` setzt.
    static func textHeight(_ text: String, font: UIFont, lineHeight: CGFloat, width: CGFloat, kern: CGFloat = 0) -> CGFloat {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = lineHeight
        style.maximumLineHeight = lineHeight
        style.lineBreakMode = .byWordWrapping
        let box = (text as NSString).boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                                  options: [.usesLineFragmentOrigin],
                                                  attributes: [.font: font, .kern: kern, .paragraphStyle: style], context: nil)
        return (box.height / lineHeight).rounded() * lineHeight
    }

    // MARK: Bild

    /// Das Bild in genau 1200 × 630 Pixeln (Maßstab 1, die Ansicht ist schon so groß angelegt).
    @MainActor static func render(_ kind: Kind, name: String, photo: UIImage?) -> UIImage? {
        let renderer = ImageRenderer(content: InviteCard(kind: kind, name: name, photo: photo))
        renderer.proposedSize = ProposedViewSize(size)
        renderer.scale = 1
        renderer.isOpaque = true
        return renderer.uiImage
    }
}

/// Teilen einer Einladung mit persönlichem Bild. Zwei Quellen statt eines ShareLink: Der Link liefert die reiche
/// Vorschau (iMessage zeigt sie mit unserem Bild statt dem allgemeinen vom Server), das Bild geht zusätzlich an alle
/// Ziele, die selbst keine Vorschau bauen (WhatsApp & Co.). In Nachrichten und beim Kopieren bliebe es doppelt, dort fehlt es.
@MainActor enum InviteShare {
    static func present(_ url: URL, kind: InviteCard.Kind, name: String, photo: UIImage?, subject: String, message: String) {
        guard let top = topController() else { return }
        let image = InviteCard.render(kind, name: name, photo: photo)
        // Als JPEG im Temp-Ordner, damit Messenger ein gewöhnliches Foto bekommen; nach dem Teilen wird es gelöscht.
        let file = image.flatMap { image -> URL? in
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            let file = dir.appendingPathComponent(String(localized: "ThisDog-Einladung") + ".jpg")
            guard let data = image.jpegData(compressionQuality: 0.85),
                  (try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)) != nil,
                  (try? data.write(to: file)) != nil else { return nil }
            return file
        }
        var items: [Any] = [LinkSource(url: url, title: InviteCard.headline(kind, name: name), image: image,
                                       subject: subject, message: message)]
        if let image, let file { items.append(ImageSource(file: file, image: image)) }
        let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
        sheet.completionWithItemsHandler = { _, _, _, _ in
            if let file { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        }
        // iPad zeigt das Teilen als Popover; ohne Anker stürzt es ab.
        if let pop = sheet.popoverPresentationController {
            pop.sourceView = top.view
            pop.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 0, height: 0)
            pop.permittedArrowDirections = []
        }
        top.present(sheet, animated: true)
    }

    /// Der oberste sichtbare Bildschirm – die Einladung wird oft aus einem Sheet heraus geteilt.
    private static func topController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        var top = scene?.keyWindow?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }
}

/// Der Einladungslink. Nachrichten und Kopieren bekommen den reinen Link (Nachrichten baut daraus die Vorschau mit
/// `activityViewControllerLinkMetadata`), alle anderen den Text mit Link wie zuvor beim ShareLink.
private final class LinkSource: NSObject, UIActivityItemSource {
    let url: URL, title: String, image: UIImage?, subject: String, message: String

    init(url: URL, title: String, image: UIImage?, subject: String, message: String) {
        self.url = url; self.title = title; self.image = image; self.subject = subject; self.message = message
    }

    func activityViewControllerPlaceholderItem(_ controller: UIActivityViewController) -> Any { url }

    func activityViewController(_ controller: UIActivityViewController, itemForActivityType type: UIActivity.ActivityType?) -> Any? {
        switch type {
        case .message?, .copyToPasteboard?, .airDrop?: url
        default: "\(message)\n\(url.absoluteString)"
        }
    }

    func activityViewController(_ controller: UIActivityViewController, subjectForActivityType type: UIActivity.ActivityType?) -> String {
        subject
    }

    func activityViewControllerLinkMetadata(_ controller: UIActivityViewController) -> LPLinkMetadata? {
        let meta = LPLinkMetadata()
        meta.originalURL = url
        meta.url = url
        meta.title = title
        if let image { meta.imageProvider = NSItemProvider(object: image) }
        return meta
    }
}

/// Das Bild als JPEG-Datei für alle Ziele außer Nachrichten und Kopieren (dort steckt es schon in der Link-Vorschau).
private final class ImageSource: NSObject, UIActivityItemSource {
    let file: URL, image: UIImage

    init(file: URL, image: UIImage) { self.file = file; self.image = image }

    func activityViewControllerPlaceholderItem(_ controller: UIActivityViewController) -> Any { image }

    func activityViewController(_ controller: UIActivityViewController, itemForActivityType type: UIActivity.ActivityType?) -> Any? {
        switch type {
        case .message?, .copyToPasteboard?: nil
        default: file
        }
    }

    func activityViewController(_ controller: UIActivityViewController, dataTypeIdentifierForActivityType type: UIActivity.ActivityType?) -> String {
        UTType.jpeg.identifier
    }

    func activityViewController(_ controller: UIActivityViewController, thumbnailImageForActivityType type: UIActivity.ActivityType?,
                                suggestedSize size: CGSize) -> UIImage? {
        image
    }
}
