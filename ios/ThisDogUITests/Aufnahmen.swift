import XCTest

/// Keine Prüfung, sondern ein Werkzeug für Bildschirmfotos: Es startet die App mit Vorführdaten und dreht das
/// Gerät ins Querformat – das kann sonst nur Device Hub. Danach hält es 20 Sekunden still, damit
/// `simctl io screenshot` aufnehmen kann. Startargumente kommen aus der Umgebung `AUFNAHME_ARGS`.
final class Aufnahmen: XCTestCase {
    @MainActor
    func testQuerformat() throws {
        let app = XCUIApplication()
        app.launchArguments = (ProcessInfo.processInfo.environment["AUFNAHME_ARGS"] ?? "-beispiel -tab hund")
            .split(separator: " ").map(String.init)
        XCUIDevice.shared.orientation = ProcessInfo.processInfo.environment["AUFNAHME_LAGE"] == "hoch" ? .portrait : .landscapeLeft
        app.launch()
        sleep(20)
    }

    /// Startet die App, scrollt um `AUFNAHME_SCROLL` (Anteil der Bildschirmhöhe) nach oben und schreibt das
    /// Bildschirmfoto nach `AUFNAHME_DATEI` – für Listen, deren Anfang hinter einer Karte liegt.
    @MainActor
    func testGescrollt() throws {
        let env = ProcessInfo.processInfo.environment
        let app = XCUIApplication()
        app.launchArguments = (env["AUFNAHME_ARGS"] ?? "-beispiel -tab gassi").split(separator: " ").map(String.init)
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        sleep(10)
        let amount = Double(env["AUFNAHME_SCROLL"] ?? "0.3") ?? 0.3
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
        from.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75 - amount)),
                   withVelocity: .slow, thenHoldForDuration: 0.6)
        sleep(2)
        if let path = env["AUFNAHME_DATEI"] {
            try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: path))
        }
    }

    /// Tippt nacheinander auf Buttons mit den Beschriftungen aus `AUFNAHME_TIPPEN` (mit „|“ getrennt) und schreibt nach
    /// jedem Schritt ein Bildschirmfoto nach `AUFNAHME_DATEI`-<n>.png – um einen Ablauf wie das Onboarding anzusehen.
    @MainActor
    func testTippen() throws {
        let env = ProcessInfo.processInfo.environment
        let app = XCUIApplication()
        app.launchArguments = (env["AUFNAHME_ARGS"] ?? "").split(separator: " ").map(String.init)
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        sleep(3)
        let base = env["AUFNAHME_DATEI"] ?? NSTemporaryDirectory() + "tippen"
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: base + "-0.png"))
        for (i, label) in (env["AUFNAHME_TIPPEN"] ?? "").split(separator: "|").enumerated() {
            // Systemabfragen (Mitteilungen, Standort) gehören dem Springboard, nicht der App.
            let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            let button = app.buttons[String(label)].firstMatch
            let system = springboard.buttons[String(label)].firstMatch
            if button.waitForExistence(timeout: 8) { button.tap() }
            else if system.exists { system.tap() }
            else { print("Nicht gefunden: \(label)") }
            sleep(UInt32(env["AUFNAHME_WARTEN"] ?? "4") ?? 4)
            try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: base + "-\(i + 1).png"))
        }
    }

    /// Safari (eine Seite ist schon offen): scrollt um `AUFNAHME_SCROLL` und schreibt zwei Bildschirmfotos im Abstand
    /// von zwei Sekunden nach `AUFNAHME_DATEI`-1.png und -2.png – um zu sehen, ob sich ein Video bewegt.
    @MainActor
    func testSafari() throws {
        let env = ProcessInfo.processInfo.environment
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        safari.activate()
        sleep(3)
        let amount = Double(env["AUFNAHME_SCROLL"] ?? "0.3") ?? 0.3
        safari.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
            .press(forDuration: 0.05, thenDragTo: safari.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8 - amount)),
                   withVelocity: .slow, thenHoldForDuration: 0.6)
        sleep(4)
        let base = env["AUFNAHME_DATEI"] ?? "/tmp/safari"
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: base + "-1.png"))
        sleep(2)
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: base + "-2.png"))
    }

    /// Erlaubt Mitteilungen im Simulator (der Dialog lässt sich sonst nur von Hand bestätigen).
    @MainActor
    func testMitteilungenErlauben() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-beispiel", "-mitteilungen"]
        app.launch()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.buttons["Erlauben"]
        if allow.waitForExistence(timeout: 8) { allow.tap() }
        sleep(2)
    }

    /// Antippen einer Mitteilung: Die App liegt offen, im Hintergrund oder ist beendet (`AUFNAHME_ZUSTAND` = offen,
    /// hintergrund, beendet). Dann legt die Prüfung die Datei `AUFNAHME_DATEI`-bereit an, wartet, bis eine Mitteilung
    /// (`xcrun simctl push`) als Banner erscheint, tippt sie an und schreibt Bildschirmfotos nach `AUFNAHME_DATEI`-1.png
    /// (Banner) und -2.png (wohin das Antippen geführt hat). Läuft die App danach nicht mehr, schlägt sie fehl.
    @MainActor
    func testMitteilungAntippen() throws {
        let env = ProcessInfo.processInfo.environment
        let app = XCUIApplication()
        app.launchArguments = (env["AUFNAHME_ARGS"] ?? "-beispiel -mitteilungen").split(separator: " ").map(String.init)
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for label in ["Erlauben", "Allow"] where springboard.buttons[label].waitForExistence(timeout: 3) { springboard.buttons[label].tap() }
        sleep(3)
        switch env["AUFNAHME_ZUSTAND"] ?? "offen" {
        case "hintergrund": XCUIDevice.shared.press(.home)
        case "beendet": app.terminate()
        default: break
        }
        sleep(2)
        let base = env["AUFNAHME_DATEI"] ?? NSTemporaryDirectory() + "mitteilung"
        FileManager.default.createFile(atPath: base + "-bereit", contents: Data())
        // Das Banner heißt nicht in jeder iOS-Fassung gleich: gesucht wird der Text der Mitteilung.
        let banner = springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", env["AUFNAHME_TEXT"] ?? "Anna")).firstMatch
        let inApp = app.staticTexts[env["AUFNAHME_TEXT"] ?? "Anna"].firstMatch
        let open = (env["AUFNAHME_ZUSTAND"] ?? "offen") == "offen"
        let shown = open ? inApp.waitForExistence(timeout: 60) : banner.waitForExistence(timeout: 60)
        if !shown { print(springboard.debugDescription) }
        XCTAssertTrue(shown, "Keine Mitteilung erschienen")
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: base + "-1.png"))
        if open { inApp.tap() } else { banner.tap() }
        sleep(UInt32(env["AUFNAHME_WARTEN"] ?? "6") ?? 6)
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: base + "-2.png"))
        XCTAssertEqual(app.state, .runningForeground, "Die App läuft nach dem Antippen nicht mehr")
    }

    /// Mitteilung antippen, während ein Termin mit ungesicherten Änderungen offen ist: Der Editor fragt „Erst sichern?“.
    /// `AUFNAHME_WAHL` = Sichern, Verwerfen oder „Weiter bearbeiten“. Wie oben wartet die Prüfung nach
    /// `AUFNAHME_DATEI`-bereit auf die Mitteilung (`xcrun simctl push`), tippt das Banner von iOS an und schreibt -1.png (Banner über dem Editor),
    /// -2.png (die Rückfrage) und -3.png (nach der Wahl).
    @MainActor
    func testEntwurfBeiMitteilung() throws {
        let env = ProcessInfo.processInfo.environment
        let app = XCUIApplication()
        app.launchArguments = ["-beispiel", "-mitteilungen", "-tab", "kalender", "-termin", "Tierarzt"]
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for label in ["Erlauben", "Allow"] where springboard.buttons[label].waitForExistence(timeout: 3) { springboard.buttons[label].tap() }
        let title = app.textFields["Titel, z. B. Tierarzt"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 15), "Der Termin ging nicht auf")
        title.tap()
        title.typeText(" mit Pass")
        let base = env["AUFNAHME_DATEI"] ?? NSTemporaryDirectory() + "entwurf"
        FileManager.default.createFile(atPath: base + "-bereit", contents: Data())
        // Über einem offenen Blatt zeigt iOS das Banner (die Meldung der App läge darunter).
        let banner = springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", env["AUFNAHME_TEXT"] ?? "Anna")).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 60), "Keine Mitteilung erschienen")
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: base + "-1.png"))
        banner.tap()
        let question = app.alerts["Erst sichern?"].firstMatch
        XCTAssertTrue(question.waitForExistence(timeout: 10), "Keine Rückfrage")
        sleep(1)
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: base + "-2.png"))
        let choice = env["AUFNAHME_WAHL"] ?? "Sichern"
        // „Sichern“ steht auch oben im Editor: gemeint ist der Button der Rückfrage.
        let button = app.alerts.buttons[choice].firstMatch
        XCTAssertTrue(button.exists, "Kein Button \(choice)")
        button.tap()
        sleep(3)
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: base + "-3.png"))
        XCTAssertEqual(title.exists, choice == "Weiter bearbeiten", "Der Editor ist nach \(choice) nicht im erwarteten Zustand")
    }

    /// Öffnet den Termin „Tierarzt“ im Beispiel und wartet auf das Titelfeld.
    @MainActor
    private func openEvent(_ app: XCUIApplication) -> XCUIElement {
        app.launchArguments = ["-beispiel", "-mitteilungen", "-tab", "kalender", "-termin", "Tierarzt"]
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for label in ["Erlauben", "Allow"] where springboard.buttons[label].waitForExistence(timeout: 3) { springboard.buttons[label].tap() }
        let title = app.textFields["Titel, z. B. Tierarzt"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 15), "Der Termin ging nicht auf")
        return title
    }

    /// Ein angefangener Kommentar am Termin, dann kommt eine Mitteilung (`xcrun simctl push` nach `AUFNAHME_DATEI`-bereit):
    /// Der Editor fragt „Erst senden?“. -1.png (Kommentar und Banner), -2.png (Rückfrage), -3.png (nach `AUFNAHME_WAHL`).
    @MainActor
    func testKommentarBeiMitteilung() throws {
        let env = ProcessInfo.processInfo.environment
        let app = XCUIApplication()
        _ = openEvent(app)
        let field = app.descendants(matching: .any).matching(identifier: "kommentar").firstMatch
        for _ in 0..<6 where !(field.exists && field.isHittable) { app.swipeUp() }
        XCTAssertTrue(field.isHittable, "Kein Kommentarfeld")
        field.tap()
        field.typeText("Ich kann erst ab 11.")
        let base = env["AUFNAHME_DATEI"] ?? NSTemporaryDirectory() + "kommentar"
        FileManager.default.createFile(atPath: base + "-bereit", contents: Data())
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let banner = springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", env["AUFNAHME_TEXT"] ?? "Anna")).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 60), "Keine Mitteilung erschienen")
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: base + "-1.png"))
        banner.tap()
        let question = app.alerts["Erst senden?"].firstMatch
        XCTAssertTrue(question.waitForExistence(timeout: 10), "Keine Rückfrage")
        sleep(1)
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: base + "-2.png"))
        let choice = env["AUFNAHME_WAHL"] ?? "Senden"
        XCTAssertTrue(app.alerts.buttons[choice].firstMatch.exists, "Kein Button \(choice)")
        app.alerts.buttons[choice].firstMatch.tap()
        sleep(3)
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: base + "-3.png"))
    }

    /// „Abbrechen“ mit Änderungen: dieselbe Rückfrage wie bei einer Mitteilung, mit „Sichern“. -1.png (Rückfrage),
    /// -2.png (gesichert, der Editor ist zu).
    @MainActor
    func testAbbrechenSichern() throws {
        let env = ProcessInfo.processInfo.environment
        let app = XCUIApplication()
        let title = openEvent(app)
        title.tap()
        title.typeText(" mit Pass")
        app.buttons["Abbrechen"].firstMatch.tap()
        let question = app.alerts["Erst sichern?"].firstMatch
        XCTAssertTrue(question.waitForExistence(timeout: 5), "Keine Rückfrage")
        for b in ["Sichern", "Verwerfen", "Weiter bearbeiten"] { XCTAssertTrue(question.buttons[b].exists, "Kein Button \(b)") }
        sleep(1)
        let base = env["AUFNAHME_DATEI"] ?? NSTemporaryDirectory() + "abbrechen"
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: base + "-1.png"))
        question.buttons["Sichern"].tap()
        sleep(3)
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: base + "-2.png"))
        XCTAssertFalse(title.exists, "Der Editor ist nach Sichern noch offen")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Tollwut mit Pass")).firstMatch.waitForExistence(timeout: 5), "Nicht gesichert")
    }

    /// Wegwischen mit Änderungen: Das Blatt bleibt, und es kommt dieselbe Rückfrage. -1.png (Rückfrage).
    @MainActor
    func testWegwischen() throws {
        let env = ProcessInfo.processInfo.environment
        let app = XCUIApplication()
        let title = openEvent(app)
        title.tap()
        title.typeText(" mit Pass")
        // Am oberen Rand des Blatts nach unten wischen.
        let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.075))
        top.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
        let question = app.alerts["Erst sichern?"].firstMatch
        XCTAssertTrue(question.waitForExistence(timeout: 5), "Keine Rückfrage beim Wegwischen")
        sleep(1)
        let base = env["AUFNAHME_DATEI"] ?? NSTemporaryDirectory() + "wischen"
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: base + "-1.png"))
        question.buttons["Weiter bearbeiten"].tap()
        sleep(1)
        XCTAssertTrue(title.exists, "Der Editor ist weg")
    }
}
