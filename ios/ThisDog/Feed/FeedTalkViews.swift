import SwiftUI

/// Unter einer Karte: Herz (Tipp), weitere Reaktionen (langes Drücken), die Reaktionen des Rudels und die Kommentare –
/// in der Karte die letzten beiden, im Thread alle.
struct FeedTalkBar: View {
    @Environment(Account.self) private var account
    let store: DogStore
    let ref: FeedRef
    var openThread: () -> Void
    var inThread = false
    @State private var picks = false

    var body: some View {
        let reactions = store.reactions(on: ref)
        let replies = store.replies(on: ref)
        let mine = account.me.flatMap { me in reactions.first { $0.who == me } }
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                // Ohne Konto gibt es kein „ich“, auf das eine Reaktion zählen könnte.
                if account.me != nil {
                    Button { react(mine?.emoji == Reaction.like || mine == nil ? Reaction.like : mine!.emoji) } label: {
                        Group {
                            if let mine { Text(mine.emoji).font(.system(size: 20)) } else { LineIcon("herz", size: 22) }
                        }
                        .foregroundStyle(Palette.ink2)
                        .frame(width: 44, height: 40)
                        .background(mine == nil ? Palette.paper : Palette.soft, in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(mine == nil ? String(localized: "Gefällt mir") : String(localized: "Reaktion zurücknehmen"))
                    .accessibilityHint("Gedrückt halten für weitere Reaktionen")
                    .simultaneousGesture(LongPressGesture(minimumDuration: 0.35).onEnded { _ in picks = true })
                    .popover(isPresented: $picks, attachmentAnchor: .point(.top), arrowEdge: .bottom) {
                        HStack(spacing: 4) {
                            ForEach(Reaction.choices, id: \.self) { e in
                                Button { react(e); picks = false } label: {
                                    Text(e).font(.system(size: 30)).frame(width: 46, height: 46)
                                        .background { if mine?.emoji == e { Circle().fill(Palette.soft) } }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(6)
                        .presentationCompactAdaptation(.popover)
                    }
                    .sensoryFeedback(.impact(weight: .light), trigger: mine?.emoji)
                }
                ReactionSummary(reactions: reactions, mine: mine?.emoji) { e in react(e) }
                Spacer(minLength: 4)
                if !inThread {
                    Button(action: openThread) {
                        HStack(spacing: 6) {
                            LineIcon("sprechblase", size: 20)
                            Text(replies.isEmpty ? String(localized: "Kommentieren") : "\(replies.count)")
                                .font(.subheadline.weight(.semibold)).monospacedDigit()
                        }
                        .foregroundStyle(Palette.ink2)
                        .padding(.horizontal, 12).frame(minHeight: 40)
                        .background(Palette.paper, in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(replies.isEmpty ? String(localized: "Kommentieren") : FeedText.replies(replies.count))
                }
            }
            if !inThread, !replies.isEmpty {
                Button(action: openThread) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(replies.suffix(2), id: \.id) { r in
                            let who = account.feedPerson(store.changer(of: r), in: store)
                            // Mittig ausgerichtet: Ein Sticker sitzt so auf Höhe des Namens statt über der Zeile.
                            HStack(alignment: r.text.isEmpty ? .center : .top, spacing: 8) {
                                AvatarView(image: who.image, name: who.name, size: 24)
                                if r.text.isEmpty {
                                    Text(who.name).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.ink)
                                    StickerView(sticker: r.sticker, size: 26)
                                } else {
                                    (Text(who.name).font(.subheadline.weight(.semibold)) + Text("  ") + Text(r.text).font(.subheadline))
                                        .foregroundStyle(Palette.ink).lineLimit(2)
                                        .padding(.top, 2)
                                }
                            }
                        }
                        if replies.count > 2 {
                            Text("Alle \(replies.count) Kommentare ansehen").font(.footnote.weight(.semibold)).foregroundStyle(Palette.accentText)
                                .padding(.leading, 32)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(Palette.paper, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func react(_ emoji: String) {
        guard let me = account.me else { return }
        withAnimation(.spring(duration: 0.3, bounce: 0.4)) { store.react(on: ref, who: me, emoji: emoji) }
    }
}

/// Die Reaktionen des Rudels: je Emoji eine Kapsel mit Zahl; die eigene ist hervorgehoben. Tippen setzt dasselbe Emoji
/// (oder nimmt die eigene zurück).
struct ReactionSummary: View {
    @Environment(Account.self) private var account
    let reactions: [Reaction]
    let mine: String?
    let tap: (String) -> Void

    var body: some View {
        let groups = Dictionary(grouping: reactions, by: \.emoji)
            .sorted { $0.value.count != $1.value.count ? $0.value.count > $1.value.count : $0.key < $1.key }
        HStack(spacing: 4) {
            ForEach(groups.prefix(4), id: \.key) { emoji, list in
                Button { tap(emoji) } label: {
                    HStack(spacing: 3) {
                        Text(emoji).font(.system(size: 15))
                        Text("\(list.count)").font(.footnote.weight(.semibold)).monospacedDigit().foregroundStyle(Palette.ink2)
                    }
                    .padding(.horizontal, 9).frame(minHeight: 30)
                    .background(emoji == mine ? Palette.soft : Palette.paper, in: Capsule())
                    .overlay { if emoji == mine { Capsule().strokeBorder(Palette.accent.opacity(0.5), lineWidth: 1) } }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .contentTransition(.numericText())
                .accessibilityLabel("\(emoji) \(list.count)")
                .accessibilityHint(names(list))
            }
        }
        .animation(.snappy, value: reactions.map(\.id))
    }

    private func names(_ list: [Reaction]) -> String {
        FeedText.reactors(list.map { $0.who == account.me ? String(localized: "du") : account.name(of: $0.who) ?? String(localized: "jemand") })
    }
}

/// Ein Sticker: ein Icon im Stil des Logos in einer weichen Fläche oder ein Emoji, groß. `peeled` gibt ihm den weißen
/// Rand und den Schatten eines echten Aufklebers.
struct StickerView: View {
    let sticker: String
    var size: CGFloat = 64
    var peeled = false

    var body: some View {
        if let icon = Sticker.icon(sticker) {
            ZStack {
                Circle().fill(Palette.soft)
                LineIcon(icon, size: size * 0.56).foregroundStyle(Palette.accent)
            }
            .frame(width: size, height: size)
            .overlay { if peeled { Circle().strokeBorder(Palette.surface, lineWidth: max(2, size * 0.05)) } }
            .shadow(color: .black.opacity(peeled ? 0.14 : 0), radius: size * 0.06, y: size * 0.03)
            .accessibilityLabel(icon)
        } else {
            Text(sticker).font(.system(size: size * 0.78)).frame(minWidth: size, minHeight: size)
                .shadow(color: peeled ? Palette.surface : .clear, radius: 0.8)
                .shadow(color: peeled ? Palette.surface : .clear, radius: 0.8)
                .shadow(color: .black.opacity(peeled ? 0.14 : 0), radius: size * 0.05, y: size * 0.03)
        }
    }
}

/// Die Kommentare zu einem Bericht, einer Runde oder einer Versorgung: der Eintrag oben, darunter das Gespräch an der
/// Leine – jede Stimme hängt mit ihrem Bild daran –, unten in einer schwebenden Kapsel das Eingabefeld mit Stickern.
struct FeedThreadSheet: View {
    @Environment(DogStore.self) private var store
    @Environment(Dogs.self) private var dogs
    @Environment(Account.self) private var account
    @Environment(\.dismiss) private var dismiss
    let target: FeedThreadTarget

    @State private var draft = ""
    @State private var stickers = false
    @State private var confirmsDiscard = false
    @State private var deleting: Reply?
    @FocusState private var writing: Bool

    var body: some View {
        let replies = store.replies(on: target.ref)
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        head
                        LeashClip()
                        ForEach(Array(replies.enumerated()), id: \.element.id) { i, r in
                            row(r, side: i.isMultiple(of: 2) ? 1 : -1).id(r.id)
                        }
                        LeashEnd(empty: replies.isEmpty)
                    }
                    .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 8)
                    .frame(maxWidth: 640)
                    .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
                // Kurze Gespräche oben, lange beginnen beim neuesten Kommentar.
                .defaultScrollAnchor(.top, for: .alignment)
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                .onChange(of: replies.count) { _, _ in
                    if let last = replies.last { withAnimation(.snappy) { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
            }
            .background(Palette.paper)
            .safeAreaInset(edge: .bottom, spacing: 0) { inputBar }
            .glassBar(replies.isEmpty ? String(localized: "Kommentare") : FeedText.replies(replies.count)) {
                BarTextItem(title: String(localized: "Fertig")) {
                    if EventTalk.isPending(draft) { confirmsDiscard = true } else { dismiss() }
                }
            }
            .confirmationDialog("Kommentar löschen?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
                Button("Löschen", role: .destructive) { if let r = deleting { withAnimation(.snappy) { store.deleteReply(id: r.id) } } }
            }
        }
        .tint(Palette.accentText)
        .discardGuard(hasChanges: EventTalk.isPending(draft), confirm: $confirmsDiscard, wording: .comment, save: {
            send()
            return true
        }) { dismiss() }
    }

    @ViewBuilder
    private var head: some View {
        let item = Feed.items(dogs: dogs, account: account, only: store).first { $0.ref == target.ref }
        if let item {
            switch item.kind {
            case .report(let r): FeedReportCard(item: item, report: r, openThread: {}, inThread: true)
            case .walk(let w): FeedWalkCard(item: item, walk: w, openThread: {}, inThread: true)
            default:
                VStack(alignment: .leading, spacing: 12) {
                    FeedRow(item: item) {}
                    FeedTalkBar(store: store, ref: target.ref, openThread: {}, inThread: true)
                        .padding(.horizontal, 14).padding(.bottom, 12)
                }
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            }
        } else {
            Text("Dieser Eintrag ist nicht mehr da.").foregroundStyle(Palette.ink2)
        }
    }

    /// Ein Kommentar an der Leine: links das Bild auf der Leine, rechts Name, Zeit und Sprechblase oder Sticker.
    private func row(_ r: Reply, side: CGFloat) -> some View {
        let who = account.feedPerson(store.changer(of: r), in: store)
        return HStack(alignment: .top, spacing: 10) {
            AvatarView(image: who.image, name: who.name, size: 34)
                .overlay(Circle().strokeBorder(Palette.paper, lineWidth: 3))
                .frame(width: LeashColumn.width)
                .padding(.top, LeashColumn.avatarTop)
            VStack(alignment: .leading, spacing: 5) {
                (Text(who.name).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.ink)
                 + Text("  ") + Text(EventTalk.when(r.atDate)).font(.caption).foregroundStyle(Palette.ink3))
                if !r.sticker.isEmpty {
                    StickerView(sticker: r.sticker, size: 84, peeled: true)
                        .rotationEffect(.degrees(side * -5))
                        .padding(.vertical, 4)
                }
                if !r.text.isEmpty {
                    Text(r.text).font(.body).foregroundStyle(Palette.ink)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(who.isMe ? Palette.soft : Palette.surface, in: Self.bubble)
                        .overlay { if !who.isMe { Self.bubble.strokeBorder(Palette.line, lineWidth: 1) } }
                }
            }
            .padding(.top, 14).padding(.bottom, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contextMenu {
                if !r.text.isEmpty { Button("Kopieren", menuIcon: "kopieren") { UIPasteboard.general.string = r.text } }
                if who.isMe { Button("Löschen", menuIcon: "muell", role: .destructive) { deleting = r } }
            }
        }
        .background(alignment: .leading) { LeashColumn(side: side) }
        .accessibilityElement(children: .combine)
        .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity))
    }

    /// Die Blase öffnet sich zum Bild hin: oben links eine kleine Ecke.
    private static let bubble = UnevenRoundedRectangle(topLeadingRadius: 6, bottomLeadingRadius: 20, bottomTrailingRadius: 20,
                                                       topTrailingRadius: 20, style: .continuous)

    private var inputBar: some View {
        VStack(spacing: 10) {
            if stickers {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 10) {
                    ForEach(Array(Sticker.all.enumerated()), id: \.element) { i, s in
                        Button { send(sticker: s) } label: {
                            StickerView(sticker: s, size: 58, peeled: true)
                                .rotationEffect(.degrees(Double((i * 7) % 11) - 5))
                                .frame(maxWidth: .infinity, minHeight: 66)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(StickerPress())
                        .accessibilityLabel(Sticker.icon(s) ?? s)
                    }
                }
                .padding(14)
                .glassEffect(.regular.tint(Palette.surface.opacity(0.6)), in: RoundedRectangle(cornerRadius: 30, style: .continuous))
                .transition(.move(edge: .bottom).combined(with: .opacity).combined(with: .scale(scale: 0.95, anchor: .bottom)))
            }
            HStack(alignment: .bottom, spacing: 6) {
                Button { withAnimation(.snappy) { stickers.toggle(); if stickers { writing = false } } } label: {
                    LineIcon(stickers ? "kreuz" : "hund", size: 22)
                        .foregroundStyle(stickers ? Palette.accentText : Palette.ink2)
                        .frame(width: 42, height: 42)
                        .background(stickers ? Palette.soft : Color.clear, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(stickers ? String(localized: "Sticker schließen") : String(localized: "Sticker"))
                TextField("Schreib etwas Nettes …", text: $draft, axis: .vertical)
                    .lineLimit(1...5)
                    .focused($writing)
                    .padding(.vertical, 11)
                    .onChange(of: draft) { _, t in if t.count > Reply.maxLength { draft = String(t.prefix(Reply.maxLength)) } }
                    .onChange(of: writing) { _, w in if w { withAnimation(.snappy) { stickers = false } } }
                Button { send() } label: {
                    LineIcon("senden", size: 20).foregroundStyle(EventTalk.isPending(draft) ? Palette.onAccent : Palette.ink3)
                        .frame(width: 42, height: 42)
                        .background(EventTalk.isPending(draft) ? Palette.accent : Palette.line, in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(!EventTalk.isPending(draft))
                .accessibilityLabel("Senden")
                .animation(.snappy, value: EventTalk.isPending(draft))
            }
            .padding(4)
            .glassEffect(.regular.tint(Palette.surface.opacity(0.7)).interactive(), in: RoundedRectangle(cornerRadius: 25, style: .continuous))
        }
        .padding(.horizontal, 12).padding(.bottom, 8).padding(.top, 4)
        .frame(maxWidth: 640)
        .sensoryFeedback(.success, trigger: store.replies(on: target.ref).count) { old, new in new > old }
    }

    private func send(sticker: String = "") {
        guard EventTalk.isPending(draft) || !sticker.isEmpty else { return }
        withAnimation(.spring(duration: 0.4, bounce: 0.3)) {
            store.save(Reply(on: target.ref, text: sticker.isEmpty ? draft : "", sticker: sticker))
            if sticker.isEmpty { draft = "" } else { stickers = false }
        }
    }
}

/// Die Leine hinter einem Kommentar: oben und unten genau in der Mitte der Spalte, dazwischen leicht durchhängend,
/// abwechselnd nach links und rechts – aneinandergereiht ergibt das eine lockere, durchgehende Leine.
private struct LeashColumn: View {
    static let width: CGFloat = 40
    static let avatarTop: CGFloat = 10
    var side: CGFloat

    var body: some View {
        GeometryReader { g in
            let x = Self.width / 2, h = g.size.height, a = Self.avatarTop + 17
            let points = [CGPoint(x: x, y: 0), CGPoint(x: x, y: a), CGPoint(x: x + side * 5, y: a + (h - a) * 0.55), CGPoint(x: x, y: h)]
            LeashStroke(points: points)
        }
        .frame(width: Self.width)
        .accessibilityHidden(true)
    }
}

/// Wie die Leine im Kalender: ein zarter Schein und darauf die Linie.
private struct LeashStroke: View {
    var points: [CGPoint]
    var cap: CGLineCap = .butt
    var body: some View {
        ZStack {
            // Stumpfe Enden: Aneinandergesetzte Stücke überlappen sonst und zeigen Knoten im Schein.
            LeashShape(points: points).stroke(Palette.accent.opacity(0.14), style: StrokeStyle(lineWidth: 9, lineCap: cap, lineJoin: .round))
            LeashShape(points: points).stroke(Palette.accent, style: StrokeStyle(lineWidth: 2.5, lineCap: cap, lineJoin: .round))
        }
    }
}

/// Der Anfang der Leine direkt unter dem Eintrag: ein kleiner Karabiner, an dem das Gespräch hängt.
private struct LeashClip: View {
    var body: some View {
        GeometryReader { _ in
            let x = LeashColumn.width / 2
            ZStack {
                Capsule().strokeBorder(Palette.accent, lineWidth: 2.5)
                    .frame(width: 10, height: 16)
                    .position(x: x, y: 12)
                LeashStroke(points: [CGPoint(x: x, y: 19), CGPoint(x: x, y: 24)])
            }
        }
        .frame(width: LeashColumn.width, height: 24)
        .accessibilityHidden(true)
    }
}

/// Das Ende der Leine: eine Schlinge zum Festhalten – ohne Kommentare mit einer Einladung daneben.
private struct LeashEnd: View {
    var empty: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            GeometryReader { _ in
                let x = LeashColumn.width / 2
                LeashStroke(points: [CGPoint(x: x, y: 0), CGPoint(x: x, y: 18)]
                            + LeashShape.loop(center: CGPoint(x: x, y: 34), along: CGVector(dx: 0, dy: 1), radius: 9, side: -1).dropFirst(),
                            cap: .round)
            }
            .frame(width: LeashColumn.width, height: empty ? 64 : 56)
            .accessibilityHidden(true)
            if empty {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Noch ganz still hier.").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.ink)
                    Text("Schreib was Nettes – oder schick einen Sticker.").font(.subheadline).foregroundStyle(Palette.ink2)
                }
                .padding(.top, 20)
            }
        }
    }
}

/// Sticker federn beim Drücken.
private struct StickerPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.86 : 1)
            .animation(.spring(duration: 0.25, bounce: 0.5), value: configuration.isPressed)
    }
}
