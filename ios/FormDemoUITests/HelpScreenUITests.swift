import XCTest

/// The `help` example with real input: its `appear` loads the articles behind a spinner, each
/// article marks itself read as it appears (its New badge goes), its links are links, and the
/// feedback sheet's content runs disappear when the sheet is dismissed.
final class HelpScreenUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testAppearLoadsArticlesAndLinksAreLinks() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-mode", "screen", "-screen-example", "help"]
        app.launch()

        XCTAssertTrue(app.staticTexts["Help centre"].waitForExistence(timeout: 10))
        // Loaded by the screen's on.appear (the demo's loadArticles waits 0.7 s).
        XCTAssertTrue(app.staticTexts["Reset your password"].waitForExistence(timeout: 10),
                      app.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " | "))
        XCTAssertFalse(app.staticTexts["Loading articles"].exists, "the spinner goes once the articles are in")

        // Each article on screen ran its own appear, which marks it read: no New badge is left on them.
        let badges = NSPredicate(format: "label == %@", "New")
        let deadline = Date().addingTimeInterval(5)
        while app.staticTexts.matching(badges).count > 0, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        XCTAssertEqual(app.staticTexts.matching(badges).count, 0, "every article that appeared is marked read")

        // The links are read as links, not buttons. (Tapping one would leave the app.)
        XCTAssertTrue(app.links["Terms of service"].waitForExistence(timeout: 5))
        app.swipeUp()
        XCTAssertTrue(app.links["Email support"].waitForExistence(timeout: 5))

        // The feedback sheet's content appears when presented and disappears when dismissed.
        app.buttons["Send feedback"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Thanks for helping us improve."].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Feedback sheet closed"].exists, "its disappear hasn't run while it shows")
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Feedback sheet closed"].waitForExistence(timeout: 5), "its disappear ran")

        // Tapping an article runs its press: the last opened row shows its title.
        app.swipeDown()
        app.staticTexts["Change your plan"].firstMatch.tap()
        let lastOpened = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Last opened")).firstMatch
        XCTAssertTrue(lastOpened.waitForExistence(timeout: 5),
                      app.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " | "))
    }
}
