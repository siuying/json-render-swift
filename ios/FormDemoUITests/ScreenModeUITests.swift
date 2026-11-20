import XCTest

/// The Screens mode with real input: the Screens tab, a bundled example with pagination and the
/// action log, a recorded stream replayed inline, and apps that bring their own navigation running
/// full screen (tabs, push and back, a sheet with a field, a confirmation, submit reaching the log).
final class ScreenModeUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    private func launch(_ arguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        return app
    }

    @MainActor
    private func screenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func waitFor(_ element: XCUIElement, in app: XCUIApplication, timeout: TimeInterval = 10,
                         file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(
            element.waitForExistence(timeout: timeout),
            "\(element) not found among: " + app.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " | "),
            file: file, line: line
        )
    }

    @MainActor
    private func text(containing fragment: String, in app: XCUIApplication) -> XCUIElement {
        app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", fragment)).firstMatch
    }

    /// The Screens tab's empty state, an example from its Examples menu, pagination as the feed's
    /// last row appears, and the `loadMore` calls in the Log tab.
    @MainActor
    func testScreensTabExampleLoadMoreAndLog() throws {
        let app = launch()
        app.tabBars.buttons["Screens"].tap()
        waitFor(app.staticTexts["Describe a screen"], in: app)
        screenshot("screens-empty")

        app.buttons["Examples"].firstMatch.tap()
        let feed = app.buttons["Feed (load more)"]
        waitFor(feed, in: app)
        feed.tap()
        waitFor(app.staticTexts["Team feed"], in: app)
        // Loaded pages repeat the first posts with new keys: a second "Shipped the new…" post.
        app.swipeUp()
        waitFor(text(containing: "Shipped the new onboarding", in: app), in: app)
        screenshot("screens-feed")

        app.buttons["Log"].tap()
        waitFor(app.staticTexts["loadMore"], in: app)
        waitFor(text(containing: "items in /feed/posts (page 2 of 4)", in: app), in: app)
        screenshot("screens-log")
    }

    /// A recorded stream replays through the compiler into the workspace canvas (a screen without
    /// its own navigation), and its JSONL shows in the JSONL tab.
    @MainActor
    func testReplayBuildsTheDashboardInline() throws {
        let app = launch(["-mode", "screen"])
        let replay = app.buttons["Replay stream"]
        waitFor(replay, in: app)
        replay.tap()
        waitFor(app.staticTexts["Revenue by region"], in: app, timeout: 30)
        let status = text(containing: "Replaying stream", in: app)
        let deadline = Date().addingTimeInterval(30)
        while status.exists, Date() < deadline { usleep(200_000) }
        XCTAssertFalse(status.exists, "the replay finishes")
        XCTAssertTrue(app.staticTexts["Orders"].exists)
        XCTAssertFalse(app.buttons["screen-runner-close"].exists, "a screen without its own navigation stays inline")
        app.buttons["JSONL"].tap()
        waitFor(text(containing: "PATCHES", in: app), in: app)
    }

    /// A replayed tab app runs full screen: tab switches, a push and the back button, a tab
    /// selected by an action, a sheet with a field whose Save submits (the log gets it) and
    /// dismisses it; closing the runner leaves the "Run full screen" card.
    @MainActor
    func testReplayedTabAppRunsFullScreen() throws {
        let app = launch(["-mode", "screen"])
        let examples = app.navigationBars.buttons["Examples"]
        waitFor(examples, in: app)
        examples.tap()
        app.buttons["Replay tabbed app"].tap()

        // The runner opens once the TabView root has streamed in; wait for the end of the stream.
        waitFor(app.buttons["screen-runner-close"], in: app, timeout: 20)
        waitFor(app.staticTexts["TabView · running full screen"], in: app, timeout: 40)
        screenshot("tabbed-app-running")

        // Tab switch, push, back.
        app.tabBars.buttons["Library"].tap()
        let reading = app.staticTexts["Reading"]
        waitFor(reading, in: app)
        reading.tap()
        waitFor(app.staticTexts["3 items on this shelf"], in: app)
        app.navigationBars["Reading"].buttons.element(boundBy: 0).tap()
        waitFor(reading, in: app)
        XCTAssertFalse(app.staticTexts["3 items on this shelf"].exists)

        // selectTab from a button.
        app.tabBars.buttons["Profile"].tap()
        let backHome = app.buttons["Back to Home"]
        waitFor(backHome, in: app)
        backHome.tap()
        let article = app.staticTexts["Designing for small screens"]
        waitFor(article, in: app)

        // Open the sheet, type, save: submit reaches the log, onSuccess dismisses the sheet.
        // (The sheet's "New note" title doesn't show: an untitled Form inside it sets an empty
        // navigation title. So the test finds the sheet by its toolbar buttons.)
        app.navigationBars.buttons["Write"].tap()
        let cancel = app.buttons["Cancel"]
        waitFor(cancel, in: app)
        // The sheet's field (the workspace's prompt field is under the full-screen cover).
        let note = NSPredicate(format: "placeholderValue == %@", "Note")
        let field = app.textViews.matching(note).firstMatch.exists
            ? app.textViews.matching(note).firstMatch : app.textFields.matching(note).firstMatch
        waitFor(field, in: app)
        field.tap()
        field.typeText("Hello from UI tests")
        screenshot("tabbed-app-sheet")
        app.buttons["Save"].tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: cancel)
        waitForExpectations(timeout: 10)

        let log = app.buttons["screen-runner-log"]
        XCTAssertEqual(log.value as? String, "1 actions")
        log.tap()
        waitFor(app.staticTexts["submit"], in: app)
        waitFor(text(containing: "Hello from UI tests", in: app), in: app)
        screenshot("tabbed-app-log")
        app.buttons["Done"].tap()

        app.buttons["screen-runner-close"].tap()
        waitFor(app.buttons["screen-run"], in: app)
        screenshot("tabbed-app-closed")
        app.buttons["screen-run"].tap()
        waitFor(app.buttons["screen-runner-close"], in: app)
    }

    /// A bundled stack app (`-screen-example`): push from a link, edit a field on the pushed screen,
    /// Save submits and pops; a confirmed sign out reaches the log too.
    @MainActor
    func testSettingsFlowPushEditSubmitAndConfirm() throws {
        let app = launch(["-mode", "screen", "-screen-example", "settings-flow"])
        waitFor(app.buttons["screen-runner-close"], in: app)
        let account = app.buttons["Account"]
        waitFor(account, in: app)
        account.tap()
        // (The pushed screen's "Account" title doesn't show: its untitled Form sets an empty
        // navigation title. So the test finds the screen by its fields.)
        let save = app.buttons["Save"]
        waitFor(save, in: app)
        let name = app.textFields.matching(NSPredicate(format: "placeholderValue == %@", "Name")).firstMatch
        name.tap()
        name.typeText(" Lee")
        save.tap()
        // Save submits, then pops back to the list.
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: save)
        waitForExpectations(timeout: 10)

        app.buttons["Sign out"].tap()
        let alert = app.alerts["Sign out?"]
        waitFor(alert, in: app)
        alert.buttons["Confirm"].tap()

        let log = app.buttons["screen-runner-log"]
        let two = NSPredicate(format: "value == %@", "2 actions")
        expectation(for: two, evaluatedWith: log)
        waitForExpectations(timeout: 10)
        log.tap()
        waitFor(app.staticTexts["signOut"], in: app)
        waitFor(app.staticTexts["submit"], in: app)
        waitFor(text(containing: "Sam Lee", in: app), in: app)
    }
}
