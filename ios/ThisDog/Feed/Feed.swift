import SwiftUI

/// Ein Eintrag im Feed „Neues“.
struct FeedItem: Identifiable {
    enum Kind {
        case report(Report)
        case walk(Walk)
        case care(Care)
        case event(DogEvent)
        case take(EventTake, DogEvent)
        case comment(EventComment, DogEvent)
        case note(HealthNote)
    }

    let id: String
    /// Der Hund, bei dem der Eintrag liegt – bei Runden mit mehreren Hunden der erste. Dort liegen auch Reaktionen und
    /// Kommentare.
    let dog: DogStore
    /// Bei Runden: alle Hunde, die dabei waren.
    var dogs: [DogStore] = []
    /// Wer ihn eingetragen hat; `nil`: ich (oder ohne Rudel).
    let by: Int?
    let date: Date
    /// Zuletzt geändert, in ms – für „neu seit dem letzten Blick“.
    let u: Double
    let kind: Kind

    /// Worauf man reagieren und was man kommentieren kann.
    var ref: FeedRef? {
        switch kind {
        case .report(let r): FeedRef(.report, r.id)
        case .walk(let w): FeedRef(.walk, w.id)
        case .care(let c): FeedRef(.care, c.id)
        default: nil
        }
    }

    /// Große Karte (Bericht, Runde) oder kompakte Zeile.
    var isCard: Bool {
        switch kind { case .report, .walk: true; default: false }
    }
}

/// Baut den Feed aus allen Hunden. Reine Ableitung aus dem, was ohnehin abgeglichen wird – der Feed hat keine eigenen
/// Daten außer Reaktionen und Kommentaren.
@MainActor
enum Feed {
    /// So weit reicht der Feed zurück.
    static let days = 30

    /// Alle Einträge, das Neueste zuerst. `only`: nur dieser Hund.
    static func items(dogs: Dogs, account: Account, only: DogStore? = nil, now: Date = Date()) -> [FeedItem] {
        let since = now.addingTimeInterval(-Double(days) * 86400)
        let sinceMs = since.timeIntervalSince1970 * 1000
        var out: [FeedItem] = []
        var seenWalks = Set<String>()
        for s in dogs.stores where only == nil || only === s {
            func by(_ item: some SyncedItem) -> Int? {
                guard let id = s.changer(of: item), id != account.me else { return nil }
                return id
            }
            for r in s.reports where r.date >= since && r.date <= now.addingTimeInterval(300) {
                out.append(FeedItem(id: "r|\(s.id)|\(r.id)", dog: s, by: by(r), date: r.date, u: r.u, kind: .report(r)))
            }
            for w in s.walks where w.startDate >= since && seenWalks.insert(w.id).inserted {
                let with = only == nil ? dogs.dogs(of: w) : [s]
                let home = with.first ?? s
                out.append(FeedItem(id: "w|\(w.id)", dog: home, dogs: with, by: home.changer(of: w).flatMap { $0 == account.me ? nil : $0 },
                                    date: w.startDate, u: w.u, kind: .walk(w)))
            }
            for c in s.cares where c.atDate >= since && c.atDate <= now.addingTimeInterval(300) {
                out.append(FeedItem(id: "c|\(s.id)|\(c.id)", dog: s, by: by(c), date: c.atDate, u: c.u, kind: .care(c)))
            }
            for e in s.events where e.u >= sinceMs {
                out.append(FeedItem(id: "e|\(s.id)|\(e.id)", dog: s, by: by(e), date: Date(timeIntervalSince1970: e.u / 1000), u: e.u, kind: .event(e)))
            }
            for t in s.takes where t.u >= sinceMs {
                guard let ev = s.event(id: t.eventID) else { continue }
                out.append(FeedItem(id: "t|\(s.id)|\(t.id)", dog: s, by: by(t), date: Date(timeIntervalSince1970: t.u / 1000), u: t.u, kind: .take(t, ev)))
            }
            for c in s.comments where c.atDate >= since {
                guard let ev = s.event(id: c.eventID) else { continue }
                out.append(FeedItem(id: "k|\(s.id)|\(c.id)", dog: s, by: by(c), date: c.atDate, u: c.u, kind: .comment(c, ev)))
            }
            // Das Tagebuch sehen Hundesitter:innen mit „nur das Nötige“ nicht – der Server liefert es ihnen gar nicht erst.
            for n in s.notes where n.u >= sinceMs {
                out.append(FeedItem(id: "n|\(s.id)|\(n.id)", dog: s, by: by(n), date: noteDate(n), u: n.u, kind: .note(n)))
            }
        }
        return out.sorted { $0.date > $1.date }
    }

    /// Nach Tagen, das Neueste zuerst.
    static func grouped(_ items: [FeedItem]) -> [(day: Day, items: [FeedItem])] {
        var order: [Day] = []
        var byDay: [Day: [FeedItem]] = [:]
        for i in items {
            let d = Day(date: i.date)
            if byDay[d] == nil { order.append(d) }
            byDay[d, default: []].append(i)
        }
        return order.map { ($0, byDay[$0] ?? []) }
    }

    /// Wie viel andere seit `since` eingetragen, kommentiert oder mit einer Reaktion versehen haben – der Punkt am Tab.
    static func unseen(dogs: Dogs, account: Account, since: Date) -> Int {
        guard account.hasOthers() else { return 0 }
        let ms = since.timeIntervalSince1970 * 1000
        var n = items(dogs: dogs, account: account).filter { $0.by != nil && $0.u > ms }.count
        for s in dogs.stores {
            n += s.replies.filter { r in r.u > ms && s.changer(of: r).map { $0 != account.me } == true }.count
            n += s.reactions.filter { r in r.u > ms && r.who != account.me && s.changer(of: r).map { $0 != account.me } == true }.count
        }
        return n
    }

    /// Wann ein Tagebucheintrag war: Tag und Uhrzeit, sonst der Stand.
    static func noteDate(_ n: HealthNote) -> Date {
        guard let day = Day(iso: n.d) else { return Date(timeIntervalSince1970: n.u / 1000) }
        let parts = n.time.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2 else {
            // Ohne Uhrzeit: wenn heute eingetragen, dann jetzt, sonst Mittag – so steht er nicht um Mitternacht ganz unten.
            let changed = Date(timeIntervalSince1970: n.u / 1000)
            return Day(date: changed) == day ? changed : Calendar.gregorianLocal.date(bySettingHour: 12, minute: 0, second: 0, of: day.date) ?? day.date
        }
        return Calendar.gregorianLocal.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: day.date) ?? day.date
    }
}

extension Account {
    /// Name und Bild für den Feed: andere mit ihrem Namen, ich als „Du“.
    func feedPerson(_ id: Int?, in s: DogStore) -> (name: String, image: UIImage?, isMe: Bool) {
        if let id, id != me {
            return (name(of: id, in: s) ?? String(localized: "Ehemaliges Mitglied"), s.avatarImage(Avatar.member(id)), false)
        }
        let image = me.flatMap { s.avatarImage(Avatar.member($0)) }
        return (String(localized: "Du"), image, true)
    }
}
