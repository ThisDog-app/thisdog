import SwiftUI
import WatchKit

// „Neues“ auf der Watch: die letzten Berichte und Runden lesen, mit einem Herz reagieren, mit Diktat, einer schnellen
// Antwort oder einem Sticker kommentieren. Alles geht über das iPhone, die Watch zeigt es gleich an.

struct FeedListView: View {
    @Environment(WatchModel.self) private var model

    var body: some View {
        List(model.feed) { p in
            NavigationLink { PostView(id: p.id) } label: { PostRow(post: p) }
                .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
        }
        .navigationTitle("Neues")
    }
}

private struct PostRow: View {
    let post: WatchLink.Post

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let data = post.photo, let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(maxWidth: .infinity).frame(height: 84)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            PostMeta(post: post)
            PostBody(post: post, lines: 3)
            if !post.reactions.isEmpty || post.replyCount > 0 {
                HStack(spacing: 6) {
                    ForEach(post.reactions.prefix(3), id: \.emoji) { t in
                        Text(t.count > 1 ? "\(t.emoji) \(t.count)" : t.emoji)
                    }
                    if post.replyCount > 0 {
                        Label("\(post.replyCount)", systemImage: "bubble.left.fill").foregroundStyle(.secondary)
                    }
                }
                .font(.caption2.weight(.semibold)).monospacedDigit()
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// „Stella · Anna · vor 30 Min.“
private struct PostMeta: View {
    let post: WatchLink.Post

    var body: some View {
        let when = post.date.formatted(.relative(presentation: .named, unitsStyle: .abbreviated).locale(AppLocale.current))
        Text([post.dogName, post.by, when].filter { !$0.isEmpty }.joined(separator: " · "))
            .font(.caption2).foregroundStyle(.secondary).lineLimit(2)
    }
}

/// Text des Berichts, bei Runden Strecke und Dauer.
private struct PostBody: View {
    let post: WatchLink.Post
    var lines: Int?

    var body: some View {
        if let meters = post.meters {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "figure.walk").foregroundStyle(Mandarine.color)
                Text("\(WalkText.km(meters)) km").font(.system(.title3, design: .rounded, weight: .semibold)).monospacedDigit()
                if let s = post.seconds { Text(WalkText.clock(s)).font(.footnote).foregroundStyle(.secondary).monospacedDigit() }
            }
        } else if !post.text.isEmpty {
            Text(post.text).font(.body).lineLimit(lines)
        }
    }
}

/// Ein Eintrag mit Reaktionen und Kommentaren an der Leine.
struct PostView: View {
    @Environment(WatchModel.self) private var model
    let id: String
    @State private var picks = false

    var body: some View {
        if let p = model.feed.first(where: { $0.id == id }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let data = p.photo, let image = UIImage(data: data) {
                        Image(uiImage: image).resizable().scaledToFill()
                            .frame(maxWidth: .infinity).frame(height: 130)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    PostMeta(post: p)
                    PostBody(post: p)
                    reactions(p)
                    if !p.replies.isEmpty { RepliesLeash(post: p) }
                    TextFieldLink(prompt: Text("Schreib etwas Nettes …")) {
                        Label("Kommentieren", systemImage: "mic.fill")
                    } onSubmit: { model.reply(p, text: $0) }
                    .buttonStyle(WatchButtonStyle(level: .accent, small: true))
                    Button { picks = true } label: { Label("Schnell antworten", systemImage: "face.smiling") }
                        .buttonStyle(WatchButtonStyle(level: .secondary, small: true))
                }
            }
            .defaultScrollAnchor(Self.startsAtBottom ? .bottom : .top)
            .navigationTitle(p.meters != nil ? String(localized: "Runde") : String(localized: "Bericht"))
            .sheet(isPresented: $picks) { QuickReplySheet(post: p) }
        } else {
            Text("Dieser Eintrag ist nicht mehr da.").foregroundStyle(.secondary)
        }
    }

    #if DEBUG
    private static let startsAtBottom = ProcessInfo.processInfo.arguments.contains("-unten")
    #else
    private static let startsAtBottom = false
    #endif

    /// Herz als schneller Tipp, die anderen Emojis daneben – je Person eine Reaktion.
    private func reactions(_ p: WatchLink.Post) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(WatchLink.reactionChoices, id: \.self) { e in
                    let count = p.reactions.first { $0.emoji == e }?.count ?? 0
                    Button { model.react(p, e) } label: {
                        HStack(spacing: 3) {
                            Text(e).font(.system(size: 18))
                            if count > 0 { Text("\(count)").font(.caption2.weight(.semibold)).monospacedDigit() }
                        }
                        .padding(.horizontal, 9).frame(height: 34)
                        .background(p.mine == e ? Mandarine.color.opacity(0.35) : Color.white.opacity(0.1), in: Capsule())
                        .overlay { if p.mine == e { Capsule().strokeBorder(Mandarine.color, lineWidth: 1.5) } }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(p.mine == e ? String(localized: "\(e), deine Reaktion") : e)
                }
            }
        }
    }
}

/// Die letzten Kommentare, an einer Leine aufgereiht wie in der App.
private struct RepliesLeash: View {
    let post: WatchLink.Post

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if post.replyCount > post.replies.count {
                Text("\(post.replyCount - post.replies.count) frühere auf dem iPhone").font(.caption2).foregroundStyle(.secondary)
                    .padding(.leading, 20).padding(.bottom, 6)
            }
            ForEach(Array(post.replies.enumerated()), id: \.element.id) { i, r in
                HStack(alignment: .top, spacing: 8) {
                    // Ein Glied der Leine: Punkt am Kommentar, Strich bis zum nächsten.
                    VStack(spacing: 0) {
                        Circle().fill(Mandarine.color).frame(width: 8, height: 8).padding(.top, 5)
                        if i < post.replies.count - 1 {
                            Rectangle().fill(Mandarine.color.opacity(0.6)).frame(width: 2).frame(maxHeight: .infinity)
                        }
                    }
                    .frame(width: 12)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.name).font(.caption2.weight(.semibold)).foregroundStyle(r.mine ? Mandarine.color : .secondary)
                        if !r.text.isEmpty { Text(r.text).font(.footnote) }
                        if !r.sticker.isEmpty { StickerMark(sticker: r.sticker, size: 30) }
                    }
                    .padding(.bottom, 8)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Sticker wie in der App: ein Icon im Stil des Logos oder ein Emoji.
struct StickerMark: View {
    let sticker: String
    var size: CGFloat = 30

    var body: some View {
        if sticker.hasPrefix("icon:") {
            Image("icon-" + sticker.dropFirst(5)).resizable().renderingMode(.template).scaledToFit()
                .foregroundStyle(Mandarine.color).frame(width: size, height: size)
        } else {
            Text(sticker).font(.system(size: size * 0.9))
        }
    }
}

/// Ohne Tippen antworten: ein paar kurze Sätze und die Sticker.
private struct QuickReplySheet: View {
    @Environment(WatchModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let post: WatchLink.Post

    private var phrases: [String] {
        [String(localized: "Danke!"), String(localized: "Wie schön!"), String(localized: "Guter Hund!"),
         String(localized: "Super gemacht!"), String(localized: "Bin gleich da.")]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                    ForEach(WatchLink.stickers, id: \.self) { s in
                        Button { send(sticker: s) } label: {
                            StickerMark(sticker: s, size: 26).frame(maxWidth: .infinity, minHeight: 40)
                                .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                ForEach(phrases, id: \.self) { t in
                    Button(t) { send(text: t) }
                        .buttonStyle(WatchButtonStyle(level: .secondary, small: true))
                }
            }
        }
        .navigationTitle("Antworten")
    }

    private func send(text: String = "", sticker: String = "") {
        model.reply(post, text: text, sticker: sticker)
        dismiss()
    }
}
