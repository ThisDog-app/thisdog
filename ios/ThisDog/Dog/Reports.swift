import PhotosUI
import SwiftUI

/// Berichte: kurze Nachrichten mit Foto ans Rudel, meist von Hundesitter:innen („Alles gut, hat gefressen“). Sie stehen im
/// Feed „Neues“ (`FeedScreen`), dort mit Reaktionen und Kommentaren.

/// Einen Bericht schreiben: Text, auf Wunsch ein Foto.
struct ReportEditor: View {
    @Environment(DogStore.self) private var store
    @Environment(Dogs.self) private var dogs
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var jpeg = ""
    @State private var photoItem: PhotosPickerItem?
    @State private var takesPhoto = false
    @State private var photoFailed = false
    @State private var preparing = false
    @FocusState private var focused: Bool
    @State private var confirmsDiscard = false

    /// So viel Text passt mit Foto in einen Bericht, den das Rudel noch annimmt.
    static let maxText = 4000

    private var canSend: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !jpeg.isEmpty }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Wie geht es \(dogs.name(of: store))?", text: $text, axis: .vertical)
                        .lineLimit(4...10)
                        .focused($focused)
                        .onChange(of: text) { _, t in if t.count > Self.maxText { text = String(t.prefix(Self.maxText)) } }
                } footer: {
                    if text.count > Self.maxText - 400 {
                        Text("Noch \(Self.maxText - text.count) Zeichen.")
                    }
                }
                Section {
                    if let data = Data(base64Encoded: jpeg), let img = UIImage(data: data) {
                        Image(uiImage: img).resizable().scaledToFit().frame(maxHeight: 260)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        Button("Foto entfernen", role: .destructive) { jpeg = "" }.foregroundStyle(Palette.danger)
                    } else if preparing {
                        ProgressView().frame(maxWidth: .infinity)
                    } else {
                        Button { takesPhoto = true } label: { Label("Foto aufnehmen", icon: "kamera") }
                        PhotosPicker(selection: $photoItem, matching: .images, preferredItemEncoding: .compatible) { Label("Aus der Mediathek", icon: "foto") }
                    }
                    if photoFailed { Text("Dieses Foto ließ sich nicht verwenden.").foregroundStyle(Palette.danger) }
                } header: { Text("Foto") } footer: {
                    Text("Alle im Rudel sehen den Bericht. Er wird verschlüsselt geteilt.")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.paper)
            .glassBar(String(localized: "Bericht")) {
                BarTextItem(title: String(localized: "Abbrechen"), cancel: true) { if canSend { confirmsDiscard = true } else { dismiss() } }
                BarTextItem(title: String(localized: "Schicken"), disabled: !canSend || preparing, icon: "senden") { send() }
            }
            .fullScreenCover(isPresented: $takesPhoto) {
                CameraPicker { use($0) }.ignoresSafeArea()
            }
            .onChange(of: photoItem) {
                Task {
                    guard let photoItem else { return }
                    preparing = true
                    let img = await PickedPhoto.image(photoItem, maxPixel: Report.maxSide)
                    preparing = false
                    if let img { use(img) } else { photoFailed = true }
                }
            }
            .onAppear { focused = true }
        }
        .tint(Palette.accentText)
        .discardGuard(hasChanges: canSend, confirm: $confirmsDiscard, wording: .report, save: {
            guard canSend, !preparing else { return false }
            send()
            return true
        }) { dismiss() }
    }

    private func use(_ image: UIImage) {
        if let s = SyncImage.prepare(image, side: Report.maxSide, maxLength: Report.maxLength) { jpeg = s; photoFailed = false } else { photoFailed = true }
    }

    private func send() {
        store.save(Report(text: text.trimmingCharacters(in: .whitespacesAndNewlines), jpeg: jpeg))
        dismiss()
    }
}

/// Ein Bild bildschirmfüllend: aufziehen zum Vergrößern, doppelt tippen zum Zurücksetzen, teilen.
struct ImageViewer: View {
    let image: UIImage?
    let title: String
    var onDelete: (() -> Void)? = nil
    /// Titel, Art und Datum ändern (Dokumente) – nicht nur über langes Drücken in der Übersicht.
    var onEdit: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    @State private var confirmsDelete = false
    /// Nach unten (oder oben) ziehen, solange nicht vergrößert: Das Bild folgt, der Hintergrund wird heller, weit genug
    /// gezogen schließt es – wie in Fotos.
    @State private var pull: CGFloat = 0

    var body: some View {
        ZStack {
            Color.black.opacity(1 - min(0.6, abs(pull) / 500)).ignoresSafeArea()
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
                    .scaleEffect(scale * (1 - min(0.15, abs(pull) / 2000)))
                    .offset(offset)
                    .offset(y: pull)
                    .gesture(MagnifyGesture()
                        .onChanged { scale = min(6, max(1, lastScale * $0.magnification)) }
                        .onEnded { _ in lastScale = scale; if scale == 1 { offset = .zero; lastOffset = .zero } })
                    .simultaneousGesture(DragGesture()
                        .onChanged { v in
                            guard scale > 1 else { pull = v.translation.height; return }
                            offset = CGSize(width: lastOffset.width + v.translation.width, height: lastOffset.height + v.translation.height)
                        }
                        .onEnded { v in
                            guard scale > 1 else {
                                if abs(v.translation.height) > 120 || abs(v.predictedEndTranslation.height) > 400 { dismiss() }
                                else { withAnimation(.spring(duration: 0.3, bounce: 0.2)) { pull = 0 } }
                                return
                            }
                            lastOffset = offset
                        })
                    .onTapGesture(count: 2) {
                        withAnimation(.snappy) {
                            if scale > 1 { scale = 1; offset = .zero } else { scale = 2.5 }
                            lastScale = scale; lastOffset = offset
                        }
                    }
                    .accessibilityLabel(title)
            }
        }
        // Beim Ziehen scheint durch, wovon das Bild kam.
        .presentationBackground(.clear)
        .overlay(alignment: .top) {
            HStack(spacing: 10) {
                Button { dismiss() } label: {
                    LineIcon("kreuz", size: 20).foregroundStyle(.white).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Schließen")
                Text(title).font(.headline).foregroundStyle(.white).lineLimit(1)
                Spacer()
                if let image {
                    ShareLink(item: Image(uiImage: image), preview: SharePreview(title, image: Image(uiImage: image))) {
                        LineIcon("teilen", size: 22).foregroundStyle(.white).frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Teilen")
                }
                if let onEdit {
                    Button(action: onEdit) {
                        LineIcon("stift", size: 22).foregroundStyle(.white).frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Bearbeiten")
                }
                if onDelete != nil {
                    Button { confirmsDelete = true } label: {
                        LineIcon("muell", size: 22).foregroundStyle(.white).frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Löschen")
                }
            }
            .padding(.horizontal, 8)
            .background(.black.opacity(0.35))
        }
        .confirmationDialog("Löschen?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Löschen", role: .destructive) { onDelete?(); dismiss() }
        }
        .preferredColorScheme(.dark)
    }
}
