import Foundation

/// Was iPhone und Watch einander schicken (WatchConnectivity). Eine Runde zeichnet das Gerät auf, auf dem sie
/// begonnen wurde; steuern (Pause, Weiter, Abschließen, Abbrechen) lässt sie sich auf beiden.
enum WatchLink {
    enum Phase: String, Codable, Sendable { case idle, recording, paused }

    /// Stand des iPhones für die Watch.
    struct PhoneStatus: Codable, Sendable, Equatable {
        var dogName: String = ""
        var phase: Phase = .idle
        var meters: Double = 0
        var banked: Double = 0
        var runningSince: Date?
        /// Wann das iPhone diesen Stand geschickt hat, und seit wann die Runde dort läuft. Fehlen bei älteren
        /// Fassungen der iPhone-App.
        var sent: Date?
        var startedAt: Date?

        /// Solange eine Runde läuft, schickt das iPhone den Stand spätestens so oft, auch ohne Änderung.
        static let resendEvery: TimeInterval = 5 * 60
        /// Bleibt das iPhone stumm (Akku leer, App beendet), gibt die Watch den Start nach dieser Zeit wieder frei.
        static let validFor: TimeInterval = 20 * 60

        func seconds(at now: Date) -> Double { banked + (runningSince.map { now.timeIntervalSince($0) } ?? 0) }

        /// Läuft auf dem iPhone eine Runde? Ohne Zeitstempel (ältere iPhone-App) gilt der Stand wie bisher.
        func isRunning(at now: Date) -> Bool {
            phase != .idle && (sent.map { now.timeIntervalSince($0) < Self.validFor } ?? true)
        }
    }

    /// Eine fertige Runde von der Watch.
    struct FinishedWalk: Codable, Sendable {
        var id: String
        var start: Double
        var end: Double
        var seconds: Double
        var meters: Double
        var path: String
    }

    /// Stand einer Runde, die auf der Watch läuft, für das iPhone (auch für die Live-Aktivität dort).
    struct WatchStatus: Codable, Sendable, Equatable {
        var phase: Phase = .idle
        var sent: Date = Date()
        /// Strecke und Zeit; fehlen bei älteren Fassungen der Watch-App.
        var meters: Double?
        var banked: Double?
        var runningSince: Date?
        var startedAt: Date?

        /// Bleibt die Watch stumm (Akku leer), gibt das iPhone den Start nach dieser Zeit wieder frei.
        static let validFor: TimeInterval = 60 * 60

        func isRunning(at now: Date) -> Bool { phase != .idle && now.timeIntervalSince(sent) < Self.validFor }

        func seconds(at now: Date) -> Double { (banked ?? 0) + (runningSince.map { now.timeIntervalSince($0) } ?? 0) }

        /// Der Stand, den die Watch nach einem Befehl vom iPhone haben wird – bis der echte kommt.
        mutating func expect(_ c: Command, at now: Date = Date()) {
            switch c {
            case .pause:
                banked = seconds(at: now)
                runningSince = nil
                phase = .paused
            case .resume:
                runningSince = now
                phase = .recording
            case .finish, .discard:
                phase = .idle
                runningSince = nil
            }
        }
    }

    /// Einchecken an einem Ort, auf der Watch angetippt. Geht über die Warteschlange des Systems; das iPhone legt
    /// den Check-in mit dem Zeitpunkt von der Watch an.
    struct CheckInRequest: Codable, Sendable {
        var key: String
        var name: String
        var type: String
        var lat: Double
        var lon: Double
        var at: Date
    }

    enum Command: String, Sendable {
        case pause, resume, finish, discard

        /// Ein Befehl, der über die Warteschlange erst später ankommt, kann überholt sein. Er gilt nur für die
        /// Runde, für die er gedacht war (`walk`: ihr Beginn, wie ihn der Absender kannte), und Pause oder Weiter
        /// nur, solange sie frisch sind – später gedrückt würden sie die Zeit der Runde verfälschen.
        func applies(walk: Date?, sentAt: Date?, queued: Bool, running startedAt: Date?, now: Date = Date()) -> Bool {
            guard let startedAt else { return false }
            if let walk, abs(walk.timeIntervalSince(startedAt)) > 1 { return false }
            guard queued else { return true }
            switch self {
            case .finish, .discard: return true
            case .pause, .resume: return sentAt.map { now.timeIntervalSince($0) < Self.freshFor } ?? false
            }
        }

        static let freshFor: TimeInterval = 5 * 60
    }

    /// Was die Watch außer der laufenden Runde vom iPhone wissen will: Woche, letzte Runden, Ziele in der Nähe,
    /// was beim Hund ansteht, und wie warm es draußen ist. Kommt mit jedem Stand und liegt auf der Watch auch
    /// für die Komplikation bereit.
    struct Digest: Codable, Sendable, Equatable {
        struct RecentWalk: Codable, Sendable, Equatable, Identifiable {
            var start: Date
            var meters: Double
            var seconds: Double
            var id: Date { start }
        }
        struct Place: Codable, Sendable, Equatable, Identifiable {
            var id: String
            var name: String
            var kind: String
            var lat: Double
            var lon: Double
            /// Kennung und Art für den Check-in; fehlen bei älteren Fassungen der iPhone-App (dann kein Einchecken).
            var key: String?
            var type: String?
            /// Letzter Check-in hier, wenn er jünger als zwei Stunden ist.
            var checkedIn: Date?
        }
        struct Due: Codable, Sendable, Equatable, Identifiable {
            var id: String
            var title: String
            var kind: String
            var due: Date
            /// Lässt sich abhaken (Impfung, Entwurmung).
            var doneable: Bool
        }

        /// Eine Zeile der Abhakliste von heute (Füttern, Gabe, Runde, Fälligkeit) – wer sie erledigt hat und wann.
        struct Chore: Codable, Sendable, Equatable, Identifiable {
            var id: String
            var title: String
            var detail: String
            /// „HH:mm“ laut Plan oder leer.
            var time: String
            var done: Bool
            /// Icon-Name („napf“, „tablette“, „gassi“, „spritze“).
            var symbol: String
            var by: String?
            var at: Date?
        }
        /// Der neueste Bericht der letzten Tage.
        struct Note: Codable, Sendable, Equatable {
            var text: String
            var by: String
            var date: Date
            var hasPhoto = false
        }

        var dogName = ""
        var weekMeters: Double = 0
        /// Strecke je Wochentag, Montag zuerst (für die Leine im Widget).
        var weekDays: [Double]?
        /// Die Abhakliste und für welchen Tag sie gilt – nach Mitternacht zeigt das Widget sie nicht mehr.
        var today: [Chore]?
        var todayOf: Date?
        var lastReport: Note?
        var weekWalks = 0
        var recent: [RecentWalk] = []
        var places: [Place] = []
        var dues: [Due] = []
        /// Lufttemperatur in °C und ob gerade Tag ist; `nil`, solange kein Wetter da ist.
        var air: Double?
        var daylight = true
        var airAt: Date?
        /// Das Wetter für den Belag; die Watch rechnet damit selbst, weil die Sonne weiterwandert.
        var asphalt: Asphalt.Conditions?

        /// Wetter, das älter als zwei Stunden ist, warnt nicht mehr.
        func heat(at now: Date = Date()) -> Asphalt.Paws? {
            guard let asphalt, let airAt, now.timeIntervalSince(airAt) < 2 * 3600 else { return nil }
            return Asphalt.warning(asphalt, at: now)
        }

        /// Die Abhakliste, wenn sie für heute gilt.
        func chores(at now: Date = Date()) -> [Chore] {
            guard let today, let todayOf, Calendar.current.isDate(todayOf, inSameDayAs: now) else { return [] }
            return today
        }

        func surface(at now: Date = Date()) -> Double? {
            asphalt.map { Asphalt.surface($0, at: now) }
        }
    }

    /// Die letzten Berichte und Runden aus „Neues“ für die Watch: lesen, reagieren, kommentieren.
    struct Post: Codable, Sendable, Equatable, Identifiable {
        struct Tally: Codable, Sendable, Equatable { var emoji: String; var count: Int }
        struct Reply: Codable, Sendable, Equatable, Identifiable {
            var id: String
            var name: String
            var text: String
            /// Emoji oder „icon:<Name>“, leer ohne Sticker.
            var sticker: String
            var mine: Bool
        }

        /// Der Eintrag („report/<id>“, „walk/<id>“) …
        var id: String
        /// … und der Hund, bei dem er liegt (dort liegen auch Reaktionen und Kommentare).
        var dog: String
        var dogName: String
        /// Wer ihn eingetragen hat: Name oder „Du“.
        var by: String
        var date: Date
        var text: String
        /// Bei Runden.
        var meters: Double?
        var seconds: Double?
        /// Kleines Vorschaubild, JPEG.
        var photo: Data?
        var reactions: [Tally] = []
        /// Meine Reaktion.
        var mine: String?
        /// Die letzten Kommentare, ältester zuerst.
        var replies: [Reply] = []
        var replyCount = 0
    }

    /// Von der Watch: reagieren (`react`, dasselbe Emoji nimmt sie zurück) oder kommentieren (`text`, `sticker`).
    struct PostAction: Codable, Sendable {
        var post: String
        var dog: String
        var react: String?
        var text: String?
        var sticker: String?
        var at: Date
    }

    static let feedKey = "feed"
    static let postActionKey = "postAction"
    /// Die Reaktionen zur Auswahl (wie `Reaction.choices` auf dem iPhone), das Herz ist der schnelle Tipp.
    static let reactionChoices = ["❤️", "😂", "😍", "🐾", "👏", "🥹"]
    /// Sticker zum Kommentieren (wie `Sticker.all`).
    static let stickers = ["icon:herz", "icon:hund", "icon:napf", "icon:gassi", "icon:park", "icon:sonne", "icon:haken-kreis", "icon:pfeife",
                           "🐶", "🦴", "🎾", "💩", "😴", "🥰", "🎉", "👍"]

    static let digestKey = "digest"
    /// Von der Watch: diese Fälligkeit ist erledigt (Wert: ihre Kennung).
    static let doneKey = "done"

    static let statusKey = "status"
    static let watchStatusKey = "watchStatus"
    static let commandKey = "command"
    /// Zum Befehl: Beginn der gemeinten Runde und wann er gegeben wurde (Sekunden seit 1970). Befehle gehen in beide
    /// Richtungen: an das Gerät, auf dem die Runde läuft.
    static let commandWalkKey = "commandWalk"
    static let commandAtKey = "commandAt"
    static let walkKey = "walk"
    /// Von der Watch: Check-in (Wert: `CheckInRequest` als JSON).
    static let checkInKey = "checkIn"
    /// Wie weit man von einem Ort weg sein darf, um einzuchecken (wie `CheckIns.reach` auf dem iPhone).
    static let checkInReach: Double = 300
}
