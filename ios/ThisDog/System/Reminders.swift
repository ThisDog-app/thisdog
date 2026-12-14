import Foundation
import UserNotifications

/// Erinnerungen an Termine als Mitteilung auf dem Gerät – ohne Server, auch ohne Netz.
///
/// iOS hält höchstens 64 geplante Mitteilungen je App. Geplant werden deshalb die nächsten Vorkommen,
/// neu bei jeder Änderung und bei jedem Start.
@MainActor
final class Reminders {
    static let limit = 60
    /// Ganztägige Termine: an diesem Tag um diese Uhrzeit.
    static let allDayHour = 8
    /// Termine mit Uhrzeit: so viele Minuten vorher.
    static let leadMinutes = 60

    private let center = UNUserNotificationCenter.current()
    private let enabledKey = "erinnerungen.an"

    var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    func enable() async -> Bool {
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        UserDefaults.standard.set(granted, forKey: enabledKey)
        return granted
    }

    func disable() {
        UserDefaults.standard.set(false, forKey: enabledKey)
        center.removeAllPendingNotificationRequests()
    }

    /// Erinnerungen an Impfung und Entwurmung tragen einen Button „Erledigt“ – auch auf der Watch.
    nonisolated static let dueCategory = "faellig"
    nonisolated static let doneAction = "erledigt"
    nonisolated static let dueKey = "due"

    /// Gaben eines Medikaments tragen „Gegeben“ – das hakt die Gabe beim richtigen Hund ab.
    nonisolated static let doseCategory = "gabe"
    nonisolated static let givenAction = "gegeben"
    nonisolated static let doseKeys = (dog: "hund", med: "medikament", slot: "uhrzeit", day: "tag")

    static func registerCategories() {
        // Nur entsperrt: Sonst könnte jeder mit dem Telefon in der Hand eine Gabe als erledigt melden, und das Rudel
        // verließe sich darauf.
        let done = UNNotificationAction(identifier: doneAction, title: String(localized: "Erledigt"), options: [.authenticationRequired])
        let given = UNNotificationAction(identifier: givenAction, title: String(localized: "Gegeben"), options: [.authenticationRequired])
        UNUserNotificationCenter.current().setNotificationCategories([
            UNNotificationCategory(identifier: dueCategory, actions: [done], intentIdentifiers: []),
            UNNotificationCategory(identifier: doseCategory, actions: [given], intentIdentifiers: []),
        ])
    }

    /// Plant die nächsten Erinnerungen neu. `doneable`: Einträge, die sich aus der Mitteilung abhaken lassen.
    /// `doses`: Gaben von Medikamenten. Die der nächsten zwei Tage kommen zuerst dran – eine vergessene Tablette
    /// wiegt schwerer als ein Termin in drei Wochen –, der Rest teilt sich mit den Terminen, was übrig ist.
    /// `takers`: wer ein Vorkommen übernimmt, wenn es jemand anderes ist („<Termin>@<Tag>“ → Name). Die Erinnerung
    /// fällt dann nicht weg – sie sagt es dazu, damit man weiß, dass man sich nicht kümmern muss.
    func schedule(_ events: [DogEvent], extra: [CalendarEntry] = [], doneable: Set<String> = [], doses: [MedDose] = [],
                  takers: [String: String] = [:], now: Date = Date()) {
        center.removeAllPendingNotificationRequests()
        guard isEnabled else { return }
        let (soon, later) = Self.split(doses, now: now)
        let urgent = Array(soon.prefix(Self.limit))
        for d in urgent { center.add(Self.request(d)) }
        var room = Self.limit - urgent.count
        var restDoses = later[...]
        for (when, entry) in Self.upcoming(events, extra: extra, now: now) {
            guard room > 0 else { break }
            // Spätere Gaben, die vor diesem Termin liegen, kommen davor.
            while room > 0, let d = restDoses.first, d.at <= when { center.add(Self.request(d)); restDoses = restDoses.dropFirst(); room -= 1 }
            guard room > 0 else { break }
            room -= 1
            let content = UNMutableNotificationContent()
            // Mit mehreren Hunden: welcher Hund („Stella: Impfung fällig“). Der Geburtstag nennt ihn schon selbst.
            content.title = entry.dogName.isEmpty || entry.kind == .birthday ? entry.title : "\(entry.dogName): \(entry.title)"
            content.body = Self.body(entry, taker: entry.eventID.flatMap { takers["\($0)@\(entry.occurrenceDay.iso)"] })
            content.sound = .default
            // Wohin das Antippen führt (`NoticeTarget`): der Termin im Kalender, sonst der Hund.
            content.userInfo = Self.target(entry)
            if doneable.contains(entry.id) {
                content.categoryIdentifier = Self.dueCategory
                content.userInfo[Self.dueKey] = entry.id
            }
            let comps = Calendar.gregorianLocal.dateComponents([.year, .month, .day, .hour, .minute], from: when)
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            center.add(UNNotificationRequest(identifier: "erinnerung.\(entry.id)", content: content, trigger: trigger))
        }
        for d in restDoses.prefix(max(0, room)) { center.add(Self.request(d)) }
    }

    /// Das Ziel beim Antippen einer Erinnerung: ein Termin (`ref` wie in `eventsForSystem`, `tag` das Vorkommen), eine
    /// Fälligkeit oder der Geburtstag (beim Hund, `hund` mit mehreren Hunden).
    static func target(_ e: CalendarEntry) -> [String: String] {
        var info: [String: String] = [:]
        if let event = e.eventID {
            info = [NoticeTarget.Key.kind: NoticeTarget.Kind.events, NoticeTarget.Key.ref: event, NoticeTarget.Key.day: e.start.iso]
        } else {
            info = [NoticeTarget.Key.kind: e.kind == .birthday ? NoticeTarget.Kind.birthday : NoticeTarget.Kind.due]
        }
        if !e.dog.isEmpty { info[NoticeTarget.Key.dog] = e.dog }
        return info
    }

    /// Gaben in den nächsten zwei Tagen und danach.
    static func split(_ doses: [MedDose], now: Date) -> (soon: [MedDose], later: [MedDose]) {
        let edge = now.addingTimeInterval(2 * 86400)
        let sorted = doses.filter { $0.at > now }.sorted { $0.at < $1.at }
        return (sorted.filter { $0.at <= edge }, sorted.filter { $0.at > edge })
    }

    /// „Stella: Apoquel“ mit mehreren Hunden, sonst „Apoquel“; darunter die Dosis.
    static func request(_ d: MedDose) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = d.dogName.isEmpty ? d.title : "\(d.dogName): \(d.title)"
        content.body = d.dose.isEmpty ? String(localized: "Um \(Clock.slot(d.slot)) Uhr") : d.dose
        content.sound = .default
        content.categoryIdentifier = doseCategory
        content.userInfo = [doseKeys.dog: d.dog, doseKeys.med: d.med, doseKeys.slot: d.slot, doseKeys.day: d.day.iso,
                            NoticeTarget.Key.kind: NoticeTarget.Kind.dose]
        let comps = Calendar.gregorianLocal.dateComponents([.year, .month, .day, .hour, .minute], from: d.at)
        return UNNotificationRequest(identifier: "gabe.\(d.dog).\(d.med).\(d.day.iso).\(d.slot)", content: content,
                                     trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false))
    }

    /// Wann an welches Vorkommen erinnert wird, aufsteigend; nur, was noch bevorsteht.
    /// `extra`: Fälligkeiten aus den Gesundheitsdaten und der Geburtstag – sie erinnern wie ganztägige Termine.
    static func upcoming(_ events: [DogEvent], extra: [CalendarEntry] = [], now: Date) -> [(Date, CalendarEntry)] {
        let today = Day(date: now)
        return (CalendarBuilder.expand(events, today: today) + extra)
            .compactMap { e -> (Date, CalendarEntry)? in
                let at: Date
                if let (h, m) = SystemCalendar.clock(e.time) {
                    let start = Calendar.gregorianLocal.date(bySettingHour: h, minute: m, second: 0, of: e.start.date)!
                    at = start.addingTimeInterval(TimeInterval(-leadMinutes * 60))
                } else {
                    at = Calendar.gregorianLocal.date(bySettingHour: allDayHour, minute: 0, second: 0, of: e.start.date)!
                }
                return at > now ? (at, e) : nil
            }
            .sorted { $0.0 < $1.0 }
    }

    static func body(_ e: CalendarEntry, taker: String? = nil) -> String {
        let when: String
        if let (h, m) = SystemCalendar.clock(e.time) {
            when = String(localized: "Um \(h):\(String(format: "%02d", m)) Uhr")
        } else {
            when = e.spanDays > 1 ? String(localized: "Ab heute, \(e.spanDays) Tage") : String(localized: "Heute")
        }
        guard let taker else { return when }
        return "\(when) · \(EventTalk.reminderLine(name: taker))"
    }
}
