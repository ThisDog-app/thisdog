import Foundation

/// Das Symbol eines Termins, abgeleitet aus dem Titel – statt eines eigenen Feldes für die Art. Wer „Tierarzt“ oder
/// „Hundeschule“ in den Titel schreibt, hat die Art schon genannt; ein weiteres Feld neben Titel, Notiz und Kommentar
/// machte das Eintragen nur langsamer. Die Reihenfolge zählt: die erste passende Regel gewinnt („Impfung beim Tierarzt“
/// → Spritze). Dieselbe Tabelle auf Android (`model/EventSymbol.kt`).
enum EventSymbol {
    static let fallback = "kalender"

    static let rules: [(words: [String], symbol: String)] = [
        (["impf"], "spritze"),
        (["wurmkur", "entwurm", "tablette", "medikament", "zeckenschutz", "spot-on"], "tablette"),
        (["läufig"], "tropfen"),
        (["tierarzt", "tierärzt", "tierklinik", "praxis", "untersuchung", "kontrolle", "operation", "zahnreinigung",
          "physio", "osteo", "röntgen", "blutbild"], "tierarzt"),
        (["hundeschule", "schule", "training", "kurs", "welpengruppe", "welpenstunde", "agility", "mantrailing", "prüfung"], "pfeife"),
        (["friseur", "frisör", "scheren", "trimmen", "krallen", "fellpflege", "grooming"], "schere"),
        (["baden", "waschen", "shampoo"], "sauber"),
        (["abholen", "bringen", "übergabe", "schlüssel"], "schluessel"),
        (["betreu", "sitter", "pension", "hundehotel", "tagesstätte", "kita"], "haus"),
        (["urlaub", "reise", "ferien", "ausflug", "wanderung"], "karte"),
        (["gassi", "spaziergang"], "gassi"),
        (["futter", "einkauf", "bestell"], "napf"),
        (["treffen", "playdate", "besuch"], "rudel"),
        (["hundezone", "hundewiese", "park"], "park"),
    ]

    /// Teilwörter, die in anderen Wörtern stecken und dort etwas anderes heißen: „vorläufig“, „Parkplatz“, „Preise“,
    /// „Pensionierung“. Davor bzw. danach darf das nicht stehen.
    static let notBefore: [String: [String]] = ["läufig": ["vor"], "reise": ["p"]]
    static let notAfter: [String: [String]] = ["park": ["platz", "haus", "uhr"], "pension": ["ier"], "kurs": ["iv"]]

    static func of(_ title: String) -> String {
        let t = title.lowercased()
        return rules.first { r in r.words.contains { matches(t, $0) } }?.symbol ?? fallback
    }

    /// Kommt `word` in `t` vor, ohne dass eine der Ausnahmen davor oder danach steht?
    static func matches(_ t: String, _ word: String) -> Bool {
        var from = t.startIndex
        while let r = t.range(of: word, range: from..<t.endIndex) {
            let before = t[t.startIndex..<r.lowerBound], after = t[r.upperBound...]
            let blocked = (notBefore[word] ?? []).contains { before.hasSuffix($0) } || (notAfter[word] ?? []).contains { after.hasPrefix($0) }
            if !blocked { return true }
            from = r.upperBound
        }
        return false
    }
}

extension CalendarEntry {
    /// Saisonale Hinweise und Warnzeiträume haben kein Symbol – sie stehen als Zeitraum über dem Monat.
    var symbol: String? {
        switch kind {
        case .seasonal, .warning: nil
        case .birthday: "herz"
        case .personal: EventSymbol.of(title)
        case .health:
            // Fälligkeiten aus dem Gesundheitsbereich: Der Titel nennt oft nur den Namen („Apoquel endet“) – dann zählt,
            // woher sie kommen (Kennung „due_<Datensatz>“: Medikament, Entwurmung oder Impfung).
            switch EventSymbol.of(title) {
            case EventSymbol.fallback where id.contains("vaccination"): "spritze"
            case EventSymbol.fallback where id.contains("meds") || id.contains("deworm"): "tablette"
            case let symbol: symbol
            }
        }
    }
}
