import Testing
import UIKit
@testable import ThisDog

/// Das persönliche Bild beim Teilen einer Einladung (TEILEN.md): Genitiv im Satz, Größe, und ohne Foto die Kachel.
@MainActor
@Suite("Einladungsbild")
struct InviteCardTests {
    @Test("Genitiv: Stellas, aber Max’ und Fritz’; ohne Namen „unser Rudel“")
    func genitive() {
        #expect(InviteCard.genitive("Stella") == "Stellas")
        #expect(InviteCard.genitive("Max") == "Max’")
        #expect(InviteCard.genitive("Fritz") == "Fritz’")
        #expect(InviteCard.genitive("Strauß") == "Strauß’")
        #expect(InviteCard.genitive("Felix") == "Felix’")
        #expect(InviteCard.headline(.rudel, name: "Stella") == "Komm in Stellas Rudel.")
        #expect(InviteCard.headline(.rudel, name: "Max") == "Komm in Max’ Rudel.")
        #expect(InviteCard.headline(.rudel, name: " ") == "Komm in unser Rudel.")
        #expect(InviteCard.headline(.freund, name: "") == "Unsere Hunde als Freunde?")
        #expect(InviteCard.headline(.freund, name: "Stella") == "Stella möchte mit deinem Hund befreundet sein.")
    }

    @Test("1200 × 630 Pixel, nicht leer – mit Foto und ohne (Kachel)")
    func renders() throws {
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 320, height: 320)).image { c in
            UIColor.brown.setFill(); c.fill(CGRect(x: 0, y: 0, width: 320, height: 320))
        }
        for (kind, picture) in [(InviteCard.Kind.rudel, Optional(photo)), (.freund, nil), (.rudel, nil)] {
            let image = try #require(InviteCard.render(kind, name: "Stella", photo: picture))
            let cg = try #require(image.cgImage)
            #expect(cg.width == 1200 && cg.height == 630)
            #expect(Self.darkShare(cg) > 0.02)
        }
    }

    @Test("Ein langer Name macht die Überschrift kleiner, statt sie abzuschneiden")
    func longNameShrinks() {
        let short = InviteCard.headingSize(InviteCard.headline(.rudel, name: "Stella"), maxHeight: 300)
        let long = InviteCard.headingSize(InviteCard.headline(.rudel, name: "Bella-Marie von Wolkenstein"), maxHeight: 300)
        #expect(short == 84)
        #expect(long < short)
    }

    /// Anteil deutlich nicht-weißer Pixel – ein leeres (weißes) Bild hätte 0.
    private static func darkShare(_ cg: CGImage) -> Double {
        let w = cg.width, h = cg.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var dark = 0
        for i in stride(from: 0, to: px.count, by: 4) where Int(px[i]) + Int(px[i + 1]) + Int(px[i + 2]) < 600 { dark += 1 }
        return Double(dark) / Double(w * h)
    }
}
