import Foundation
import Testing
import UIKit
@testable import ThisDog

/// Hundebild mit gewähltem Ausschnitt (ALLTAG2.md, Abschnitt 1): Die Rechnung des Zuschneiden-Blatts, das Ergebnis und
/// die Größenstufen unter der Grenze eines Datensatzes.
@Suite("Bildausschnitt")
@MainActor
struct AvatarCropTests {
    /// Vier Farbfelder (oben links rot, oben rechts grün, unten links blau, unten rechts gelb) – so lässt sich am
    /// Ergebnis ablesen, welcher Teil des Fotos darin gelandet ist.
    private func quadrants(_ w: CGFloat, _ h: CGFloat) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: .photo).image { c in
            for (rect, color) in [(CGRect(x: 0, y: 0, width: w / 2, height: h / 2), UIColor.red),
                                  (CGRect(x: w / 2, y: 0, width: w / 2, height: h / 2), UIColor.green),
                                  (CGRect(x: 0, y: h / 2, width: w / 2, height: h / 2), UIColor.blue),
                                  (CGRect(x: w / 2, y: h / 2, width: w / 2, height: h / 2), UIColor.yellow)] {
                color.setFill(); c.fill(rect)
            }
        }
    }

    private func noisy(_ w: Int, _ h: Int) -> UIImage {
        var g = SystemRandomNumberGenerator()
        return UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: .photo).image { ctx in
            for x in stride(from: 0, to: w, by: 4) {
                for y in stride(from: 0, to: h, by: 4) {
                    UIColor(red: .random(in: 0...1, using: &g), green: .random(in: 0...1, using: &g), blue: .random(in: 0...1, using: &g), alpha: 1).setFill()
                    ctx.fill(CGRect(x: x, y: y, width: 4, height: 4))
                }
            }
        }
    }

    private func decode(_ base64: String) throws -> UIImage {
        let data = try #require(Data(base64Encoded: base64))
        return try #require(UIImage(data: data))
    }

    /// Farbe eines Pixels als (r, g, b) 0…255.
    private func pixel(_ image: UIImage, _ x: Int, _ y: Int) throws -> (Int, Int, Int) {
        let cg = try #require(image.cgImage)
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = try #require(CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(cg, in: CGRect(x: -x, y: -(cg.height - 1 - y), width: cg.width, height: cg.height))
        return (Int(px[0]), Int(px[1]), Int(px[2]))
    }

    @Test("Rechnung: Zoom 1 zeigt die Mitte über die kürzere Seite, Verschieben bleibt im Foto")
    func math() {
        let m = AvatarCropMath(image: CGSize(width: 1600, height: 1200), frame: 300)
        #expect(m.crop(zoom: 1, offset: .zero) == CGRect(x: 200, y: 0, width: 1200, height: 1200))
        // Ganz nach rechts geschoben: der linke Rand des Fotos, nicht weiter.
        #expect(m.crop(zoom: 1, offset: CGSize(width: 1000, height: 50)) == CGRect(x: 0, y: 0, width: 1200, height: 1200))
        // Doppelt so nah, nach links oben verschoben (das Foto rückt nach rechts unten → Ausschnitt links oben).
        let c = m.crop(zoom: 2, offset: CGSize(width: 300, height: 150))
        #expect(c == CGRect(x: 0, y: 0, width: 600, height: 600))
        // Zoom bleibt zwischen 1 und 4.
        #expect(m.crop(zoom: 9, offset: .zero).width == 300)
        #expect(m.crop(zoom: 0.2, offset: .zero).width == 1200)
    }

    @Test("Ergebnis: quadratisch, genau der gewählte Ausschnitt")
    func exactCrop() throws {
        let photo = quadrants(1600, 1200)
        let m = AvatarCropMath(image: photo.size, frame: 300)
        // Oben rechts (grün), doppelt so nah: Foto nach links unten verschieben.
        let crop = m.crop(zoom: 2.5, offset: CGSize(width: -10_000, height: 10_000))
        #expect(crop.minX + crop.width == 1600 && crop.minY == 0 && crop.width == crop.height)
        let jpeg = try #require(Avatar.prepare(photo, crop: crop))
        let image = try decode(jpeg)
        #expect(image.size.width == image.size.height && image.size.width == 512)
        for (x, y) in [(10, 10), (500, 10), (10, 500), (500, 500), (256, 256)] {
            let (r, g, b) = try pixel(image, x, y)
            #expect(g > 200 && r < 60 && b < 60, "Pixel \(x),\(y) sollte grün sein: \(r) \(g) \(b)")
        }
        // Mitte über die Grenze: links rot, rechts grün, unten blau/gelb.
        let middleJPEG = try #require(Avatar.prepare(photo, crop: CGRect(x: 600, y: 400, width: 400, height: 400)))
        let middle = try decode(middleJPEG)
        #expect(try pixel(middle, 20, 20).0 > 200)                  // rot
        #expect(try pixel(middle, 490, 20).1 > 200)                 // grün
        #expect(try pixel(middle, 20, 490).2 > 200)                 // blau
        let yellow = try pixel(middle, 490, 490)
        #expect(yellow.0 > 200 && yellow.1 > 200 && yellow.2 < 60)  // gelb
    }

    @Test("Größenstufen: 512 px, wenn es passt; sonst kleiner – immer unter der Grenze eines Datensatzes")
    func sizes() throws {
        #expect(Avatar.sides.prefix(3) == [512, 400, 320])
        let calm = quadrants(1200, 900)
        let a = try #require(Avatar.prepare(calm, crop: Avatar.centerSquare(calm.size)))
        #expect(a.count <= Avatar.maxLength)
        #expect(try decode(a).size.width == 512)
        // Sehr unruhig: Erst sinkt die Qualität, dann die Größe – es passt trotzdem.
        let noise = noisy(1200, 1200)
        let b = try #require(Avatar.prepare(noise, crop: CGRect(x: 0, y: 0, width: 1200, height: 1200)))
        #expect(b.count <= Avatar.maxLength)
        let side = try decode(b).size.width
        #expect(Avatar.sides.contains(side) && side < 512)
        // Der Datensatz bleibt unter dem, was der Server nimmt.
        #expect(try JSONEncoder().encode(Avatar(id: Avatar.dog, jpeg: b)).count < 80_000)
    }

    @Test("Ohne Ausschnitt (ältere Wege): die Bildmitte, quadratisch")
    func centerFallback() throws {
        let data = try #require(quadrants(800, 400).jpegData(compressionQuality: 0.9))
        let jpeg = try #require(Avatar.prepare(data))
        let image = try decode(jpeg)
        #expect(image.size.width == image.size.height)
        // Mitte eines Querformats: links rot/blau, rechts grün/gelb – genau halbe-halbe.
        #expect(try pixel(image, 10, 10).0 > 200)
        #expect(try pixel(image, Int(image.size.width) - 10, 10).1 > 200)
    }
}
