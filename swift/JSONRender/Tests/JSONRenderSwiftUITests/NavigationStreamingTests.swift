import Foundation
import Testing
@testable import JSONRenderSwiftUI

/// Streaming and hostile input with navigation: a stack's path is a list like any other (the
/// stream wins it only when its seed changes), partial specs render, and every way of growing the
/// navigation is bounded.
@Suite("Navigation: streaming and limits")
@MainActor
struct NavigationStreamingTests {
    private typealias Nav = NavigationTests

    // MARK: Streaming

    /// A same-root update that leaves the path's seed alone keeps where the user is.
    @Test func anUnchangedSeedPathKeepsTheUsersScreens() {
        let session = FormSession(spec: Nav.stackSpec(), screenSemantics: true)
        #expect(session.repeatDeclarations.outermostArrays.contains(["nav", "path"]), "the path is a declared list")
        session.store.set([Nav.entry("a")], at: "/nav/path")
        let draft = session.lifetime(at: Nav.screen("a", "draft"))
        draft.set("typing", for: "value")
        var json = Nav.stackSpec().json
        json = json.setting("Streamed title", at: "/elements/home/props/content")
        session.spec = Spec(json: json)
        #expect(session.store.peek(at: "/nav/path") == [Nav.entry("a")])
        #expect(draft.isLive && draft.value("value") == "typing")
    }

    /// A stream that changes the seed path wins: its screens replace the user's.
    @Test func aChangedSeedPathReplacesTheScreens() {
        let session = FormSession(spec: Nav.stackSpec(), screenSemantics: true)
        session.store.set([Nav.entry("a")], at: "/nav/path")
        let draft = session.lifetime(at: Nav.screen("a", "draft"))
        session.spec = Nav.stackSpec(path: [Nav.entry("s", "other")])
        #expect(session.store.peek(at: "/nav/path") == [Nav.entry("s", "other")])
        #expect(!draft.isLive)
    }

    /// A tab selection and a sheet's flag merge like any value: the user's choice survives a
    /// stream that doesn't change them.
    @Test func selectionAndPresentationMergeLikeValues() {
        let session = FormSession(spec: TabsAndSheetsTests.spec(), screenSemantics: true)
        session.store.set("two", at: "/nav/tab")
        var json = TabsAndSheetsTests.spec().json
        json = json.setting("Streamed", at: "/elements/one/props/title")
        session.spec = Spec(json: json)
        #expect(session.store.peek(at: "/nav/tab") == "two")
    }

    /// Partial specs: a link whose destination hasn't streamed in is refused, an entry whose
    /// destination is missing renders nothing, a tab without content renders empty.
    @Test func partialSpecsRenderSafely() async {
        var json = Nav.stackSpec(path: [Nav.entry("a")]).json
        json = json.setting(nil, at: "/elements/detail")
        let session = FormSession(spec: Spec(json: json), screenSemantics: true)
        #expect(session.navigationPath(of: InstancePath(keys: ["stack"])).map(\.key) == [""])
        await session.perform("push", params: ["route": "detail"])
        #expect(session.store.peek(at: "/nav/path")?.arrayValue?.count == 1)
        ScreenHosting.mount(session)
        let tabs = FormSession(spec: screenSpec([
            "tabs": ["type": "TabView", "children": ["one", "missing"]],
            "one": ["type": "Tab", "props": ["title": "One"], "children": ["notYet"]],
        ], root: "tabs"), screenSemantics: true)
        ScreenHosting.mount(tabs)
    }

    // MARK: Limits

    /// A path of a million entries plans what the budget allows, renders, and stays cheap to edit.
    @Test func aHugePathIsBounded() {
        let entries = JSONValue.array((0..<1_000_000).map { Nav.entry("e\($0)") })
        let session = FormSession(spec: Nav.stackSpec(path: entries), renderLimits: RenderLimits(maxElements: 500), screenSemantics: true)
        let plan = session.renderPlan
        #expect(plan.elementCount <= 500)
        #expect(session.isRenderTruncated)
        #expect(session.navigationPath(of: InstancePath(keys: ["stack"])).count < 500)
        let elapsed = ContinuousClock().measure {
            session.store.set("x", at: "/nav/path/3/params/name")
            ScreenHosting.mount(session)
        }
        #expect(elapsed < .seconds(10), "\(elapsed)")
    }

    /// A destination that pushes itself whenever the path changes (a watcher) stops at the path's
    /// maximum length.
    @Test func aSelfPushingLoopIsBounded() async {
        let session = FormSession(spec: Nav.stackSpec(extra: [
            "detail": ["type": "NavigationDestination", "props": ["route": "detail"], "children": ["again"]],
            "again": ["type": "Text", "props": ["content": "again"], "watch": ["/nav/path": ["action": "push", "params": ["route": "detail"]]]],
        ]), screenSemantics: true)
        await session.perform("push", params: ["route": "detail"])
        // One push per run; the loop ends once no watcher chain runs (``watchersSettle(_:within:)``:
        // no deadline, so a main actor other suites hold only makes it slower). A path past its
        // maximum length ends the wait at once, and fails.
        let length = { session.store.peek(at: "/nav/path")?.arrayValue?.count ?? 0 }
        #expect(await watchersSettle(session) { length() <= NavigationElements.maxPathLength })
        for _ in 0..<50 { await Task.yield() }
        #expect(length() == NavigationElements.maxPathLength)
    }

    /// Sheets presenting sheets, stacks in stacks, tabs in tabs: depth is bounded by the limits,
    /// and a destination that contains its own stack is a cycle that renders nothing.
    @Test func deepAndCyclicStructureIsBounded() {
        var elements: [String: JSONValue] = [:]
        var state: [String: JSONValue] = [:]
        for depth in 0..<200 {
            let next: JSONValue = depth < 199 ? [.string("s\(depth + 1)")] : []
            elements["s\(depth)"] = ["type": "Sheet", "props": ["isPresented": ["$bindState": .string("/p/\(depth)")]], "children": next]
            state["\(depth)"] = true
        }
        elements["root"] = ["type": "VStack", "children": ["s0"]]
        let sheets = FormSession(spec: screenSpec(elements, state: ["p": .object(state)]), screenSemantics: true)
        #expect(sheets.renderPlan.elementCount <= RenderLimits.standard.maxDepth)
        ScreenHosting.mount(sheets)

        let cyclic = FormSession(spec: screenSpec([
            "stack": ["type": "NavigationStack", "props": ["path": ["$bindState": "/path"]], "children": ["home", "dest"]],
            "home": ["type": "Text", "props": ["content": "Home"]],
            "dest": ["type": "NavigationDestination", "props": ["route": "r"], "children": ["stack"]],
        ], root: "stack", state: ["path": [["id": "a", "route": "r"], ["id": "b", "route": "r"]]]), screenSemantics: true)
        #expect(cyclic.renderPlan.instancesByKey["stack"]?.count == 1, "the stack never renders inside itself")
        ScreenHosting.mount(cyclic)

        var tabs: [String: JSONValue] = [:]
        for depth in 0..<200 {
            tabs["v\(depth)"] = ["type": "TabView", "children": [.string("t\(depth)")]]
            tabs["t\(depth)"] = ["type": "Tab", "props": ["title": "T"], "children": depth < 199 ? [.string("v\(depth + 1)")] : []]
        }
        let nested = FormSession(spec: screenSpec(tabs, root: "v0"), screenSemantics: true)
        #expect(nested.renderPlan.truncations.contains(.depth))
    }
}
