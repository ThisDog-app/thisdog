import Foundation

/// Wohin das Antippen einer Mitteilung führt – aus dem Rudel (Server) wie von diesem Gerät (Erinnerungen, Gaben,
/// Freund:innen in der Nähe). Android benutzt dieselben Schlüssel und Arten (`Ziel.kt`), damit Mitteilungen über
/// Firebase später nur andocken müssen.
///
/// Nutzdaten: `kind` sagt, worum es geht, `pack` das Rudel (also den Hund), `ref` den Datensatz (z. B. den Termin),
/// `hund` den Hund auf diesem Gerät (`DogStore.id`), `tag` das Vorkommen („JJJJ-MM-TT“). Fehlt `kind` (ältere
/// Server), entscheidet der Text der Mitteilung wie früher.
struct NoticeTarget: Equatable, Sendable {
    /// Was im Bereich gleich aufgeht.
    enum Show: Equatable, Hashable, Sendable {
        /// Ein Termin; `day`: das Vorkommen einer Serie, sonst das nächste.
        case event(id: String, day: Day?)
        /// Der Reiter „Gesundheit“ beim Hund (Impfungen, Tagebuch, Fälligkeiten).
        case health
        /// Die Berichte der Hundesitter:innen.
        case reports
        /// Der Notfallpass (entlaufen, Pass aufgerufen).
        case emergency
        /// Die Hundefreund:innen bei Gassi.
        case friends
        /// Der Feed „Neues“. `focus`: der Eintrag, zu dem er springt („report/<id>“, „walk/<id>“, „care/<id>“,
        /// „event/<id>“); `thread`: gleich seine Kommentare öffnen (jemand hat kommentiert).
        case feed(focus: String?, thread: Bool)
    }

    var tab: AppTab
    var show: Show? = nil
    /// Das Rudel, zu dem die Mitteilung gehört – daraus wird der Hund gewählt.
    var pack: Int? = nil
    /// Der Hund auf diesem Gerät (`DogStore.id`), bei Mitteilungen dieses Geräts.
    var dog: String? = nil

    /// Die Schlüssel in den Nutzdaten, auf iOS und Android gleich.
    enum Key {
        static let kind = "kind", pack = "pack", ref = "ref", dog = "hund", day = "tag"
        /// Der Eintrag im Feed und was geschehen ist (Code des Servers, siehe `lib-push.php`).
        static let item = "item", say = "say"
    }

    /// Die Arten. Aus dem Rudel: wie die Einstellungen der Mitteilungen (`NOTIFY_KINDS` auf dem Server), genauer
    /// beim Notfall. Von diesem Gerät: Termin, Fälligkeit, Gabe, Geburtstag, Freund:in in der Nähe.
    enum Kind {
        static let events = "termine", diary = "tagebuch", health = "gesundheit", report = "bericht", everyday = "alltag"
        static let emergency = "notfall", lost = "entlaufen", pass = "notfallpass"
        static let due = "faellig", dose = "gabe", birthday = "geburtstag", friend = "freund"
    }

    /// Das Ziel aus den Nutzdaten einer Mitteilung; `nil`, wenn Antippen nur die App öffnet.
    static func from(_ info: [AnyHashable: Any], body: String) -> NoticeTarget? {
        let pack = (info[Key.pack] as? NSNumber)?.intValue ?? (info[Key.pack] as? String).flatMap(Int.init)
        let dog = (info[Key.dog] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let ref = (info[Key.ref] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let day = (info[Key.day] as? String).flatMap(Day.init(iso:))
        let item = (info[Key.item] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let say = info[Key.say] as? String
        if let kind = info[Key.kind] as? String, let t = from(kind: kind, ref: ref, day: day, item: item, say: say) {
            return NoticeTarget(tab: t.tab, show: t.show, pack: pack, dog: dog)
        }
        // Mitteilungen dieses Geräts aus älteren Fassungen (bis Build 22 geplant) und ältere Server.
        if info["friendNearby"] != nil { return NoticeTarget(tab: .gassi, show: .friends) }
        if info[Reminders.doseKeys.dog] != nil { return NoticeTarget(tab: .heute, dog: dog) }
        if info[Reminders.dueKey] != nil { return NoticeTarget(tab: .hund, show: .health, dog: dog) }
        guard let t = fromText(body) else { return nil }
        return NoticeTarget(tab: t.tab, show: t.show, pack: pack)
    }

    /// Bereich und Ansicht zu einer Art; unbekannte Arten (neuere Server) → `nil`, dann zählt der Text.
    /// Was aus dem Rudel kommt, landet im Feed „Neues“ – dort steht es mit allem anderen, auch wenn jemand Mitteilungen
    /// ausgeschaltet hat. Erinnerungen dieses Geräts (Termin, Fälligkeit, Gabe) führen wie bisher direkt hin.
    static func from(kind: String, ref: String?, day: Day?, item: String? = nil, say: String? = nil) -> (tab: AppTab, show: Show?)? {
        let thread = say?.hasPrefix("reply_") == true
        switch kind {
        case Kind.events where day != nil: return (.kalender, ref.map { .event(id: $0, day: day) })
        case Kind.events: return (.neues, .feed(focus: ref.map { "event/\($0)" }, thread: false))
        case Kind.diary, Kind.health: return (.neues, .feed(focus: nil, thread: false))
        case Kind.due: return (.hund, .health)
        case Kind.report: return (.neues, .feed(focus: item ?? ref.map { "report/\($0)" }, thread: thread))
        case Kind.everyday: return (.neues, .feed(focus: item, thread: thread))
        case Kind.dose: return (.heute, nil)
        case Kind.emergency, Kind.lost, Kind.pass: return (.hund, .emergency)
        case Kind.birthday: return (.hund, nil)
        case Kind.friend: return (.gassi, .friends)
        default: return nil
        }
    }

    /// Wohin das Antippen führt, wenn die Mitteilung es nur im Text sagt (Server vor den Nutzdaten mit `kind`).
    static func fromText(_ body: String) -> (tab: AppTab, show: Show?)? {
        let t = body.lowercased()
        if t.contains("termin") { return (.neues, .feed(focus: nil, thread: false)) }
        if t.contains("bericht") { return (.neues, .feed(focus: nil, thread: false)) }
        if ["gefüttert", "medikament gegeben", "runde", "unterwegs", "übergabe", "reagiert", "kommentiert"].contains(where: t.contains) { return (.neues, .feed(focus: nil, thread: false)) }
        if ["notfallpass", "entlaufen", "vermisst"].contains(where: t.contains) { return (.hund, .emergency) }
        if ["tagebuch", "gesundheit", "impfung", "entwurmung", "gewicht", "läufigkeit", "dokument"].contains(where: t.contains) { return (.neues, .feed(focus: nil, thread: false)) }
        return nil
    }

    /// Nur der Bereich – für Stellen, die keine Ansicht öffnen.
    static func tab(for body: String) -> AppTab? { fromText(body)?.tab }
}
