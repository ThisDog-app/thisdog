import XCTest

/// Antippen und Wischen, die man in Bildschirmfotos nicht sieht: Karten im Feed öffnen ihren Eintrag, vom linken Rand
/// wischen führt eine Ebene zurück.
final class Gesten: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    /// Ein Tipp auf den Text eines Berichts (nicht auf einen Button) öffnet ihn mit seinen Kommentaren.
    @MainActor
    func testBerichtskarteOeffnetKommentare() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-zweihunde", "-beispiel", "-tab", "neues", "-feedbericht"]
        app.launch()
        let text = app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH 'Alles gut. Lange im Augarten'")).firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 10))
        sleep(4) // Hervorhebung und Scrollen zum Bericht abwarten
        text.tap()
        XCTAssertTrue(app.textFields["Schreib etwas Nettes …"].waitForExistence(timeout: 5)
                      || app.textViews["Schreib etwas Nettes …"].waitForExistence(timeout: 1))
    }

    /// Gassi → Runden → eine Runde; vom linken Rand nach rechts wischen führt zurück zur Liste.
    @MainActor
    func testRundeWischenZurueck() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-zweihunde", "-beispiel", "-tab", "gassi"]
        app.launch()
        let tab = app.buttons["Runden"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        tab.tap()
        let walk = app.buttons.containing(NSPredicate(format: "label CONTAINS 'km'")).firstMatch
        XCTAssertTrue(walk.waitForExistence(timeout: 5))
        walk.tap()
        XCTAssertTrue(app.staticTexts["Strecke"].waitForExistence(timeout: 5))
        let y = app.staticTexts["Strecke"].frame.midY / app.frame.height
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: y))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: y)))
        sleep(1)
        XCTAssertFalse(app.staticTexts["Strecke"].exists, "Nach dem Wischen sollte wieder die Liste der Runden stehen")
    }
}
