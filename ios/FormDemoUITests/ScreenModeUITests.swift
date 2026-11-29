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

    /// Launches the Screens mode replaying `jsonl` (`JSONRENDER_REPLAY_JSONL`), which then fails
    /// with `failure` if given.
    @MainActor
    private func launchReplaying(_ jsonl: String, failure: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-mode", "screen"]
        app.launchEnvironment["JSONRENDER_REPLAY_JSONL"] = jsonl
        if let failure { app.launchEnvironment["JSONRENDER_REPLAY_FAILURE"] = failure }
        app.launch()
        return app
    }

    /// A stream whose root is a one-tab TabView, then a VStack (and, with `backToTabs`, the TabView
    /// again).
    private func rootSwitchingStream(backToTabs: Bool) -> String {
        var lines = [
            #"{"op":"add","path":"/root","value":"app"}"#,
            #"{"op":"add","path":"/elements/app","value":{"type":"TabView","children":["one","two"]}}"#,
            #"{"op":"add","path":"/elements/one","value":{"type":"Tab","props":{"title":"First","systemImage":"1.circle","value":"one"},"children":["hello"]}}"#,
            #"{"op":"add","path":"/elements/two","value":{"type":"Tab","props":{"title":"Second","systemImage":"2.circle","value":"two"},"children":["hello"]}}"#,
            #"{"op":"add","path":"/elements/hello","value":{"type":"Text","props":{"content":"Hello from the app"},"children":[]}}"#,
            #"{"op":"add","path":"/elements/plain","value":{"type":"VStack","children":["hello"]}}"#,
            #"{"op":"replace","path":"/root","value":"plain"}"#,
        ]
        if backToTabs { lines.append(#"{"op":"replace","path":"/root","value":"app"}"#) }
        return lines.joined(separator: "\n") + "\n"
    }

    /// A replay whose root goes TabView → VStack → TabView: the runner opened for the tab app
    /// stays open (the user never closed it) and ends running the tab app.
    @MainActor
    func testARootThatComesBackKeepsTheRunnerOpen() throws {
        let app = launchReplaying(rootSwitchingStream(backToTabs: true))
        waitFor(app.buttons["screen-runner-close"], in: app, timeout: 20)
        waitFor(app.staticTexts["TabView · running full screen"], in: app, timeout: 30)
        XCTAssertTrue(app.buttons["screen-runner-close"].exists, "the runner is still open")
        waitFor(app.tabBars.buttons["Second"], in: app)
        app.tabBars.buttons["Second"].tap()
        waitFor(app.staticTexts["Hello from the app"], in: app)
    }

    /// A replay that ends with a VStack root after a TabView: the runner stays open and shows the
    /// VStack in a stack, saying it isn't app structure; Close shows it in the workspace canvas.
    @MainActor
    func testARunnerWhoseRootStopsBeingAnAppShowsItUntilClosed() throws {
        let app = launchReplaying(rootSwitchingStream(backToTabs: false))
        waitFor(app.buttons["screen-runner-close"], in: app, timeout: 20)
        let status = text(containing: "not app structure", in: app)
        waitFor(status, in: app, timeout: 30)
        XCTAssertTrue(status.label.hasPrefix("VStack"), status.label)
        waitFor(app.staticTexts["Hello from the app"], in: app)
        XCTAssertFalse(app.tabBars.buttons["Second"].exists, "the tab app is gone")
        screenshot("runner-plain-root")

        app.buttons["screen-runner-close"].tap()
        let closed = NSPredicate(format: "exists == false")
        expectation(for: closed, evaluatedWith: app.buttons["screen-runner-close"])
        waitForExpectations(timeout: 10)
        waitFor(app.staticTexts["Hello from the app"], in: app)
        XCTAssertFalse(app.buttons["screen-run"].exists, "a screen without its own navigation renders in the canvas")
    }

    /// A stream that fails after its app root arrived: the error shows in the runner (not behind
    /// it), and dismissing it there hides it.
    @MainActor
    func testAStreamErrorShowsInTheRunner() throws {
        let app = launchReplaying(rootSwitchingStream(backToTabs: true), failure: "The response was cut off (max_tokens).")
        waitFor(app.buttons["screen-runner-close"], in: app, timeout: 20)
        let banner = app.otherElements["screen-runner-error"]
        waitFor(banner, in: app, timeout: 30)
        let message = banner.staticTexts["The response was cut off (max_tokens)."]
        XCTAssertTrue(message.exists)
        XCTAssertTrue(message.isHittable, "the error is on screen, in the runner")
        XCTAssertTrue(banner.staticTexts["Something went wrong"].exists)
        screenshot("runner-error")
        banner.buttons["Dismiss"].tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: banner)
        waitForExpectations(timeout: 10)
        XCTAssertTrue(app.buttons["screen-runner-close"].exists, "the runner stays open")
    }

    /// Validation issues of a screen running full screen show in the runner.
    @MainActor
    func testValidationIssuesShowInTheRunner() throws {
        let stream = [
            #"{"op":"add","path":"/root","value":"app"}"#,
            #"{"op":"add","path":"/elements/app","value":{"type":"TabView","children":["one"]}}"#,
            #"{"op":"add","path":"/elements/one","value":{"type":"Tab","props":{"title":"First","systemImage":"1.circle","value":"one"},"children":["launch"]}}"#,
            #"{"op":"add","path":"/elements/launch","value":{"type":"Button","props":{"label":"Launch"},"on":{"press":{"action":"launchRockets"}},"children":[]}}"#,
        ].joined(separator: "\n") + "\n"
        let app = launchReplaying(stream)
        waitFor(app.buttons["screen-runner-close"], in: app, timeout: 20)
        let banner = app.otherElements["screen-runner-issues"]
        waitFor(banner, in: app, timeout: 30)
        let title = banner.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "Spec validation")).firstMatch
        XCTAssertTrue(title.exists)
        XCTAssertTrue(title.isHittable, "the issues are on screen, in the runner")
        screenshot("runner-issues")
        banner.buttons["Show"].tap()
        waitFor(banner.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "launchRockets")).firstMatch, in: app)
    }

    /// The animated `delivery` example: the Toggle reveals the details card (its `transition`
    /// runs in an animated transaction) and hides it again; the Stepper's count updates.
    @MainActor
    func testDeliveryRevealsAndHidesTheDetailsCard() throws {
        let app = launch(["-mode", "screen", "-screen-example", "delivery"])
        waitFor(app.staticTexts["Order #1042"], in: app)
        let courier = text(containing: "Northwind Express", in: app)
        XCTAssertFalse(courier.exists)

        let toggle = app.switches["Show delivery details"]
        waitFor(toggle, in: app)
        // Tap the switch at the trailing end of the row, not its label.
        let flip = { toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap() }
        flip()
        XCTAssertEqual(toggle.value as? String, "1")
        waitFor(courier, in: app)
        screenshot("screens-delivery-details")

        flip()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: courier)
        waitForExpectations(timeout: 10)

        app.steppers.buttons["Increment"].firstMatch.tap()
        waitFor(app.staticTexts["3"], in: app)
    }

    /// The `mailbox` example: a leading swipe pins a row, a trailing swipe shows Delete and
    /// Archive (Archive removes the row), holding a row opens its context menu (its items follow
    /// the row's item), and holding Compose runs its `longPress`, not its `press`.
    @MainActor
    func testMailboxSwipeActionsContextMenuAndLongPress() throws {
        let app = launch(["-mode", "screen", "-screen-example", "mailbox"])
        waitFor(app.buttons["screen-runner-close"], in: app)
        waitFor(app.staticTexts["Lunch on Friday?"], in: app)
        let row = { (sender: String) in app.cells.containing(.staticText, identifier: sender).firstMatch }
        // The list's own Delete, beside the row's trailing Archive.
        row("Sam").swipeLeft()
        waitFor(app.buttons["Delete"], in: app)
        app.buttons["Delete"].tap()
        waitFor(app.staticTexts["Deleted Slides for the review"], in: app)

        row("Priya").swipeRight()
        let pin = app.buttons["Pin"]
        waitFor(pin, in: app)
        pin.tap()
        waitFor(app.staticTexts["Pinned Lunch on Friday?"], in: app)

        row("Billing").swipeLeft()
        // Archive carries an accessibilityLabel, which names the swipe button.
        let archive = app.buttons["Archive message"]
        waitFor(archive, in: app)
        XCTAssertTrue(app.buttons["Delete"].exists, "the list's Delete comes with the row's trailing buttons")
        screenshot("screens-mailbox-swipe")
        archive.tap()
        waitFor(app.staticTexts["Archived Your invoice is ready"], in: app)
        XCTAssertFalse(app.staticTexts["Billing"].exists)

        // Held on the sender, inside a nested stack of the row: the row's menu opens.
        app.staticTexts["Build bot"].press(forDuration: 1.2)
        let unpin = app.buttons["Unpin"]
        waitFor(unpin, in: app)
        XCTAssertTrue(app.buttons["Share"].exists)
        XCTAssertFalse(app.buttons["Pin"].exists, "a pinned row's menu offers Unpin only")
        screenshot("screens-mailbox-menu")
        unpin.tap()
        waitFor(app.staticTexts["Unpinned main is green again"], in: app)

        // A long hold runs longPress only, however long it lasts.
        let compose = app.buttons["Compose"].firstMatch
        compose.press(forDuration: 3)
        waitFor(app.staticTexts["New message from template"], in: app)
        XCTAssertFalse(app.staticTexts["New message"].exists, "the tap ending the hold runs nothing")

        // Held, then dragged off: press doesn't run, and the next tap is a new touch that does.
        compose.press(forDuration: 1, thenDragTo: app.staticTexts["Inbox"])
        waitFor(app.staticTexts["New message from template"], in: app)
        XCTAssertFalse(app.staticTexts["New message"].exists, "dragging off after a hold runs nothing")
        compose.tap()
        waitFor(app.staticTexts["New message"], in: app)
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
