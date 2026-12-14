import Testing
@testable import ThisDog

@Suite("Symbol aus dem Titel")
struct EventSymbolTests {
    @Test("Je Regel ein Beispiel, Vorrang und Groß-/Kleinschreibung")
    func rules() {
        let cases: [(String, String)] = [
            ("Impfung beim Tierarzt", "spritze"), ("Tierarzt: Wurmkur", "tablette"), ("Tierarztbesuch", "tierarzt"),
            ("TIERKLINIK Kontrolle", "tierarzt"), ("Welpenschule", "pfeife"), ("Agility-Training", "pfeife"),
            ("Krallen schneiden", "schere"), ("Hundefriseur", "schere"), ("Baden", "sauber"), ("Luna abholen", "schluessel"),
            ("Luna zurückbringen", "schluessel"), ("Hundepension", "haus"), ("Du betreust Luna", "haus"), ("Betreuung: Anna", "haus"), ("Urlaub an der Ostsee", "karte"),
            ("Gassi mit Anna", "gassi"), ("Futter bestellen", "napf"), ("Playdate mit Bello", "rudel"),
            ("Hundezone Prater", "park"), ("Läufigkeit erwartet", "tropfen"), ("Termin", "kalender"), ("", "kalender"),
        ]
        for (title, symbol) in cases { #expect(EventSymbol.of(title) == symbol, "\(title)") }
    }

    @Test("Geburtstag → Herz, Fälligkeit nach Titel, saisonale Hinweise ohne Symbol")
    func kinds() {
        func entry(_ title: String, _ kind: EntryKind) -> CalendarEntry {
            CalendarEntry(id: title, eventID: nil, title: title, start: Day(2026, 11, 20), end: Day(2026, 11, 20), time: "",
                          notes: "", kind: kind, repetition: nil, tipSlug: "")
        }
        #expect(entry("Stella wird 3", .birthday).symbol == "herz")
        #expect(entry("Impfung fällig: Tollwut", .health).symbol == "spritze")
        #expect(entry("Entwurmung fällig: Milbemax", .health).symbol == "tablette")
        var med = entry("Apoquel endet", .health); med.id = "due_meds_ab12"
        #expect(med.symbol == "tablette")
        var vac = entry("Fällig: Nobivac", .health); vac.id = "hund|due_vaccinations_cd34"
        #expect(vac.symbol == "spritze")
        #expect(entry("Zeckenzeit", .seasonal).symbol == nil)
        #expect(entry("Hitze", .warning).symbol == nil)
    }

    @Test("Teilwörter mit anderer Bedeutung lösen kein Symbol aus")
    func falseFriends() {
        #expect(EventSymbol.of("Vorläufiger Termin beim Tierarzt") == "tierarzt")
        #expect(EventSymbol.of("Termin bei der Tierärztin") == "tierarzt")
        #expect(EventSymbol.of("Tierärzt:in Dr. Lehner") == "tierarzt")
        #expect(EventSymbol.of("Hundesitter:in Anna") == "haus")
        #expect(EventSymbol.of("Parkplatz reservieren") == EventSymbol.fallback)
        #expect(EventSymbol.of("Preise vergleichen") == EventSymbol.fallback)
        #expect(EventSymbol.of("Läufigkeit beginnt") == "tropfen")
        #expect(EventSymbol.of("Im Park") == "park")
    }
}
