import SwiftUI
import UIKit

/// Ein Foto, das auf seinen Ausschnitt wartet.
struct CropRequest: Identifiable {
    let id = UUID()
    let image: UIImage
}

/// Das Zuschneiden-Blatt nach der Fotoauswahl: ein quadratischer Rahmen, darin der Kreis, wie das Bild in der App
/// erscheint. Mit zwei Fingern zoomen, mit einem verschieben. Ohne dieses Blatt nahm die App die Bildmitte – bei einem
/// Foto im Hochformat oft Bauch statt Kopf, und das Einladungsbild zeigt genau diesen Ausschnitt groß.
struct AvatarCropper: View {
    let image: UIImage
    var title: String = String(localized: "Ausschnitt")
    let done: (CGRect) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var zoom: CGFloat = 1
    @State private var offset: CGSize = .zero
    /// Die Gesten liefern Änderungen seit ihrem Beginn; verrechnet wird Schritt für Schritt, damit Zoomen und
    /// Verschieben mit zwei Fingern gleichzeitig gehen, ohne sich gegenseitig zu überschreiben.
    @State private var startZoom: CGFloat = 1
    @State private var lastTranslation: CGSize = .zero
    @State private var frameSide: CGFloat = 300

    var body: some View {
        NavigationStack {
            GeometryReader { g in
                let side = min(g.size.width - 40, g.size.height - 120, 460)
                let math = AvatarCropMath(image: image.size, frame: side)
                let s = math.baseScale * zoom
                VStack(spacing: 20) {
                    Spacer(minLength: 0)
                    ZStack {
                        Image(uiImage: image)
                            .resizable()
                            .frame(width: image.size.width * s, height: image.size.height * s)
                            .offset(offset)
                            .frame(width: side, height: side)
                        mask(side: side)
                    }
                    .frame(width: g.size.width, height: side + 2 * min(60, (g.size.height - side) / 4))
                    .clipped()
                    .contentShape(Rectangle())
                    .gesture(drag(math).simultaneously(with: pinch(math)))
                    .accessibilityElement()
                    .accessibilityLabel("Foto im Rahmen")
                    .accessibilityHint("Mit zwei Fingern zoomen, mit einem verschieben")
                    .accessibilityAdjustableAction { direction in
                        withAnimation(.snappy) {
                            zoom = math.clampedZoom(zoom * (direction == .increment ? 1.25 : 0.8))
                            startZoom = zoom
                            offset = math.clampedOffset(offset, zoom: zoom)
                        }
                    }
                    Text("Mit zwei Fingern zoomen, mit einem verschieben. Im Kreis steht, was alle in der App sehen.")
                        .font(.subheadline).foregroundStyle(.white.opacity(0.75))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 340)
                        .padding(.horizontal, 24)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onAppear { frameSide = side }
                .onChange(of: side) { _, new in
                    // Drehen oder Fenstergröße: Zoom bleibt, die Verschiebung zieht mit dem Rahmen mit.
                    let k = new / max(frameSide, 1)
                    frameSide = new
                    offset = AvatarCropMath(image: image.size, frame: new).clampedOffset(CGSize(width: offset.width * k, height: offset.height * k), zoom: zoom)
                }
            }
            .background(Color.black.ignoresSafeArea())
            .glassBar(title) {
                BarTextItem(title: String(localized: "Abbrechen"), cancel: true) { dismiss() }
                BarTextItem(title: String(localized: "Übernehmen"), icon: "haken") {
                    done(AvatarCropMath(image: image.size, frame: frameSide).crop(zoom: zoom, offset: offset))
                    dismiss()
                }
            }
            // Der Titel steht auf Schwarz – in beiden Modi hell.
            .environment(\.colorScheme, .dark)
        }
    }

    /// Außerhalb des Quadrats stark abgedunkelt, im Quadrat außerhalb des Kreises leicht – so sieht man beides:
    /// das Quadrat (Einladungsbild) und den Kreis (überall sonst).
    private func mask(side: CGFloat) -> some View {
        ZStack {
            Rectangle().fill(.black.opacity(0.6))
                .reverseMask { Rectangle().frame(width: side, height: side) }
            Rectangle().fill(.black.opacity(0.28))
                .frame(width: side, height: side)
                .reverseMask { Circle().frame(width: side, height: side) }
            Rectangle().strokeBorder(.white.opacity(0.55), lineWidth: 1).frame(width: side, height: side)
            Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1.5).frame(width: side, height: side)
        }
        .allowsHitTesting(false)
    }

    private func drag(_ math: AvatarCropMath) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                let dx = v.translation.width - lastTranslation.width, dy = v.translation.height - lastTranslation.height
                lastTranslation = v.translation
                offset = math.clampedOffset(CGSize(width: offset.width + dx, height: offset.height + dy), zoom: zoom)
            }
            .onEnded { _ in lastTranslation = .zero }
    }

    private func pinch(_ math: AvatarCropMath) -> some Gesture {
        MagnifyGesture()
            .onChanged { v in
                let z = math.clampedZoom(startZoom * v.magnification)
                // Um die Mitte des Rahmens zoomen: Die Verschiebung wächst mit.
                let k = z / max(zoom, 0.01)
                zoom = z
                offset = math.clampedOffset(CGSize(width: offset.width * k, height: offset.height * k), zoom: z)
            }
            .onEnded { _ in startZoom = zoom }
    }
}

private extension View {
    /// Schneidet `shape` aus der Ansicht heraus.
    func reverseMask<M: View>(@ViewBuilder _ shape: () -> M) -> some View {
        mask {
            Rectangle().overlay { shape().blendMode(.destinationOut) }.compositingGroup()
        }
    }
}

extension View {
    /// Zeigt das Zuschneiden-Blatt für ein gewähltes Foto; `done` bekommt Foto und Ausschnitt.
    func avatarCropper(_ request: Binding<CropRequest?>, done: @escaping (UIImage, CGRect) -> Void) -> some View {
        fullScreenCover(item: request) { r in
            AvatarCropper(image: r.image) { done(r.image, $0) }
        }
    }
}
