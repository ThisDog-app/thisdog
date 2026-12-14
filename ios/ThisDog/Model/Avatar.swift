import SwiftUI
import UIKit

/// Ein Bild für den Hund oder ein Rudelmitglied. Läuft durch den Abgleich wie alles andere:
/// `dog` für den Hund, `member-<Konto>` für jede Person – so hat jedes Gerät im Rudel dieselben Bilder.
struct Avatar: SyncedItem, Hashable {
    static let kind = "avatar"
    static let dog = "dog"
    static func member(_ account: Int) -> String { "member-\(account)" }

    let id: String
    /// JPEG, Base64 – quadratisch und klein, damit es in einen Datensatz passt.
    var jpeg: String
    var u: Double = 0

    /// Höchstens so viele Zeichen Base64 – der Server nimmt 110 000 je Datensatz, mit Luft für den Rest.
    static let maxLength = 60_000
    /// Kantenlängen, größte zuerst: Das Einladungsbild zeigt das Bild mit 400 px, 512 bleibt dort scharf. Passt es nicht
    /// unter `maxLength` (sehr unruhige Bilder), sinkt erst die Qualität, dann die Größe. 240 nur als letzter Ausweg –
    /// lieber ein kleines Bild als gar keins.
    static let sides: [CGFloat] = [512, 400, 320, 240]
    static let qualities: [CGFloat] = [0.72, 0.6, 0.45, 0.3]

    /// Ohne gewählten Ausschnitt: das Quadrat aus der Bildmitte (Vorführung, ältere Wege).
    static func prepare(_ data: Data) -> String? {
        guard let image = PickedPhoto.image(data, maxPixel: 1200) else { return nil }
        return prepare(image, crop: centerSquare(image.size))
    }

    /// Genau der gewählte Ausschnitt `crop` (in Pixeln des Bildes, quadratisch) als JPEG in Base64.
    static func prepare(_ image: UIImage, crop: CGRect) -> String? {
        let crop = crop.intersection(CGRect(origin: .zero, size: image.size))
        guard !crop.isNull, crop.width > 0, crop.height > 0 else { return nil }
        for side in sides {
            let square = render(image, crop: crop, side: side)
            for q in qualities {
                if let s = square.jpegData(compressionQuality: q)?.base64EncodedString(), s.count <= maxLength { return s }
            }
        }
        return nil
    }

    static func centerSquare(_ size: CGSize) -> CGRect {
        let side = min(size.width, size.height)
        return CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side)
    }

    /// Der Ausschnitt auf `side` × `side` Pixel.
    static func render(_ image: UIImage, crop: CGRect, side: CGFloat) -> UIImage {
        let scale = side / crop.width
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: .photo).image { _ in
            image.draw(in: CGRect(x: -crop.minX * scale, y: -crop.minY * scale,
                                  width: image.size.width * scale, height: image.size.height * scale))
        }
    }
}

/// Die Rechnung hinter dem Zuschneiden: Ein Foto liegt in einem quadratischen Rahmen der Kante `frame` (Punkte),
/// gezoomt um `zoom` und verschoben um `offset` (Mitte des Fotos gegenüber der Mitte des Rahmens). Kleinster Zoom: Das
/// Foto füllt den Rahmen gerade; größter: viermal so nah. Ein eigener Typ, damit sich prüfen lässt, dass genau das im
/// Datensatz landet, was im Rahmen zu sehen war.
struct AvatarCropMath: Equatable {
    static let maxZoom: CGFloat = 4

    let image: CGSize
    let frame: CGFloat

    /// Punkte je Pixel bei Zoom 1: die kürzere Seite füllt den Rahmen.
    var baseScale: CGFloat { frame / max(1, min(image.width, image.height)) }

    func clampedZoom(_ zoom: CGFloat) -> CGFloat { zoom.clamped(to: 1...Self.maxZoom) }

    /// Verschieben nur so weit, dass das Foto den Rahmen immer ganz füllt – kein leerer Rand im Bild.
    func clampedOffset(_ offset: CGSize, zoom: CGFloat) -> CGSize {
        let s = baseScale * clampedZoom(zoom)
        let mx = max(0, (image.width * s - frame) / 2), my = max(0, (image.height * s - frame) / 2)
        return CGSize(width: offset.width.clamped(to: -mx...mx), height: offset.height.clamped(to: -my...my))
    }

    /// Der sichtbare Ausschnitt in Pixeln des Fotos.
    func crop(zoom: CGFloat, offset: CGSize) -> CGRect {
        let z = clampedZoom(zoom), o = clampedOffset(offset, zoom: z)
        let s = baseScale * z
        let side = frame / s
        let x = (image.width * s - frame) / 2 - o.width
        let y = (image.height * s - frame) / 2 - o.height
        return CGRect(x: x / s, y: y / s, width: side, height: side)
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self { min(max(self, range.lowerBound), range.upperBound) }
}
