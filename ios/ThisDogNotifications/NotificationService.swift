import OSLog
import UserNotifications

/// Mitteilungen aus dem Rudel mit Bild und dem Namen des Hundes: Der Server schickt nur, wer etwas geändert hat (`by`)
/// und was geschehen ist (`say`); Namen und Bilder liegen auf dem Gerät (App-Gruppe).
final class NotificationService: UNNotificationServiceExtension {
    private var done: ((UNNotificationContent) -> Void)?
    private var original: UNNotificationContent?

    override func didReceive(_ request: UNNotificationRequest, withContentHandler handler: @escaping (UNNotificationContent) -> Void) {
        done = handler
        original = request.content
        let info = request.content.userInfo
        let log = Logger(subsystem: "app.thisDog.notifications", category: "rudel")
        log.notice("Mitteilung: by=\(String(describing: info["by"]), privacy: .private), say=\(String(describing: info["say"]), privacy: .public)")
        let pack = (info["pack"] as? NSNumber)?.intValue ?? 0
        // Zuerst der Text mit dem Namen des Hundes – auch ohne Bild der Person.
        var content: UNNotificationContent = request.content
        if let body = PushText.body(info, original: request.content.body, dog: PackDirectory.dogName(pack: pack)),
           let copy = request.content.mutableCopy() as? UNMutableNotificationContent {
            copy.body = body
            content = copy
        }
        guard let by = (info["by"] as? NSNumber)?.intValue, let who = PackDirectory.person(by) else {
            handler(content)
            return
        }
        let dog = PackDirectory.dog(pack: pack)
        // Apples Schnittstelle stammt aus der Zeit vor Swift Concurrency; der Handler wird genau einmal gerufen.
        nonisolated(unsafe) let finish = handler
        nonisolated(unsafe) let named = content
        Task {
            let updated = await PersonNotification.content(named, from: who.name, image: who.image, id: "mitglied-\(by)", conversation: "rudel-\(pack)", group: dog)
            finish(updated)
        }
    }

    override func serviceExtensionTimeWillExpire() {
        if let done, let original { done(original) }
    }
}
