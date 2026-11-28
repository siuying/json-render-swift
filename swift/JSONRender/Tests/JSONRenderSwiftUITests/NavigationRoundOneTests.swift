import Foundation
import SwiftUI
import Testing
@testable import JSONRenderSwiftUI

/// Regressions from the first review of navigation (M3): submit scope, hostile numbers, path entry
/// identity, writers, host events, path budgets, watcher cascades, dismissal, the shown tab,
/// retained sheet fields, host interception, stale back callbacks and the spec digest.
@Suite("Navigation: review round one")
@MainActor
struct NavigationRoundOneTests {
    static let stack = InstancePath(keys: ["stack"])

    /// `stackSpec` with `detail`'s children replaced and `extra` elements added.
    static func stackSpec(path: JSONValue, detail: [String], extra: [String: JSONValue] = [:]) -> Spec {
        var elements = extra
        elements["detail"] = ["type": "NavigationDestination", "props": ["route": "detail"], "children": .array(detail.map(JSONValue.string))]
        return NavigationTests.stackSpec(path: path, extra: elements)
    }

    // MARK: 1. Default submit scope

    /// A `Form` is no validation boundary: in a sheet, a submit inside a `Form` validates the
    /// sheet's field beside the `Form` too.
    @Test func aFormInsideASheetIsNoBoundary() async {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["sheet"]],
            "sheet": ["type": "Sheet", "props": ["isPresented": ["$bindState": "/ui/sheet"]], "children": ["body"]],
            "body": ["type": "VStack", "children": ["outside", "form"]],
            "outside": PlainFormProbes.field("/form/outside", checks: [["type": "required", "message": "Required"]]),
            "form": ["type": "Form", "children": ["inside", "send"]],
            "inside": PlainFormProbes.field("/form/inside", checks: [["type": "required", "message": "Required"]]),
            "send": ["type": "Button", "props": ["label": "Send"], "on": ["press": ["action": "submit"]]],
        ], state: ["ui": ["sheet": true], "form": ["outside": "", "inside": "x"]]), screenSemantics: true)
        var sent = 0
        session.actions.register("submit") { _, _ in sent += 1 }
        await session.emit("press", from: "send")
        #expect(sent == 0, "the empty field beside the Form blocks the submit")
        #expect(Set(session.submitFields(trigger: InstancePath(keys: ["root", "sheet", "body", "form", "send"]), scope: nil).map(\.key)) == ["outside", "inside"])
        // An explicit scope still names a Form.
        #expect(session.submitFields(trigger: InstancePath(keys: ["root", "sheet", "body", "form", "send"]), scope: "form").map(\.key) == ["inside"])
    }

    /// A split-view column is a boundary: the detail's submit leaves the sidebar's fields alone.
    @Test func aSplitViewColumnIsABoundary() {
        let session = FormSession(spec: screenSpec([
            "split": ["type": "NavigationSplitView", "children": ["side", "main"]],
            "side": ["type": "VStack", "children": ["sideField"]],
            "sideField": PlainFormProbes.field("/form/side", checks: [["type": "required", "message": "Required"]]),
            "main": ["type": "VStack", "children": ["mainField", "send"]],
            "mainField": PlainFormProbes.field("/form/main", checks: [["type": "required", "message": "Required"]]),
            "send": ["type": "Button", "props": ["label": "Send"], "on": ["press": ["action": "submit"]]],
        ], root: "split", state: ["form": ["side": "", "main": ""]]), screenSemantics: true)
        #expect(session.submitFields(trigger: InstancePath(keys: ["split", "main", "send"]), scope: nil).map(\.key) == ["mainField"])
        #expect(Set(session.submitFields(trigger: nil, scope: nil).map(\.key)) == ["sideField", "mainField"])
    }

    // MARK: 2. Hostile numbers

    /// `pop`'s count must be a whole number of at least one that converts to an integer; anything
    /// else (huge, fractional, negative, not a number) is a `NavigationError`, never a trap.
    @Test(arguments: [
        JSONValue.number(1e100), .number(-1e100), .number(0), .number(-1), .number(1.5), .number(.infinity), .number(-.infinity),
        .number(.nan), .number(9.3e18), .string("2"), .bool(true), ["n": 1],
    ])
    func hostilePopCountsAreRefused(_ count: JSONValue) async {
        let session = FormSession(spec: NavigationTests.stackSpec(path: [NavigationTests.entry("a"), NavigationTests.entry("b")]), screenSemantics: true)
        session.store.set(count, at: "/n")
        for params: [String: JSONValue] in [["count": count], ["count": ["$state": "/n"]]] {
            session.store.set(.null, at: "/error")
            await session.actions.dispatch(ActionBinding(json: [
                "action": "pop", "params": .object(params), "onError": ["set": ["/error": "$error.message"]],
            ])!)
            #expect(session.store.peek(at: "/nav/path")?.arrayValue?.count == 2, "\(count)")
            #expect(session.store.peek(at: "/error")?.stringValue?.hasPrefix("pop:") == true, "\(count)")
            #expect(throws: NavigationError.self) { try session.navigate("pop", params: params) }
        }
    }

    /// A count larger than the path pops it all; a whole number written as a double is fine.
    @Test func largeCountsPopToTheRoot() async {
        let session = FormSession(spec: NavigationTests.stackSpec(path: [NavigationTests.entry("a"), NavigationTests.entry("b")]), screenSemantics: true)
        await session.perform("pop", params: ["count": 1_000_000])
        #expect(session.store.peek(at: "/nav/path") == [])
    }

    /// Hostile numbers elsewhere in navigation (tab values and badges, detents, selections) render
    /// and resolve without trapping.
    @Test func hostileNumbersElsewhereDoNotTrap() async {
        let session = FormSession(spec: screenSpec([
            "tabs": ["type": "TabView", "props": ["selection": ["$bindState": "/nav/tab"]], "children": ["one", "two"]],
            "one": ["type": "Tab", "props": ["title": "One", "value": 1e300, "badge": 1e300], "children": ["sheet"]],
            "sheet": ["type": "Sheet", "props": ["isPresented": ["$bindState": "/ui/sheet"], "detents": [1e300, "medium"]], "children": ["t"]],
            "t": ["type": "Text", "props": ["content": "t"]],
            "two": ["type": "Tab", "props": ["title": "Two", "value": -1e300, "badge": -0.5], "children": []],
        ], root: "tabs", state: ["nav": ["tab": 1e300], "ui": ["sheet": true]]), screenSemantics: true)
        await session.perform("selectTab", params: ["tab": -1e300])
        #expect(session.store.peek(at: "/nav/tab") == -1e300)
        await session.perform("selectTab", params: ["tab": .number(.nan)])
        #expect(session.store.peek(at: "/nav/tab") == -1e300)
        ScreenHosting.mount(session)
    }

    // MARK: 3. Path entry identity

    /// An entry's identity is its id and its route: changing the route in place ends the old
    /// screen and plans the new one; editing params keeps the screen.
    @Test func changingAnEntrysRouteInPlaceIsStructural() {
        let session = FormSession(spec: NavigationTests.stackSpec(path: [NavigationTests.entry("a")]), screenSemantics: true)
        let draft = session.lifetime(at: NavigationTests.screen("a", "draft"))
        session.store.set("Bea", at: "/nav/path/0/params/name")
        #expect(draft.isLive, "a params edit keeps the screen")

        session.store.set("other", at: "/nav/path/0/route")
        #expect(!draft.isLive, "a route change ends the old screen")
        #expect(session.renderPlan.instance(at: NavigationTests.screen("a", "otherText", route: "other")) != nil)
        #expect(session.renderPlan.instance(at: NavigationTests.screen("a", "draft")) == nil)
        #expect(session.navigationPath(of: Self.stack).map(\.key) == ["other"])

        // A whole-path write keeping the id but changing the route is structural too.
        let other = session.lifetime(at: NavigationTests.screen("a", "otherText", route: "other"))
        session.store.set([NavigationTests.entry("a")], at: "/nav/path")
        #expect(!other.isLive)
        #expect(session.renderPlan.instance(at: NavigationTests.screen("a", "draft")) != nil)
        #expect(session.navigationPath(of: Self.stack).map(\.key) == ["detail"])
    }

    // MARK: 4. Writers

    /// A host observer replacing the entry under a running chain (same id) is not the chain's own
    /// write: the screen's lifetime ends and the chain halts before `save`.
    @Test func anObserverReplacingTheEntryUnderAChainHaltsIt() async {
        let session = FormSession(spec: Self.stackSpec(path: [NavigationTests.entry("a")], detail: ["draft", "flag"], extra: [
            "flag": ["type": "Button", "props": ["label": "Flag"], "on": ["press": [
                ["action": "setState", "params": ["statePath": "/flag", "value": true]], ["action": "save"],
            ]]],
        ]), screenSemantics: true)
        var saved = 0
        session.actions.register("save") { _, _ in saved += 1 }
        session.store.addObserver { change in
            guard change.newState.value(at: "/flag") == true, change.oldState.value(at: "/flag") != true else { return }
            session.store.set(NavigationTests.entry("a", name: "Replaced"), at: "/nav/path/0")
        }
        let flag = session.lifetime(at: NavigationTests.screen("a", "flag"))
        await session.emit("press", from: "flag", origin: flag)
        #expect(session.store.peek(at: "/nav/path/0/params/name") == "Replaced")
        #expect(!flag.isLive, "the observer's slot write replaced the entry")
        #expect(saved == 0, "the chain halts")
    }

    // MARK: 5. Host events

    /// `emit(_:from:)` runs as the element's planned instance: popping its screen halts the chain.
    @Test func aHostEmittedEventOfAPoppedScreenHalts() async {
        let session = FormSession(spec: Self.stackSpec(path: [NavigationTests.entry("a")], detail: ["slow"], extra: [
            "slow": ["type": "Button", "props": ["label": "Slow"], "on": ["press": [["action": "wait"], ["action": "save"]]]],
        ]), screenSemantics: true)
        var continuation: CheckedContinuation<Void, Never>?
        var saved = 0
        session.actions.register("wait") { _, _ in await withCheckedContinuation { continuation = $0 } }
        session.actions.register("save") { _, _ in saved += 1 }
        let chain = Task { await session.emit("press", from: "slow") }
        #expect(await eventually { continuation != nil })
        session.store.set([], at: "/nav/path")
        continuation?.resume()
        await chain.value
        #expect(saved == 0)
    }

    /// An element inside a repeat or a navigation boundary with no planned instance dispatches
    /// nothing; a plain element dispatches as it always did, planned or not.
    @Test func aHostEmitNeedsALiveInstanceInsideNavigation() async {
        let session = FormSession(spec: Self.stackSpec(path: [], detail: ["now"], extra: [
            "now": ["type": "Button", "props": ["label": "Now"], "on": ["press": ["action": "save"]]],
            "orphan": ["type": "Button", "props": ["label": "Orphan"], "on": ["press": ["action": "save"]]],
            "hidden": ["type": "Button", "props": ["label": "Hidden"], "visible": false, "on": ["press": ["action": "save"]]],
        ], ), screenSemantics: true)
        var saved = 0
        session.actions.register("save") { _, _ in saved += 1 }
        await session.emit("press", from: "now")
        #expect(saved == 0, "no screen shows it")
        await session.emit("press", from: "orphan")
        await session.emit("press", from: "hidden")
        #expect(saved == 2, "plain elements dispatch as at fdc07f2")
    }

    // MARK: 6. Path budget

    /// Every path entry is charged against `maxElements`, placeholders included, and the SwiftUI
    /// path holds only planned entries.
    @Test func unknownRoutesAreChargedAgainstTheBudget() {
        let entries = JSONValue.array((0..<1_000).map { ["id": .string("u\($0)"), "route": "nowhere"] })
        let session = FormSession(spec: NavigationTests.stackSpec(path: entries), renderLimits: RenderLimits(maxElements: 12), screenSemantics: true)
        let plan = session.renderPlan
        #expect(session.isRenderTruncated)
        #expect(plan.elementCount + session.navigationPath(of: Self.stack).count <= 12)
        #if DEBUG
        #expect(plan.itemsVisited <= 12)
        #endif
        // Known routes past the budget are not planned either.
        session.store.set(.array((0..<1_000).map { NavigationTests.entry("k\($0)") }), at: "/nav/path")
        #expect(session.renderPlan.elementCount <= 12)
        #expect(session.navigationPath(of: Self.stack).count < 12)
    }

    // MARK: 7. Watcher cascades

    /// The number of commits after `start` once no watcher chain runs any more
    /// (``watchersSettle(_:within:)``: no deadline, so independent of how busy the main actor is),
    /// and whether the cascade ended within `limit` commits (past them, it is ended and this fails).
    private static func commitsUntilQuiet(_ session: FormSession, limit: Int = .max, _ start: () -> Void) async -> (commits: Int, settled: Bool) {
        var commits = 0
        let observer = session.store.addObserver { _ in commits += 1 }
        defer { session.store.removeObserver(observer) }
        start()
        let settled = await watchersSettle(session) { commits <= limit }
        return (commits, settled)
    }

    /// Two root watchers visible on opposite values of a sheet's flag would present and dismiss it
    /// forever; the cascade's run limit stops them (each run commits once; a limit of 32, the
    /// budget the per-watcher rule gave these two, keeps the test quick in a full run).
    @Test func aPresentDismissWatcherLoopStops() async {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["opener", "closer", "sheet"]],
            "opener": ["type": "Text", "props": ["content": "o"], "visible": ["$state": "/ui/sheet", "not": true],
                       "watch": ["/ui/sheet": ["action": "present", "params": ["sheet": "sheet"]]]],
            "closer": ["type": "Text", "props": ["content": "c"], "visible": ["$state": "/ui/sheet"],
                       "watch": ["/ui/sheet": ["action": "dismiss", "params": ["sheet": "sheet"]]]],
            "sheet": ["type": "Sheet", "props": ["isPresented": ["$bindState": "/ui/sheet"]], "children": ["t"]],
            "t": ["type": "Text", "props": ["content": "t"]],
        ], state: ["ui": ["sheet": false]]), renderLimits: RenderLimits(maxCascadeRuns: 32), screenSemantics: true)
        let (commits, settled) = await Self.commitsUntilQuiet(session, limit: 1 + 32) { session.store.set(true, at: "/ui/sheet") }
        #expect(settled)
        #expect(commits <= 1 + 32, "\(commits)")
    }

    /// Two watchers toggling each other's state stop too.
    @Test func aWatcherPingPongStops() async {
        let toggle = { (pointer: String) -> JSONValue in ["$cond": ["$state": .string(pointer)], "$then": false, "$else": true] }
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["a", "b"]],
            "a": ["type": "Text", "props": ["content": "a"], "watch": ["/a": ["action": "setState", "params": ["statePath": "/b", "value": toggle("/b")]]]],
            "b": ["type": "Text", "props": ["content": "b"], "watch": ["/b": ["action": "setState", "params": ["statePath": "/a", "value": toggle("/a")]]]],
        ], state: ["a": false, "b": false]), renderLimits: RenderLimits(maxCascadeRuns: 32), screenSemantics: true)
        let (commits, settled) = await Self.commitsUntilQuiet(session, limit: 1 + 32) { session.store.set(true, at: "/a") }
        #expect(settled)
        #expect(commits <= 1 + 32, "\(commits)")
        // A new external change starts a new cascade.
        let (more, settledAgain) = await Self.commitsUntilQuiet(session, limit: 1 + 32) { session.store.set(.string("x"), at: "/a") }
        #expect(settledAgain)
        #expect(more > 1)
    }

    /// A long finite cascade (each watcher once) and a wide one (many watchers on one pointer) run
    /// to the end.
    @Test func finiteCascadesRunToTheEnd() async {
        var elements: [String: JSONValue] = [:]
        let length = 48
        for index in 0..<length {
            elements["w\(index)"] = ["type": "Text", "props": ["content": "w"], "watch": [
                "/s\(index)": ["action": "setState", "params": ["statePath": .string("/s\(index + 1)"), "value": ["$state": .string("/s\(index)")]]],
            ]]
        }
        elements["rows"] = ["type": "VStack", "repeat": ["statePath": "/rows", "key": "id"], "children": ["row"]]
        elements["row"] = ["type": "Text", "props": ["content": "r"], "watch": ["/go": ["action": "tick"]]]
        elements["root"] = ["type": "VStack", "children": .array((elements.keys.filter { $0.hasPrefix("w") }.sorted() + ["rows"]).map(JSONValue.string))]
        let rows = JSONValue.array((0..<200).map { ["id": .string("r\($0)")] })
        let session = FormSession(spec: screenSpec(elements, state: ["rows": rows]), screenSemantics: true)
        var ticks = 0
        session.actions.register("tick") { _, _ in
            ticks += 1
            if ticks == 1 { session.store.set(1, at: "/s0") }
        }
        session.store.set(true, at: "/go")
        // Every run of the cascade is a watcher chain: once none runs, it is over.
        #expect(await watchersSettle(session))
        let reached = session.store.peek(at: "/s\(length)") == 1
        let last = (0...length).last { session.store.peek(at: "/s\($0)") == 1 }
        #expect(reached, "reached /s\(String(describing: last)), ticks \(ticks)")
        #expect(ticks == 200)
    }

    // MARK: 8. Dismissal

    static func dismissSpec() -> Spec {
        screenSpec([
            "root": ["type": "VStack", "children": ["sheet"]],
            "sheet": ["type": "Sheet", "props": ["isPresented": ["$bindState": "/ui/shown"], "item": ["$bindState": "/ui/editing"]],
                      "children": ["close", "closeOther"]],
            "close": ["type": "Button", "props": ["label": "Close"], "on": ["press": ["action": "dismiss"]]],
            "closeOther": ["type": "Button", "props": ["label": "Close other"], "on": ["press": [
                "action": "dismiss", "params": ["sheet": "nope"], "onError": ["set": ["/error": "$error.message"]],
            ]]],
        ], state: ["ui": ["shown": true, "editing": ["id": "x"]]])
    }

    /// `dismiss` clears every binding that keeps the sheet presented, in one commit.
    @Test func dismissClearsEveryBindingThatPresentsTheSheet() async {
        let session = FormSession(spec: Self.dismissSpec(), screenSemantics: true)
        var commits: [[String]] = []
        session.store.addObserver { commits.append($0.pointers.sorted()) }
        await session.emit("press", from: "close")
        #expect(session.store.peek(at: "/ui/shown") == false)
        #expect(session.store.peek(at: "/ui/editing") == .null)
        #expect(commits == [["/ui/editing", "/ui/shown"]])
        #expect(session.renderPlan.instance(at: InstancePath(keys: ["root", "sheet", "close"])) == nil)
    }

    /// A dismissal naming a sheet that isn't there is refused; it never falls back to the
    /// enclosing sheet.
    @Test func dismissNamingAnUnknownSheetIsRefused() async {
        let session = FormSession(spec: Self.dismissSpec(), screenSemantics: true)
        await session.emit("press", from: "closeOther")
        #expect(session.store.peek(at: "/ui/shown") == true)
        #expect(session.store.peek(at: "/error")?.stringValue?.hasPrefix("dismiss:") == true)
    }

    /// The system dismissing the sheet (a swipe, Escape) goes through the same write: both bindings
    /// cleared in one commit, as the sheet's handle.
    @Test func aSystemDismissalClearsEveryBinding() {
        let session = FormSession(spec: Self.dismissSpec(), screenSemantics: true)
        var commits: [[String]] = []
        session.store.addObserver { commits.append($0.pointers.sorted()) }
        let sheet = InstancePath(keys: ["root", "sheet"])
        session.systemDismissed(sheet: sheet, as: session.lifetime(at: sheet))
        #expect(commits == [["/ui/editing", "/ui/shown"]])
        #expect(session.renderPlan.instance(at: InstancePath(keys: ["root", "sheet", "close"])) == nil)
    }

    /// A sheet a literal keeps presented can't be dismissed: refused, nothing written.
    @Test func aSheetPresentedByALiteralCannotBeDismissed() async {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["sheet"]],
            "sheet": ["type": "Sheet", "props": ["isPresented": true, "item": ["$bindState": "/ui/editing"]], "children": ["t"]],
            "t": ["type": "Text", "props": ["content": "t"]],
        ], state: ["ui": ["editing": ["id": "x"]]]), screenSemantics: true)
        #expect(throws: NavigationError.self) { try session.navigate("dismiss", params: ["sheet": "sheet"]) }
        #expect(session.store.peek(at: "/ui/editing") == ["id": "x"])
    }

    // MARK: 10. The shown tab

    /// A selection naming a hidden tab shows the first visible tab, and submit validates that one.
    @Test func aHiddenSelectedTabIsNotTheShownTab() async {
        let session = FormSession(spec: screenSpec([
            "tabs": ["type": "TabView", "props": ["selection": ["$bindState": "/nav/tab"]], "children": ["one", "two"]],
            "one": ["type": "Tab", "props": ["title": "One", "value": "one"], "children": ["oneName"]],
            "oneName": PlainFormProbes.field("/form/one", checks: [["type": "required", "message": "Required"]]),
            "two": ["type": "Tab", "props": ["title": "Two", "value": "two"], "visible": false, "children": ["twoName"]],
            "twoName": PlainFormProbes.field("/form/two", checks: [["type": "required", "message": "Required"]]),
        ], root: "tabs", state: ["nav": ["tab": "two"], "form": ["one": "", "two": ""]]), screenSemantics: true)
        var sent = 0
        session.actions.register("submit") { _, _ in sent += 1 }
        await session.perform("submit")
        #expect(sent == 0, "the shown tab's empty field blocks it")
        #expect(session.validation.field("/form/one").errors == ["Required"])
    }

    // MARK: 11. Retained sheet fields

    static func sheetFieldSpec(extra: [String: JSONValue] = [:], children: [String] = ["name"]) -> Spec {
        var elements: [String: JSONValue] = [
            "root": ["type": "VStack", "children": ["sheet"]],
            "sheet": ["type": "Sheet", "props": ["isPresented": ["$bindState": "/ui/sheet"]], "children": .array(children.map(JSONValue.string))],
            "name": PlainFormProbes.field("/form/name", checks: [["type": "required", "message": "Required"]], validateOn: "blur"),
        ]
        elements.merge(extra) { $1 }
        return screenSpec(elements, state: ["ui": ["sheet": true], "form": ["name": ""], "ping": 0])
    }

    /// A field kept from a dismissed sheet validates and marks nothing: reopening the sheet shows
    /// no error.
    @Test func aRetainedSheetFieldCannotRestoreRetiredValidation() throws {
        let session = FormSession(spec: Self.sheetFieldSpec(), screenSemantics: true)
        let retained = try #require(session.visibleFields.first { $0.key == "name" })
        session.store.set(false, at: "/ui/sheet")
        session.fieldDidBlur(retained)
        #expect(session.validate(retained).valid)
        session.store.set(true, at: "/ui/sheet")
        let field = try #require(session.visibleFields.first { $0.key == "name" })
        #expect(session.validation.field(for: field).errors.isEmpty)
        #expect(!session.validation.field(for: field).touched)
    }

    /// A sheet watcher whose own `dismiss` closes its sheet goes on, like a button's chain.
    @Test func aSheetWatcherThatDismissesItsSheetGoesOn() async {
        let session = FormSession(spec: Self.sheetFieldSpec(extra: [
            "w": ["type": "Text", "props": ["content": "w"], "watch": ["/ping": [["action": "dismiss"], ["action": "save"]]]],
        ], children: ["name", "w"]), screenSemantics: true)
        var saved = 0
        session.actions.register("save") { _, _ in saved += 1 }
        session.store.set(1, at: "/ping")
        #expect(await eventually { saved == 1 })
        #expect(session.store.peek(at: "/ui/sheet") == false)
    }

    /// A sheet watcher halts when something else dismisses its sheet.
    @Test func aSheetWatcherHaltsWhenSomethingElseDismisses() async {
        let session = FormSession(spec: Self.sheetFieldSpec(extra: [
            "w": ["type": "Text", "props": ["content": "w"], "watch": ["/ping": [["action": "wait"], ["action": "save"]]]],
        ], children: ["name", "w"]), screenSemantics: true)
        var continuation: CheckedContinuation<Void, Never>?
        var saved = 0
        session.actions.register("wait") { _, _ in await withCheckedContinuation { continuation = $0 } }
        session.actions.register("save") { _, _ in saved += 1 }
        session.store.set(1, at: "/ping")
        #expect(await eventually { continuation != nil })
        session.store.set(false, at: "/ui/sheet")
        continuation?.resume()
        for _ in 0..<100 { await Task.yield() }
        #expect(saved == 0)
    }

    // MARK: 12. Host interception

    /// Two panes, each with its own stack.
    static func panesSpec() -> Spec {
        screenSpec([
            "root": ["type": "VStack", "repeat": ["statePath": "/panes", "key": "id"], "children": ["stack"]],
            "stack": ["type": "NavigationStack", "props": ["path": ["$bindItem": "path"]], "children": ["open", "detail"]],
            "open": ["type": "Button", "props": ["label": "Open"], "on": ["press": ["action": "push", "params": ["route": "detail"]]]],
            "detail": ["type": "NavigationDestination", "props": ["route": "detail"], "children": ["close"]],
            "close": ["type": "Button", "props": ["label": "Close"], "on": ["press": ["action": "dismiss"]]],
        ], state: ["panes": [["id": "p1", "path": []], ["id": "p2", "path": []]]])
    }

    /// An intercepted push from the second pane's stack proceeds on that stack, after the handler
    /// awaited.
    @Test func anInterceptedPushProceedsOnTheResolvedStack() async throws {
        let session = FormSession(spec: Self.panesSpec(), screenSemantics: true)
        session.actions.register("push") { params, session in
            try await Task.sleep(for: .milliseconds(1))
            try session.navigate("push", params: params)
        }
        let open = session.lifetime(at: InstancePath(scope: .main, steps: [.init(key: "root"), .init(key: "stack", item: .key("p2", occurrence: 0)), .init(key: "open")]))
        await session.emit("press", from: "open", origin: open)
        #expect(session.store.peek(at: "/panes/0/path") == [])
        #expect(session.store.peek(at: "/panes/1/path")?.arrayValue?.count == 1)
    }

    /// An intercepted unnamed `dismiss` from a pushed screen pops that screen when the host proceeds.
    @Test func anInterceptedDismissFromAPushedScreenPopsIt() async throws {
        let session = FormSession(spec: Self.stackSpec(path: [NavigationTests.entry("a"), NavigationTests.entry("b")], detail: ["close"], extra: [
            "close": ["type": "Button", "props": ["label": "Close"], "on": ["press": ["action": "dismiss"]]],
        ]), screenSemantics: true)
        var errors: [String] = []
        session.actions.register("dismiss") { params, session in
            try await Task.sleep(for: .milliseconds(1))
            do { try session.navigate("dismiss", params: params) } catch { errors.append("\(error)"); throw error }
        }
        await session.emit("press", from: "close", origin: session.lifetime(at: NavigationTests.screen("b", "close")))
        #expect(errors.isEmpty)
        #expect(session.store.peek(at: "/nav/path") == [NavigationTests.entry("a")])
    }

    /// The target a host was given is gone once its screen is popped while the handler awaits:
    /// proceeding throws instead of acting on another stack.
    @Test func aPinnedTargetThatIsGoneIsRefused() async throws {
        let session = FormSession(spec: Self.panesSpec(), screenSemantics: true)
        var thrown: [String] = []
        session.actions.register("push") { params, session in
            session.store.set([["id": "p2", "path": []]], at: "/panes")
            do { try session.navigate("push", params: params) } catch { thrown.append("\(error.localizedDescription)") }
        }
        let open = session.lifetime(at: InstancePath(scope: .main, steps: [.init(key: "root"), .init(key: "stack", item: .key("p1", occurrence: 0)), .init(key: "open")]))
        await session.emit("press", from: "open", origin: open)
        #expect(thrown == ["push: its target is gone"])
        #expect(session.store.peek(at: "/panes") == [["id": "p2", "path": []]])
    }

    /// A spec can't name a target instance itself: a `$target` in its params is dropped.
    @Test func aSpecCannotPinATarget() async throws {
        let session = FormSession(spec: Self.panesSpec(), screenSemantics: true)
        let p2Stack = session.lifetime(at: InstancePath(scope: .main, steps: [.init(key: "root"), .init(key: "stack", item: .key("p2", occurrence: 0))]))
        let open = session.lifetime(at: InstancePath(scope: .main, steps: [.init(key: "root"), .init(key: "stack", item: .key("p1", occurrence: 0)), .init(key: "open")]))
        await session.run([ActionBinding(action: "push", params: ["route": "detail", "$target": .string(String(p2Stack.id))])], as: open)
        #expect(session.store.peek(at: "/panes/0/path")?.arrayValue?.count == 1)
        #expect(session.store.peek(at: "/panes/1/path") == [])
    }

    // MARK: 13. Stale back callbacks

    /// A back callback whose observed path is no longer the current one writes nothing.
    @Test func aStaleBackCallbackIsIgnored() {
        let session = FormSession(spec: NavigationTests.stackSpec(path: [NavigationTests.entry("a"), NavigationTests.entry("b")]), screenSemantics: true)
        let lifetime = session.lifetime(at: Self.stack)
        let observed = session.navigationPath(of: Self.stack)
        let revision = session.navigationRevision(of: Self.stack)
        session.store.set([NavigationTests.entry("c"), NavigationTests.entry("d")], at: "/nav/path")
        session.setNavigationPath(Array(observed.prefix(1)), of: Self.stack, revision: revision, as: lifetime)
        #expect(session.store.peek(at: "/nav/path") == [NavigationTests.entry("c"), NavigationTests.entry("d")])
    }

    /// A back carries the revision of the path it was made on: applied to the new path (SwiftUI
    /// rebases a late pop onto the path it has now), it is refused when the session changed the
    /// path since, and applied when it didn't.
    @Test func aBackIsAppliedOnlyFromTheScreenShown() {
        let session = FormSession(spec: NavigationTests.stackSpec(path: [NavigationTests.entry("a"), NavigationTests.entry("b")]), screenSemantics: true)
        let lifetime = session.lifetime(at: Self.stack)
        let old = session.navigationRevision(of: Self.stack)
        session.store.set([NavigationTests.entry("c"), NavigationTests.entry("d")], at: "/nav/path")
        let current = session.navigationPath(of: Self.stack)
        let refusals = session.navigationRefusals
        session.setNavigationPath(Array(current.prefix(1)), of: Self.stack, revision: old, as: lifetime)
        #expect(session.store.peek(at: "/nav/path") == [NavigationTests.entry("c"), NavigationTests.entry("d")])
        #expect(session.navigationRefusals == refusals + 1, "the stack is told to show the session's path again")
        let shown = session.navigationRevision(of: Self.stack)
        session.setNavigationPath(Array(current.prefix(1)), of: Self.stack, revision: shown, as: lifetime)
        #expect(session.store.peek(at: "/nav/path") == [NavigationTests.entry("c")])
        // A screen pushed again with the same id is a new path: a back made before it is refused.
        session.store.set([NavigationTests.entry("c"), NavigationTests.entry("d")], at: "/nav/path")
        session.setNavigationPath(Array(current.prefix(1)), of: Self.stack, revision: shown, as: lifetime)
        #expect(session.store.peek(at: "/nav/path")?.arrayValue?.count == 2)
    }

    // MARK: 14. Sidebar selection

    /// A sidebar list's native selection for the list at `["list"]` of `session`.
    static func nativeSelection(_ session: FormSession, memory: ListSelectionMemory = ListSelectionMemory()) throws -> Binding<InstancePath?> {
        let element = try #require(session.spec?.elements["list"])
        let context = ComponentContext(
            key: "list", element: element, props: Props([:]), session: session,
            bindings: Expressions.bindings(in: element.props), path: ["list"]
        )
        let rows = ListRows(list: context, selection: context.binding("selection", emitsChange: false), pressable: true, deletable: false, memory: memory)
        return rows.nativeSelection(writing: context.binding("selection", emitsChange: false))
    }

    /// Rows sharing a selection value (duplicate keys) are told apart by path: selecting the second
    /// writes its value and presses it, and it stays the selected row.
    @Test func aSidebarSelectsOneOfRowsSharingAValue() async throws {
        let session = FormSession(spec: screenSpec([
            "list": ["type": "List", "props": ["selection": ["$bindState": "/ui/selected"]], "repeat": ["statePath": "/items", "key": "group"],
                     "on": ["press": ["action": "picked", "params": ["n": ["$item": "n"]]]], "children": ["row"]],
            "row": ["type": "Text", "props": ["content": ["$item": "n"]]],
        ], root: "list", state: ["ui": ["selected": .null], "items": [["group": "x", "n": "a"], ["group": "x", "n": "b"], ["group": "y", "n": "c"]]]), screenSemantics: true)
        var picked: [JSONValue] = []
        session.actions.register("picked") { params, _ in picked.append(params["n"] ?? .null) }
        let native = try Self.nativeSelection(session)
        let second = InstancePath(scope: .main, steps: [.init(key: "list"), .init(key: "row", item: .key("x", occurrence: 1))])
        native.wrappedValue = second
        #expect(session.store.peek(at: "/ui/selected") == "x")
        // `$item` in an action param is the item's pointer: the second row's.
        #expect(await eventually { picked == ["/items/1/n"] }, "\(picked)")
        #expect(native.wrappedValue == second)
        // A path that is no row of the list writes nothing.
        native.wrappedValue = InstancePath(keys: ["list", "elsewhere"])
        #expect(session.store.peek(at: "/ui/selected") == "x")
    }

    /// A list mixing direct rows and sections selects either kind.
    @Test func aSidebarSelectsDirectRowsBesideSections() throws {
        let session = FormSession(spec: screenSpec([
            "list": ["type": "List", "props": ["selection": ["$bindState": "/ui/selected"]], "children": ["all", "sec"]],
            "all": ["type": "Text", "props": ["content": "All"]],
            "sec": ["type": "Section", "props": ["header": "Some"], "children": ["one", "two"]],
            "one": ["type": "Text", "props": ["content": "One"]],
            "two": ["type": "Text", "props": ["content": "Two"]],
        ], root: "list", state: ["ui": ["selected": .null]]), screenSemantics: true)
        let native = try Self.nativeSelection(session)
        native.wrappedValue = InstancePath(keys: ["list", "all"])
        #expect(session.store.peek(at: "/ui/selected") == "all")
        native.wrappedValue = InstancePath(keys: ["list", "sec", "two"])
        #expect(session.store.peek(at: "/ui/selected") == "two")
        #expect(native.wrappedValue == InstancePath(keys: ["list", "sec", "two"]))
        native.wrappedValue = InstancePath(keys: ["list", "sec"])
        #expect(session.store.peek(at: "/ui/selected") == "two", "a section is not a row")
    }

    // MARK: 17. Spec digest

    /// Two documents whose objects collide in a 64-bit order-independent aggregate are still told
    /// apart: the digest's halves are accumulated independently.
    @Test func objectAggregateCollisionsDoNotCollideTheDigest() throws {
        // Entry hashes as an unsalted XOR aggregate of objects sees them.
        let candidates = (0..<160).map { index -> (key: String, hash: UInt64) in
            var hasher = Hasher()
            hasher.combine("k\(index)")
            hasher.combine(JSONValue.number(0))
            return ("k\(index)", UInt64(bitPattern: Int64(hasher.finalize())))
        }
        let pair = try #require(Self.equalXORHalves(candidates.map(\.hash)))
        let left = JSONValue.object(Dictionary(uniqueKeysWithValues: pair.0.map { (candidates[$0].key, JSONValue.number(0)) }))
        let right = JSONValue.object(Dictionary(uniqueKeysWithValues: pair.1.map { (candidates[$0].key, JSONValue.number(0)) }))
        #expect(left != right)
        #expect(left.hashValue == right.hashValue, "the aggregate collides")
        let a = Spec(json: ["root": "r", "elements": [:], "state": left])
        let b = Spec(json: ["root": "r", "elements": [:], "state": right])
        #expect(a.digest != b.digest)
        let session = FormSession(spec: a, screenSemantics: true)
        session.spec = b
        #expect(session.initialState == right, "the new document is taken")
    }

    /// Two disjoint, equally sized sets of indices whose values XOR to the same 64 bits (a linear
    /// dependency over GF(2), split in two halves).
    static func equalXORHalves(_ values: [UInt64]) -> ([Int], [Int])? {
        // Gaussian elimination keeping, per pivot, which inputs make up the reduced vector.
        var basis: [(vector: UInt64, members: Set<Int>)] = []
        var dependencies: [Set<Int>] = []
        for (index, value) in values.enumerated() {
            var vector = value, members: Set<Int> = [index]
            for row in basis where vector & (row.vector & ~(row.vector - 1)) != 0 {
                vector ^= row.vector
                members.formSymmetricDifference(row.members)
            }
            if vector == 0 { dependencies.append(members) } else {
                // Keep the basis reduced on its lowest set bits.
                let low = vector & ~(vector - 1)
                for row in basis.indices where basis[row].vector & low != 0 {
                    basis[row].vector ^= vector
                    basis[row].members.formSymmetricDifference(members)
                }
                basis.append((vector, members))
            }
        }
        // An even dependency, from one or the sum of two odd ones.
        var even = dependencies.first { $0.count % 2 == 0 }
        if even == nil, dependencies.count >= 2 { even = dependencies[0].symmetricDifference(dependencies[1]) }
        guard let members = even?.sorted(), !members.isEmpty, members.count % 2 == 0 else { return nil }
        return (Array(members.prefix(members.count / 2)), Array(members.suffix(members.count / 2)))
    }
}
