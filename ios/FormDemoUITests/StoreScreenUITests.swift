import XCTest

/// The `store` example with real input: the segmented filter above the store cards.
final class StoreScreenUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-mode", "screen", "-screen-example", "store"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Northside Coffee"].waitForExistence(timeout: 10))
        return app
    }

    /// A store card's address: text only the cards show (the notes web view names stores too).
    @MainActor
    private func address(_ app: XCUIApplication, _ text: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label == %@", text)).firstMatch
    }

    @MainActor
    func testTheSegmentedFilterHidesOtherStores() throws {
        let app = launch()
        XCTAssertTrue(address(app, "12 Harbour Street").waitForExistence(timeout: 5))
        XCTAssertTrue(address(app, "3 Canal Works").exists)
        XCTAssertFalse(app.staticTexts["Show"].exists, "a segmented filter outside a Form has no title")

        // The icon segments are read by their option labels.
        let roasteries = app.buttons["Roasteries"]
        XCTAssertTrue(roasteries.waitForExistence(timeout: 5), app.buttons.allElementsBoundByIndex.map(\.label).joined(separator: " | "))
        roasteries.tap()
        XCTAssertTrue(address(app, "3 Canal Works").waitForExistence(timeout: 5))
        let gone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: address(app, "12 Harbour Street"))
        wait(for: [gone], timeout: 5)
        XCTAssertFalse(address(app, "Unit 4, Market Hall").exists)

        app.buttons["Cafés"].tap()
        XCTAssertTrue(address(app, "12 Harbour Street").waitForExistence(timeout: 5))
        XCTAssertTrue(address(app, "Unit 4, Market Hall").exists)
        let roasteryGone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: address(app, "3 Canal Works"))
        wait(for: [roasteryGone], timeout: 5)

        app.buttons["All"].tap()
        XCTAssertTrue(address(app, "3 Canal Works").waitForExistence(timeout: 5))
        XCTAssertTrue(address(app, "12 Harbour Street").exists)
    }

    @MainActor
    func testTheToolbarShareOpensTheShareSheet() throws {
        let app = launch()
        let share = app.navigationBars.buttons["Share"]
        XCTAssertTrue(share.waitForExistence(timeout: 5), app.buttons.allElementsBoundByIndex.map(\.label).joined(separator: " | "))
        XCTAssertTrue(share.isEnabled)
        share.tap()
        // The system share sheet (its own process on recent iOS) shows the shared item's options.
        let sheet = app.otherElements["ActivityListView"]
        let copy = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Copy"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 10) || app.buttons["Copy"].waitForExistence(timeout: 2) || copy.exists,
                      "the share sheet opened")
    }

    @MainActor
    func testAStoreCardMenuOffersItsShare() throws {
        let app = launch()
        let card = app.staticTexts["Market Hall"]
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.press(forDuration: 1.2)
        let share = app.buttons["Share store"]
        XCTAssertTrue(share.waitForExistence(timeout: 5), app.buttons.allElementsBoundByIndex.map(\.label).joined(separator: " | "))
        share.tap()
        // The share sheet opens from the menu item, with the card's link in its header.
        let payload = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "example.com", "example.com")
        let header = app.descendants(matching: .any).matching(payload).firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: 10), app.debugDescription)
        // The sheet shows only the shared link's host; the runner may not read the pasteboard, so the
        // exact URL is checked by the Swift tests of the ShareLink renderer.
        XCTAssertEqual(header.label, "example.com", [header.label, header.value as? String ?? ""].joined(separator: " "))
    }

    @MainActor
    func testTheNotesWebViewShowsItsFixedHTML() throws {
        let app = launch()
        let notes = app.webViews.firstMatch
        for _ in 0..<4 where !notes.exists { app.swipeUp() }
        XCTAssertTrue(notes.waitForExistence(timeout: 10), "the notes web view is on the screen")
        XCTAssertTrue(notes.staticTexts["Before you visit"].waitForExistence(timeout: 10),
                      notes.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " | "))
    }

    @MainActor
    func testTappingAMapMarkerRunsItsPress() throws {
        let app = launch()
        XCTAssertTrue(app.maps.firstMatch.waitForExistence(timeout: 10), "the store map is on the screen")
        // MapKit puts the markers in an annotation container beside the map node, not under it.
        let container = app.descendants(matching: .any).matching(identifier: "AnnotationContainer").firstMatch
        XCTAssertTrue(container.waitForExistence(timeout: 15), app.debugDescription)
        let marker = container.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "The Roastery")).firstMatch
        XCTAssertTrue(marker.waitForExistence(timeout: 15),
                      container.descendants(matching: .any).allElementsBoundByIndex.map(\.label).joined(separator: " | "))
        marker.tap()
        // The press wrote the tapped marker's name: the row shows exactly that store.
        let selected = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Selected on the map")).firstMatch
        XCTAssertTrue(selected.waitForExistence(timeout: 5), app.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " | "))
        let text = [selected.label, selected.value as? String ?? ""].joined(separator: " ")
            + " " + selected.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " ")
        XCTAssertTrue(text.contains("The Roastery"), "selected row: \(text)")
        XCTAssertFalse(text.contains("Market Hall") || text.contains("Harbour Street"), "selected row: \(text)")
    }
}
