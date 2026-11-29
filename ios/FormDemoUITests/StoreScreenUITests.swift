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

    @MainActor
    func testTheSegmentedFilterHidesOtherStores() throws {
        let app = launch()
        XCTAssertTrue(app.staticTexts["Harbour Street"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Show"].exists, "a segmented filter outside a Form has no title")

        // The icon segments are read by their option labels.
        let roasteries = app.buttons["Roasteries"]
        XCTAssertTrue(roasteries.waitForExistence(timeout: 5), app.buttons.allElementsBoundByIndex.map(\.label).joined(separator: " | "))
        roasteries.tap()
        XCTAssertTrue(app.staticTexts["The Roastery"].waitForExistence(timeout: 5))
        let gone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.staticTexts["Harbour Street"])
        wait(for: [gone], timeout: 5)

        app.buttons["All"].tap()
        XCTAssertTrue(app.staticTexts["Harbour Street"].waitForExistence(timeout: 5))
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
        XCTAssertTrue(app.buttons["Share store"].waitForExistence(timeout: 5),
                      app.buttons.allElementsBoundByIndex.map(\.label).joined(separator: " | "))
    }
}
