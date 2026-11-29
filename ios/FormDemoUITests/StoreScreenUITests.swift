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
}
