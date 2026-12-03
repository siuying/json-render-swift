import XCTest

/// Real input on JSON-rendered navigation: a sheet (its content, a field in it, a confirmation from
/// it, swiping it away), the tab bar, a navigation link and the back button, and a sidebar on a
/// compact width. Each test launches the app with a screen spec (`JSONRENDER_SCREEN_FIXTURE`) whose
/// texts show the state the test checks.
final class NavigationUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    private func launch(_ spec: [String: Any]) throws -> XCUIApplication {
        let app = XCUIApplication()
        let data = try JSONSerialization.data(withJSONObject: spec)
        app.launchEnvironment["JSONRENDER_SCREEN_FIXTURE"] = String(decoding: data, as: UTF8.self)
        app.launch()
        return app
    }

    private func text(_ content: String) -> [String: Any] {
        ["type": "Text", "props": ["content": ["$template": content]], "children": []]
    }

    @MainActor
    private func screenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func waitFor(_ element: XCUIElement, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(
            element.waitForExistence(timeout: 10),
            "\(element) not found among: " + app.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " | "),
            file: file, line: line
        )
    }

    /// Remote `Image`s the image policy refuses show their failure state, read by VoiceOver with
    /// the element's `accessibilityLabel`: the `systemName` fallback, and the `photo` placeholder
    /// when there is no fallback. The URLs are refused before any request, so no network is used.
    @MainActor
    func testRefusedRemoteImagesShowTheirLabelledFallback() throws {
        let app = try launch([
            "root": "root",
            "elements": [
                "root": ["type": "VStack", "props": ["spacing": "lg"], "children": ["title", "fallback", "placeholder"]],
                "title": text("Remote images"),
                "fallback": ["type": "Image", "props": [
                    "url": "http://example.com/insecure.png", "systemName": "person.crop.circle.fill",
                    "frame": ["maxWidth": 96, "maxHeight": 96], "accessibilityLabel": "Refused avatar",
                ], "children": []],
                "placeholder": ["type": "Image", "props": [
                    "url": "file:///etc/hosts", "frame": ["maxWidth": 96, "maxHeight": 96],
                    "accessibilityLabel": "Refused photo",
                ], "children": []],
            ],
        ])
        waitFor(app.staticTexts["Remote images"], in: app)
        let labels = { app.images.allElementsBoundByIndex.map(\.label).joined(separator: " | ") }
        XCTAssertTrue(app.images["Refused avatar"].waitForExistence(timeout: 5), "images: \(labels())")
        XCTAssertTrue(app.images["Refused photo"].waitForExistence(timeout: 5), "images: \(labels())")
    }

    /// The sheet's content shows; a field in it takes typing; its button's confirmation is shown and
    /// confirming runs the action; swiping the sheet away writes `isPresented` back.
    @MainActor
    func testSheetContentInputConfirmationAndSwipeToDismiss() throws {
        let app = try launch([
            "root": "root",
            "elements": [
                "root": ["type": "VStack", "children": ["status", "open", "sheet"]],
                "status": text("root: sheet=${/ui/sheet} name=${/form/name} confirmed=${/confirmed}"),
                "open": ["type": "Button", "props": ["label": "Open sheet"], "on": ["press": ["action": "present", "params": ["sheet": "sheet"]]], "children": []],
                "sheet": ["type": "Sheet", "props": ["isPresented": ["$bindState": "/ui/sheet"], "title": "Edit"], "children": ["sheetStatus", "badge", "name", "confirm"]],
                "sheetStatus": text("sheet: name=${/form/name} confirmed=${/confirmed}"),
                "badge": ["type": "Badge", "props": ["label": "Screen badge"], "children": []],
                "name": ["type": "TextField", "props": ["label": "Name", "placeholder": "Your name", "value": ["$bindState": "/form/name"]], "children": []],
                "confirm": ["type": "Button", "props": ["label": "Confirm it"], "on": ["press": [
                    "action": "setState", "params": ["statePath": "/confirmed", "value": true],
                    "confirm": ["title": "Sure?", "message": "Really confirm"],
                ]], "children": []],
            ],
            "state": ["ui": ["sheet": false], "form": ["name": ""], "confirmed": false],
        ])
        waitFor(app.staticTexts["root: sheet=false name= confirmed=false"], in: app)
        app.buttons["Open sheet"].tap()

        // The sheet's content, with a screen-only component (the screen registry reaches it).
        waitFor(app.staticTexts["sheet: name= confirmed=false"], in: app)
        waitFor(app.staticTexts["Screen badge"], in: app)
        screenshot("sheet-content")

        let field = app.textFields["Your name"].exists ? app.textFields["Your name"] : app.textFields.firstMatch
        field.tap()
        field.typeText("Ada")
        waitFor(app.staticTexts["sheet: name=Ada confirmed=false"], in: app)

        app.buttons["Confirm it"].tap()
        let alert = app.alerts["Sure?"]
        waitFor(alert, in: app)
        screenshot("sheet-confirmation")
        alert.buttons["Confirm"].tap()
        waitFor(app.staticTexts["sheet: name=Ada confirmed=true"], in: app)

        // Swipe the sheet away (the first swipe may only dismiss the keyboard).
        let grabber = app.staticTexts["sheet: name=Ada confirmed=true"]
        for _ in 0..<3 where grabber.exists {
            app.navigationBars["Edit"].exists
                ? app.navigationBars["Edit"].swipeDown(velocity: .fast)
                : grabber.swipeDown(velocity: .fast)
        }
        waitFor(app.staticTexts["root: sheet=false name=Ada confirmed=true"], in: app)
        screenshot("sheet-dismissed")
    }

    /// Content SwiftUI re-hosts elsewhere works too: a toolbar menu's buttons run their actions, and
    /// a full-screen cover shows its content (with the screen components) and closes.
    @MainActor
    func testToolbarMenuAndFullScreenCover() throws {
        let app = try launch([
            "root": "stack",
            "elements": [
                "stack": ["type": "NavigationStack", "props": ["path": ["$bindState": "/nav/path"], "title": "Home"], "children": ["home", "toolbar"]],
                "home": ["type": "VStack", "children": ["homeText", "cover"]],
                "homeText": text("home: done=${/done} cover=${/ui/cover}"),
                "toolbar": ["type": "ToolbarItem", "props": ["placement": "trailing"], "children": ["menu"]],
                "menu": ["type": "Menu", "props": ["label": "More", "systemImage": "ellipsis.circle"], "children": ["markDone", "showCover"]],
                "markDone": ["type": "Button", "props": ["label": "Mark done"], "on": ["press": ["action": "setState", "params": ["statePath": "/done", "value": true]]], "children": []],
                "showCover": ["type": "Button", "props": ["label": "Show cover"], "on": ["press": ["action": "present", "params": ["sheet": "cover"]]], "children": []],
                "cover": ["type": "Sheet", "props": ["isPresented": ["$bindState": "/ui/cover"], "style": "fullScreenCover", "title": "Cover"], "children": ["coverText", "coverBadge", "close"]],
                "coverText": text("cover: done=${/done}"),
                "coverBadge": ["type": "Badge", "props": ["label": "Cover badge"], "children": []],
                "close": ["type": "Button", "props": ["label": "Close cover"], "on": ["press": ["action": "dismiss"]], "children": []],
            ],
            "state": ["nav": ["path": []], "ui": ["cover": false], "done": false],
        ])
        waitFor(app.staticTexts["home: done=false cover=false"], in: app)
        let more = app.navigationBars.buttons["More"]
        waitFor(more, in: app)
        more.tap()
        waitFor(app.buttons["Mark done"], in: app)
        app.buttons["Mark done"].tap()
        waitFor(app.staticTexts["home: done=true cover=false"], in: app)
        more.tap()
        waitFor(app.buttons["Show cover"], in: app)
        app.buttons["Show cover"].tap()
        waitFor(app.staticTexts["cover: done=true"], in: app)
        waitFor(app.staticTexts["Cover badge"], in: app)
        screenshot("full-screen-cover")
        app.buttons["Close cover"].tap()
        waitFor(app.staticTexts["home: done=true cover=false"], in: app)
    }

    /// Tapping a tab in the tab bar shows it and writes the selection.
    @MainActor
    func testTabBarTapSelectsATab() throws {
        let app = try launch([
            "root": "tabs",
            "elements": [
                "tabs": ["type": "TabView", "props": ["selection": ["$bindState": "/nav/tab"]], "children": ["one", "two"]],
                "one": ["type": "Tab", "props": ["title": "One", "systemImage": "1.circle", "value": "one"], "children": ["oneText"]],
                "oneText": text("first tab, selection=${/nav/tab}"),
                "two": ["type": "Tab", "props": ["title": "Two", "systemImage": "2.circle", "value": "two"], "children": ["twoText"]],
                "twoText": text("second tab, selection=${/nav/tab}"),
            ],
            "state": ["nav": ["tab": "one"]],
        ])
        waitFor(app.staticTexts["first tab, selection=one"], in: app)
        app.tabBars.buttons["Two"].tap()
        waitFor(app.staticTexts["second tab, selection=two"], in: app)
        app.tabBars.buttons["One"].tap()
        waitFor(app.staticTexts["first tab, selection=one"], in: app)
    }

    /// Tapping a navigation link row pushes its route with the row's params; the back button pops it.
    @MainActor
    func testLinkTapPushesAndBackPops() throws {
        let app = try launch([
            "root": "stack",
            "elements": [
                "stack": ["type": "NavigationStack", "props": ["path": ["$bindState": "/nav/path"], "title": "People"], "children": ["home", "detail"]],
                "home": ["type": "VStack", "children": ["homeStatus", "rows"]],
                "homeStatus": text("entries=${/nav/path/0/params/id}|"),
                "rows": ["type": "VStack", "repeat": ["statePath": "/items", "key": "id"], "children": ["link"]],
                "link": ["type": "NavigationLink", "props": ["route": "detail", "label": ["$item": "name"], "params": ["id": ["$item": "id"]]], "children": []],
                "detail": ["type": "NavigationDestination", "props": ["route": "detail", "title": "Detail"], "children": ["detailText"]],
                "detailText": text("detail of ${params/id}"),
            ],
            "state": ["nav": ["path": []], "items": [["id": "a", "name": "Alpha"], ["id": "b", "name": "Beta"]]],
        ])
        waitFor(app.staticTexts["entries=|"], in: app)
        app.buttons["Beta"].tap()
        waitFor(app.staticTexts["detail of b"], in: app)
        app.navigationBars["Detail"].buttons.element(boundBy: 0).tap()
        waitFor(app.staticTexts["entries=|"], in: app)
    }

    /// On an iPhone the split view collapses into a stack: selecting a sidebar row shows the detail
    /// for it.
    @MainActor
    func testSidebarSelectionOpensTheDetailOnACompactWidth() throws {
        let app = try launch([
            "root": "split",
            "elements": [
                "split": ["type": "NavigationSplitView", "children": ["sidebar", "detail"]],
                "sidebar": ["type": "List", "props": ["selection": ["$bindState": "/ui/selectedId"]], "repeat": ["statePath": "/contacts", "key": "id"], "children": ["row"]],
                "row": ["type": "Label", "props": ["title": ["$item": "name"], "systemImage": "person.crop.circle"], "children": []],
                "detail": ["type": "VStack", "children": ["detailText"]],
                "detailText": text("detail for ${/ui/selectedId}"),
            ],
            "state": ["ui": ["selectedId": NSNull()], "contacts": [["id": "c1", "name": "Ada Park"], ["id": "c2", "name": "Ben Ortiz"]]],
        ])
        let row = app.staticTexts["Ben Ortiz"]
        waitFor(row, in: app)
        row.tap()
        waitFor(app.staticTexts["detail for c2"], in: app)
        screenshot("sidebar-detail")
    }

    /// A tab hidden until a button in the first tab unlocks it appears in the tab bar, and tapping
    /// it shows it.
    @MainActor
    func testAHiddenTabAppearsOnceUnlocked() throws {
        let app = try launch([
            "root": "tabs",
            "elements": [
                "tabs": ["type": "TabView", "props": ["selection": ["$bindState": "/nav/tab"]], "children": ["one", "two"]],
                "one": ["type": "Tab", "props": ["title": "One", "systemImage": "1.circle", "value": "one"], "children": ["oneBody"]],
                "oneBody": ["type": "VStack", "children": ["oneText", "unlock"]],
                "oneText": text("first tab, unlocked=${/unlocked}"),
                "unlock": ["type": "Button", "props": ["label": "Unlock"], "on": ["press": ["action": "setState", "params": ["statePath": "/unlocked", "value": true]]], "children": []],
                "two": ["type": "Tab", "props": ["title": "Two", "systemImage": "2.circle", "value": "two"], "visible": ["$state": "/unlocked"], "children": ["twoText"]],
                "twoText": text("second tab, selection=${/nav/tab}"),
            ],
            "state": ["nav": ["tab": "one"], "unlocked": false],
        ])
        waitFor(app.staticTexts["first tab, unlocked=false"], in: app)
        XCTAssertFalse(app.tabBars.buttons["Two"].exists)
        app.buttons["Unlock"].tap()
        waitFor(app.staticTexts["first tab, unlocked=true"], in: app)
        waitFor(app.tabBars.buttons["Two"], in: app)
        screenshot("tab-unlocked")
        app.tabBars.buttons["Two"].tap()
        waitFor(app.staticTexts["second tab, selection=two"], in: app)
    }

    /// The selection already names a hidden tab (the first visible one shows meanwhile); once a
    /// button unlocks it, the tab view shows it, as the session does.
    @MainActor
    func testASelectedHiddenTabShowsOnceUnlocked() throws {
        let app = try launch([
            "root": "tabs",
            "elements": [
                "tabs": ["type": "TabView", "props": ["selection": ["$bindState": "/nav/tab"]], "children": ["one", "two"]],
                "one": ["type": "Tab", "props": ["title": "One", "systemImage": "1.circle", "value": "one"], "children": ["oneBody"]],
                "oneBody": ["type": "VStack", "children": ["oneText", "unlock"]],
                "oneText": text("first tab, selection=${/nav/tab}"),
                "unlock": ["type": "Button", "props": ["label": "Unlock"], "on": ["press": ["action": "setState", "params": ["statePath": "/unlocked", "value": true]]], "children": []],
                "two": ["type": "Tab", "props": ["title": "Two", "systemImage": "2.circle", "value": "two"], "visible": ["$state": "/unlocked"], "children": ["twoText"]],
                "twoText": text("second tab, selection=${/nav/tab}"),
            ],
            "state": ["nav": ["tab": "two"], "unlocked": false],
        ])
        waitFor(app.staticTexts["first tab, selection=two"], in: app)
        app.buttons["Unlock"].tap()
        waitFor(app.staticTexts["second tab, selection=two"], in: app)
        XCTAssertTrue(app.tabBars.buttons["Two"].isSelected)
    }

    /// One button presents a sheet and then asks to confirm a write: the confirmation shows over the
    /// sheet, confirming runs the write, and the sheet stays open.
    @MainActor
    func testAConfirmationAskedForAsASheetOpensRunsInTheSheet() throws {
        let app = try launch([
            "root": "root",
            "elements": [
                "root": ["type": "VStack", "children": ["status", "go", "sheet"]],
                "status": text("root: sheet=${/ui/sheet} confirmed=${/confirmed}"),
                "go": ["type": "Button", "props": ["label": "Edit and confirm"], "on": ["press": [
                    ["action": "present", "params": ["sheet": "sheet"]],
                    ["action": "setState", "params": ["statePath": "/confirmed", "value": true], "confirm": ["title": "Sure?", "message": "Really confirm"]],
                ]], "children": []],
                "sheet": ["type": "Sheet", "props": ["isPresented": ["$bindState": "/ui/sheet"], "title": "Edit"], "children": ["sheetStatus"]],
                "sheetStatus": text("sheet: confirmed=${/confirmed}"),
            ],
            "state": ["ui": ["sheet": false], "confirmed": false],
        ])
        waitFor(app.staticTexts["root: sheet=false confirmed=false"], in: app)
        app.buttons["Edit and confirm"].tap()
        let alert = app.alerts["Sure?"]
        waitFor(alert, in: app)
        waitFor(app.staticTexts["sheet: confirmed=false"], in: app)
        screenshot("confirmation-over-opening-sheet")
        alert.buttons["Confirm"].tap()
        waitFor(app.staticTexts["sheet: confirmed=true"], in: app)
        XCTAssertTrue(app.navigationBars["Edit"].exists, "the sheet stays open")
    }

    /// A full-screen cover presented from a sheet shows the session's dialogs: an alert from a
    /// button in the cover appears over it, and a confirmation from it runs its write once confirmed.
    /// (The cover takes the sheet under it off screen; the dialogs come from the topmost presenter.)
    @MainActor
    func testDialogsFromAFullScreenCoverOverASheet() throws {
        let app = try launch([
            "root": "root",
            "elements": [
                "root": ["type": "VStack", "children": ["status", "open", "sheet"]],
                "status": text("root: sheet=${/ui/sheet} confirmed=${/confirmed}"),
                "open": ["type": "Button", "props": ["label": "Open sheet"], "on": ["press": ["action": "present", "params": ["sheet": "sheet"]]], "children": []],
                "sheet": ["type": "Sheet", "props": ["isPresented": ["$bindState": "/ui/sheet"], "title": "Sheet"], "children": ["sheetStatus", "showCover", "cover"]],
                "sheetStatus": text("sheet: cover=${/ui/cover}"),
                "showCover": ["type": "Button", "props": ["label": "Show cover"], "on": ["press": ["action": "present", "params": ["sheet": "cover"]]], "children": []],
                "cover": ["type": "Sheet", "props": ["isPresented": ["$bindState": "/ui/cover"], "style": "fullScreenCover", "title": "Cover"], "children": ["coverStatus", "alert", "write", "closeCover"]],
                "coverStatus": text("cover: confirmed=${/confirmed}"),
                "alert": ["type": "Button", "props": ["label": "Show alert"], "on": ["press": [
                    "action": "showAlert", "params": ["title": "Hello from the cover", "message": "Over a cover over a sheet"],
                ]], "children": []],
                "write": ["type": "Button", "props": ["label": "Confirm write"], "on": ["press": [
                    "action": "setState", "params": ["statePath": "/confirmed", "value": true],
                    "confirm": ["title": "Write it?", "message": "Sets confirmed"],
                ]], "children": []],
                "closeCover": ["type": "Button", "props": ["label": "Close cover"], "on": ["press": ["action": "dismiss"]], "children": []],
            ],
            "state": ["ui": ["sheet": false, "cover": false], "confirmed": false],
        ])
        waitFor(app.staticTexts["root: sheet=false confirmed=false"], in: app)
        app.buttons["Open sheet"].tap()
        waitFor(app.staticTexts["sheet: cover=false"], in: app)
        app.buttons["Show cover"].tap()
        waitFor(app.staticTexts["cover: confirmed=false"], in: app)

        // An alert from the cover.
        app.buttons["Show alert"].tap()
        let alert = app.alerts["Hello from the cover"]
        waitFor(alert, in: app)
        XCTAssertTrue(alert.staticTexts["Over a cover over a sheet"].exists)
        screenshot("alert-over-cover-over-sheet")
        alert.buttons["OK"].tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: alert)
        waitForExpectations(timeout: 10)

        // A confirmation from the cover: confirming runs the write.
        app.buttons["Confirm write"].tap()
        let confirmation = app.alerts["Write it?"]
        waitFor(confirmation, in: app)
        confirmation.buttons["Confirm"].tap()
        waitFor(app.staticTexts["cover: confirmed=true"], in: app)

        // The cover closes back onto the sheet.
        app.buttons["Close cover"].tap()
        waitFor(app.staticTexts["sheet: cover=false"], in: app)
    }

    /// The back gesture from the screen's left edge pops it and writes the path back.
    @MainActor
    func testEdgeSwipeBackPops() throws {
        let app = try launch([
            "root": "stack",
            "elements": [
                "stack": ["type": "NavigationStack", "props": ["path": ["$bindState": "/nav/path"], "title": "People"], "children": ["home", "detail"]],
                "home": ["type": "VStack", "children": ["homeStatus", "link"]],
                "homeStatus": text("entries=${/nav/path/0/params/id}|"),
                "link": ["type": "NavigationLink", "props": ["route": "detail", "label": "Open Beta", "params": ["id": "b"]], "children": []],
                "detail": ["type": "NavigationDestination", "props": ["route": "detail", "title": "Detail"], "children": ["detailText"]],
                "detailText": text("detail of ${params/id}"),
            ],
            "state": ["nav": ["path": []]],
        ])
        waitFor(app.staticTexts["entries=|"], in: app)
        app.buttons["Open Beta"].tap()
        waitFor(app.staticTexts["detail of b"], in: app)
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.5))
        edge.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)))
        waitFor(app.staticTexts["entries=|"], in: app)
        XCTAssertFalse(app.staticTexts["detail of b"].exists)
        // And a second push and back still work.
        app.buttons["Open Beta"].tap()
        waitFor(app.staticTexts["detail of b"], in: app)
        app.navigationBars["Detail"].buttons.element(boundBy: 0).tap()
        waitFor(app.staticTexts["entries=|"], in: app)
    }

    /// Holding a NavigationLink in a selectable List runs the link's longPress only: nothing is
    /// pushed or selected, and the tap ending the hold doesn't press the row.
    @MainActor
    func testHeldLinkInASelectableListRunsOnlyItsLongPress() throws {
        let app = try launch([
            "root": "stack",
            "state": [
                "nav": ["path": [] as [Any]], "ui": ["selected": NSNull(), "status": "idle"],
                "rows": [["id": "a", "title": "Alpha"], ["id": "b", "title": "Beta"]],
            ],
            "elements": [
                "stack": ["type": "NavigationStack", "props": ["path": ["$bindState": "/nav/path"], "title": "Links"], "children": ["list", "detail"]],
                "list": ["type": "List", "props": ["selection": ["$bindState": "/ui/selected"]], "children": ["status-row", "rows"],
                         "on": ["press": ["action": "setState", "params": ["statePath": "/ui/status", "value": "row pressed"]]]],
                "status-row": text("Status: ${/ui/status}, selected: ${/ui/selected}"),
                "rows": ["type": "Section", "props": [:], "repeat": ["statePath": "/rows", "key": "id"], "children": ["link"]],
                "link": ["type": "NavigationLink", "props": ["route": "detail", "label": ["$item": "title"]], "children": [],
                         "on": ["longPress": ["action": "setState", "params": ["statePath": "/ui/status", "value": ["$template": "held ${title}"]]]]],
                "detail": ["type": "NavigationDestination", "props": ["route": "detail", "title": "Detail"], "children": ["detail-text"]],
                "detail-text": text("Detail screen"),
            ],
        ])
        let beta = app.buttons["Beta"].firstMatch
        waitFor(beta, in: app)
        beta.press(forDuration: 1.5)
        // The status row is part of a pressable row, so it reads as a button's label.
        let held = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Status: held Beta")).firstMatch
        waitFor(held, in: app)
        XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "row pressed")).firstMatch.exists,
                       "the tap ending the hold doesn't press the row")
        XCTAssertFalse(app.staticTexts["Detail screen"].exists, "nothing is pushed")
    }

    /// A full swipe on a row whose trailing group turns full swipe off through state doesn't run the
    /// list's Delete; swiping only reveals the buttons.
    @MainActor
    func testStateBoundFullSwipePolicyIsHonoured() throws {
        let app = try launch([
            "root": "list",
            "state": [
                "ui": ["fullSwipe": false, "edge": "trailing", "status": "idle"],
                "rows": [["id": "a", "title": "Alpha"], ["id": "b", "title": "Beta"]],
            ],
            "elements": [
                "list": ["type": "List", "props": [:], "children": ["status-row", "rows"],
                         "on": ["delete": ["action": "setState", "params": ["statePath": "/ui/status", "value": "deleted"]]]],
                "status-row": text("Status: ${/ui/status}"),
                "rows": ["type": "Section", "props": [:], "repeat": ["statePath": "/rows", "key": "id"], "children": ["row"]],
                "row": ["type": "HStack", "props": [:], "children": ["title", "swipe"]],
                "title": ["type": "Text", "props": ["content": ["$item": "title"]], "children": []],
                "swipe": ["type": "SwipeActions", "props": ["edge": ["$state": "/ui/edge"], "allowsFullSwipe": ["$state": "/ui/fullSwipe"]], "children": ["flag"]],
                "flag": ["type": "Button", "props": ["label": "Flag", "tint": "warning"], "children": [],
                         "on": ["press": ["action": "setState", "params": ["statePath": "/ui/status", "value": "flagged"]]]],
            ],
        ])
        let alpha = app.cells.containing(.staticText, identifier: "Alpha").firstMatch
        waitFor(alpha, in: app)
        // Drag from the trailing edge across the whole row, fast: a full swipe.
        let start = alpha.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5))
        let end = alpha.coordinate(withNormalizedOffset: CGVector(dx: -0.6, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
        waitFor(app.buttons["Delete"], in: app)
        XCTAssertTrue(app.staticTexts["Status: idle"].exists, "a full swipe doesn't delete when the policy is off")
        XCTAssertTrue(app.buttons["Flag"].exists, "the row's buttons show beside Delete")
    }

    /// A Card's context menu inside stacks of a pushed-free NavigationStack opens and runs its item
    /// with the card's repeat item; the containers around it have no menu of their own.
    @MainActor
    func testCardContextMenuInsideStacksOpens() throws {
        let app = try launch([
            "root": "stack",
            "state": ["nav": ["path": [] as [Any]], "ui": ["status": "idle"], "cards": [["id": "a", "title": "First card"], ["id": "b", "title": "Second card"]]],
            "elements": [
                "stack": ["type": "NavigationStack", "props": ["path": ["$bindState": "/nav/path"], "title": "Cards"], "children": ["scroll"]],
                "scroll": ["type": "ScrollView", "props": [:], "children": ["content"]],
                "content": ["type": "VStack", "props": ["padding": "lg", "spacing": "md"], "children": ["status", "cards"]],
                "status": text("Status: ${/ui/status}"),
                "cards": ["type": "VStack", "props": ["spacing": "md"], "repeat": ["statePath": "/cards", "key": "id"], "children": ["card"]],
                "card": ["type": "Card", "props": [:], "children": ["card-title", "card-menu"]],
                "card-title": ["type": "Text", "props": ["content": ["$item": "title"]], "children": []],
                "card-menu": ["type": "ContextMenu", "props": [:], "children": ["card-share"]],
                "card-share": ["type": "Button", "props": ["label": "Share card", "systemImage": "square.and.arrow.up"], "children": [],
                               "on": ["press": ["action": "setState", "params": ["statePath": "/ui/status", "value": ["$template": "shared ${title}"]]]]],
            ],
        ])
        let second = app.staticTexts["Second card"]
        waitFor(second, in: app)
        second.press(forDuration: 1.2)
        let share = app.buttons["Share card"]
        waitFor(share, in: app)
        share.tap()
        waitFor(app.staticTexts["Status: shared Second card"], in: app)
    }
}
