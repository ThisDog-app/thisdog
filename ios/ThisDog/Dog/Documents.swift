import PhotosUI
import SwiftUI

/// Dokumente des Hundes als Fotos: Impfpass, Versicherung, Befunde, Verträge. Liegen verschlüsselt im Rudel –
/// wer in der Tierarztpraxis steht, hat den Impfpass dabei, auch ohne ihn eingesteckt zu haben.
struct DocumentsScreen: View {
    @Environment(DogStore.self) private var store
    @Environment(Dogs.self) private var dogs
    @Environment(\.dismiss) private var dismiss
    @State private var pickingLibrary = false
    @State private var takesPhoto = false
    @State private var photoItem: PhotosPickerItem?
    @State private var draft: DogDocument?
    @State private var shown: DogDocument?
    @State private var failed = false
    /// Löschen aus dem Kontextmenü – erst nach Rückfrage, es verschwindet für das ganze Rudel.
    @State private var deleting: DogDocument?

    var body: some View {
        let list = store.documents.sorted { ($0.d, $0.u) > ($1.d, $1.u) }
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Dokumente").font(.display(34)).foregroundStyle(Palette.ink)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { addButtons }
                        VStack(spacing: 10) { addButtons }
                    }
                    if failed { Text("Dieses Bild ließ sich nicht verwenden.").font(.subheadline).foregroundStyle(Palette.danger) }
                    if list.isEmpty {
                        Text("Impfpass, Versicherung, Befunde: einmal fotografiert, hat sie jeder im Rudel dabei, wenn es darauf ankommt.")
                            .font(.subheadline).foregroundStyle(Palette.ink2)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 16) {
                            ForEach(list) { d in
                                Button { shown = d } label: { tile(d) }
                                    .buttonStyle(.plain)
                                    .contextMenu {
                                        Button("Bearbeiten", menuIcon: "stift") { draft = d }
                                        Button("Löschen", menuIcon: "muell", role: .destructive) { deleting = d }
                                    }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20).padding(.vertical, 16)
            }
            .background(Palette.paper)
            .glassBar(String(localized: "Dokumente")) {
                BarTextItem(title: String(localized: "Fertig")) { dismiss() }
            }
            .photosPicker(isPresented: $pickingLibrary, selection: $photoItem, matching: .images, preferredItemEncoding: .compatible)
            .fullScreenCover(isPresented: $takesPhoto) {
                CameraPicker { use($0) }.ignoresSafeArea()
            }
            .onChange(of: photoItem) {
                Task {
                    guard let photoItem else { return }
                    if let img = await PickedPhoto.image(photoItem, maxPixel: DogDocument.maxSide) { use(img) } else { failed = true }
                    self.photoItem = nil
                }
            }
            .sheet(item: $draft) { DocumentEditor(document: $0) }
            .fullScreenCover(item: $shown) { d in
                ImageViewer(image: store.image(of: d), title: d.displayTitle,
                            onDelete: { store.deleteDocument(id: d.id) },
                            onEdit: {
                                shown = nil
                                // Erst wenn der Bildbetrachter zu ist, kann das Blatt zum Bearbeiten kommen.
                                Task { try? await Task.sleep(for: .milliseconds(450)); draft = d }
                            })
            }
            .confirmationDialog("Dokument löschen?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible, presenting: deleting) { d in
                Button("Löschen", role: .destructive) { store.deleteDocument(id: d.id) }
            } message: { _ in
                Text("Es verschwindet für alle im Rudel.")
            }
        }
        .tint(Palette.accentText)
    }

    @ViewBuilder
    private var addButtons: some View {
        Button { takesPhoto = true } label: { Label("Fotografieren", icon: "kamera") }
            .buttonStyle(.accent)
        Button { pickingLibrary = true } label: { Label("Mediathek", icon: "foto") }
            .buttonStyle(.secondary)
    }

    private func tile(_ d: DogDocument) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Group {
                if let img = store.image(of: d) {
                    Image(uiImage: img).resizable().scaledToFill()
                } else {
                    Palette.surface.overlay { LineIcon("kopieren", size: 28).foregroundStyle(Palette.ink3) }
                }
            }
            .frame(height: 130).frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Palette.line))
            Text(d.displayTitle).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.ink).lineLimit(1)
            Text([d.categoryLabel, Day(iso: d.d)?.shortText].compactMap { $0 }.joined(separator: " · "))
                .font(.caption).foregroundStyle(Palette.ink2).lineLimit(1)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func use(_ image: UIImage) {
        guard let jpeg = SyncImage.prepare(image, side: DogDocument.maxSide, maxLength: DogDocument.maxLength) else { failed = true; return }
        failed = false
        draft = DogDocument(title: "", category: "impfpass", jpeg: jpeg)
    }
}

/// Titel, Art und Datum eines Dokuments, bevor es gesichert wird.
struct DocumentEditor: View {
    @Environment(DogStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State var document: DogDocument
    @State private var date = Date()
    @State private var opened: DogDocument?
    @State private var openedDate: Day?
    @State private var confirmsDiscard = false

    /// Ein neues Dokument (das Foto ginge verloren) oder etwas geändert: Wegwischen ist gesperrt, „Abbrechen“ fragt nach.
    private var hasChanges: Bool { isNew || (opened.map { $0 != document } ?? false) || (openedDate.map { $0 != Day(date: date) } ?? false) }

    private var isNew: Bool { !store.documents.contains { $0.id == document.id } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let data = Data(base64Encoded: document.jpeg), let img = UIImage(data: data) {
                        Image(uiImage: img).resizable().scaledToFit().frame(maxHeight: 240)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .frame(maxWidth: .infinity)
                    }
                }
                Section {
                    TextField("Titel, z. B. Impfpass Seite 2", text: $document.title)
                    Picker("Art", selection: $document.category) {
                        ForEach(DogDocument.categories, id: \.0) { Text($0.1).tag($0.0) }
                    }
                    DatePicker("Datum", selection: $date, displayedComponents: .date)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.paper)
            .glassBar(isNew ? String(localized: "Neues Dokument") : String(localized: "Dokument")) {
                BarTextItem(title: String(localized: "Abbrechen"), cancel: true) { if hasChanges { confirmsDiscard = true } else { dismiss() } }
                BarTextItem(title: String(localized: "Sichern")) { save() }
            }
            .onAppear {
                guard opened == nil else { return }
                if let day = Day(iso: document.d) { date = day.date }
                opened = document
                openedDate = Day(date: date)
            }
        }
        .tint(Palette.accentText)
        .discardGuard(hasChanges: hasChanges, confirm: $confirmsDiscard, save: { save(); return true }) { dismiss() }
    }

    private func save() {
        var d = document
        d.title = d.title.trimmingCharacters(in: .whitespacesAndNewlines)
        d.d = Day(date: date).iso
        store.save(d)
        dismiss()
    }
}
