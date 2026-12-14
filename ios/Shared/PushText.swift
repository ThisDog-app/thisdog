import Foundation

/// Der Text einer Mitteilung aus dem Rudel mit dem Namen des Hundes. Der Server kennt ihn nicht (er steht nur verschlüsselt
/// im Profil) und schickt darum nur, was geschehen ist (`say`, siehe `lib-push.php`); das Gerät setzt den Namen ein –
/// „Anna war mit Stella unterwegs.“ statt „… mit dem Hund …“. Läuft in der Mitteilungs-Erweiterung und in der App.
enum PushText {
    /// Der Text zu `say` mit dem Namen des Hundes; `nil`, wenn der Code unbekannt ist (dann bleibt der Text des Servers).
    static func body(say: String, n: Int = 0, dog: String) -> String? {
        switch say {
        case "walk": String(localized: "war mit \(dog) unterwegs.")
        case "feed": String(localized: "hat \(dog) gefüttert.")
        case "med": String(localized: "hat \(dog) das Medikament gegeben.")
        case "report": String(localized: "hat einen Bericht über \(dog) geschickt.")
        case "reply_report": String(localized: "hat einen Bericht über \(dog) kommentiert.")
        case "reply_walk": String(localized: "hat eine Runde mit \(dog) kommentiert.")
        case "reply_care": String(localized: "hat einen Eintrag zu \(dog) kommentiert.")
        case "react_report": String(localized: "hat auf einen Bericht über \(dog) reagiert.")
        case "react_walk": String(localized: "hat auf eine Runde mit \(dog) reagiert.")
        case "react_care": String(localized: "hat auf einen Eintrag zu \(dog) reagiert.")
        case "diary": String(localized: "hat etwas ins Gesundheitstagebuch von \(dog) geschrieben.")
        case "health": String(localized: "hat Gesundheitsdaten von \(dog) eingetragen.")
        case "event_new": String(localized: "hat einen Termin für \(dog) eingetragen.")
        case "event_changed": String(localized: "hat einen Termin für \(dog) geändert.")
        case "event_deleted": String(localized: "hat einen Termin für \(dog) gelöscht.")
        case "events": String(localized: "hat \(n) Termine für \(dog) geändert.")
        case "event_comment": String(localized: "hat einen Termin für \(dog) kommentiert.")
        case "event_take": String(localized: "hat eingeteilt, wer einen Termin für \(dog) übernimmt.")
        default: nil
        }
    }

    /// Der Text aus den Nutzdaten: mit `say` neu gebaut, sonst (ältere Server) wenigstens „dem Hund“ ersetzt.
    static func body(_ info: [AnyHashable: Any], original: String, dog: String?) -> String? {
        guard let dog, !dog.isEmpty else { return nil }
        if let say = info["say"] as? String {
            let n = (info["n"] as? NSNumber)?.intValue ?? 0
            return body(say: say, n: n, dog: dog)
        }
        guard original.contains("dem Hund") else { return nil }
        return original.replacingOccurrences(of: "dem Hund", with: dog)
    }
}
