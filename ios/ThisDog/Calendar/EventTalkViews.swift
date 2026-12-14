import SwiftUI

/// Was ein Vorkommen im Kalender über die Abstimmung zeigt: wer es übernimmt und wie viele Kommentare es hat.
struct EntryTalk {
    struct Taker {
        let name: String
        let image: UIImage?
        let isMe: Bool
    }

    var taker: Taker?
    var comments = 0

    /// „übernimmt Andreas“ bzw. „übernimmst du“ – für die Meta-Zeile.
    var takeLine: String? { taker.map { EventTalk.takeLine(name: $0.name, isMe: $0.isMe) } }
}

extension Account {
    /// Übernahme und Kommentare zu einem Eintrag des Kalenders – nur für gespeicherte Termine.
    func talk(of entry: CalendarEntry, in dogs: Dogs) -> EntryTalk? {
        guard let (s, ev) = dogs.event(of: entry) else { return nil }
        var out = EntryTalk(comments: s.comments(of: ev, on: entry.occurrenceDay).count)
        if let t = s.take(of: ev.id, on: entry.occurrenceDay) {
            if t.who == me {
                // Der eigene Name fürs Bild (Anfangsbuchstabe), gesagt wird „übernimmst du“.
                let mine = pack(of: s)?.members.first { $0.id == me }?.name ?? String(localized: "Du")
                out.taker = .init(name: mine, image: s.avatarImage(Avatar.member(t.who)), isMe: true)
            } else if let name = name(of: t.who, in: s) {
                out.taker = .init(name: name, image: s.avatarImage(Avatar.member(t.who)), isMe: false)
            }
        }
        return out.taker == nil && out.comments == 0 ? nil : out
    }
}

/// Die kleine Sprechblase mit der Zahl der Kommentare.
struct CommentBadge: View {
    let count: Int

    var body: some View {
        HStack(spacing: 2) {
            LineIcon("sprechblase", size: 15)
            Text("\(count)").font(.caption.weight(.semibold)).monospacedDigit()
        }
        .foregroundStyle(Palette.ink3)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(count == 1 ? String(localized: "1 Kommentar") : String(localized: "\(count) Kommentare"))
    }
}

/// Im Editor eines bestehenden Termins: „Wer übernimmt?“ und die Kommentare zum angetippten Vorkommen.
/// Beides wirkt sofort und nicht erst mit „Sichern“ – es sind eigene Datensätze, der Termin bleibt unberührt.
struct EventTalkSections: View {
    @Environment(DogStore.self) private var store
    @Environment(Account.self) private var account
    let event: DogEvent
    let day: Day
    /// Der angefangene Kommentar liegt beim Editor: Er fragt nach, bevor er verloren ginge.
    @Binding var draft: String
    @FocusState private var writing: Bool

    private var members: [Member] { account.pack(of: store)?.members ?? [] }

    var body: some View {
        // Ohne andere im Rudel gibt es niemanden, der übernehmen könnte.
        if members.count > 1, let me = account.me {
            Section {
                Picker("Wer übernimmt?", selection: takeBinding) {
                    Text("Niemand").tag(Int?.none)
                    Text("Ich").tag(Int?.some(me))
                    ForEach(members.filter { $0.id != me }) { m in
                        Text(m.name).tag(Int?.some(m.id))
                    }
                    // Wer das Rudel verlassen hat, steht noch im Datensatz; ohne Eintrag bliebe das Menü leer.
                    if let who = takeBinding.wrappedValue, !members.contains(where: { $0.id == who }) {
                        Text("Ehemaliges Mitglied").tag(Int?.some(who))
                    }
                }
                .pickerStyle(.menu)
            } footer: {
                if event.rule != nil { Text("Gilt nur für \(EventTalk.occurrence(day)).") }
            }
        }
        Section {
            ForEach(store.comments(of: event, on: day)) { c in
                row(c)
            }
            HStack(alignment: .bottom, spacing: 10) {
                TextField("Kommentar schreiben", text: $draft, axis: .vertical)
                    .lineLimit(1...5)
                    .focused($writing)
                    .accessibilityIdentifier("kommentar")
                    .onChange(of: draft) { _, new in
                        if new.count > EventComment.maxLength { draft = String(new.prefix(EventComment.maxLength)) }
                    }
                Button(action: send) {
                    LineIcon("senden", size: 18)
                        .foregroundStyle(Palette.onAccent)
                        .frame(width: 34, height: 34)
                        .background(Palette.accent, in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .opacity(canSend ? 1 : 0.4)
                .accessibilityLabel(String(localized: "Senden"))
            }
        } header: {
            Text("Kommentare")
        } footer: {
            // „Abbrechen“ nimmt beides nicht zurück – das soll man vorher wissen.
            Text(members.count > 1 ? String(localized: "Kommentare und „Wer übernimmt?“ gelten sofort für alle im Rudel, auch ohne „Sichern“.")
                                   : String(localized: "Kommentare gelten sofort, auch ohne „Sichern“."))
        }
    }

    private var canSend: Bool { EventTalk.isPending(draft) }

    private var takeBinding: Binding<Int?> {
        Binding(get: { store.take(of: event.id, on: day)?.who },
                set: { store.setTake(of: event.id, on: day, who: $0) })
    }

    private func send() {
        guard canSend else { return }
        withAnimation(.snappy) { _ = store.addComment(to: event, on: day, text: draft) }
        draft = ""
    }

    /// Autor ist, wer zuletzt geschrieben hat; was kein anderer geändert hat, ist von mir.
    private func isMine(_ c: EventComment) -> Bool {
        let by = store.changer(of: c)
        return by == nil || by == account.me
    }

    private func row(_ c: EventComment) -> some View {
        let mine = isMine(c)
        let by = store.changer(of: c) ?? account.me
        let name = mine ? String(localized: "Du") : (account.name(of: by, in: store) ?? String(localized: "Jemand"))
        return HStack(alignment: .top, spacing: 10) {
            // Im Bild der eigene Anfangsbuchstabe, nicht das „D“ von „Du“.
            // Ohne Rudel gibt es keinen Mitgliedsnamen – dann der Name aus dem Profil.
            let initial = account.pack(of: store)?.members.first { $0.id == by }?.name
                ?? (mine && !store.profile.ownerName.isEmpty ? store.profile.ownerName : name)
            AvatarView(image: by.flatMap { store.avatarImage(Avatar.member($0)) }, name: initial, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(name).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.ink)
                    Text(EventTalk.when(c.atDate)).font(.footnote).foregroundStyle(Palette.ink3)
                }
                Text(c.text).font(.body).foregroundStyle(Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .swipeActions {
            if mine {
                Button("Löschen", role: .destructive) { store.deleteComment(id: c.id) }
            }
        }
        .contextMenu {
            Button("Kopieren", menuIcon: "kopieren") { UIPasteboard.general.string = c.text }
            if mine {
                Button("Kommentar löschen", menuIcon: "muell", role: .destructive) { store.deleteComment(id: c.id) }
            }
        }
    }
}
