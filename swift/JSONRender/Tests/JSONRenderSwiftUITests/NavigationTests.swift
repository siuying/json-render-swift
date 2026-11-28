import Foundation
import Testing
@testable import JSONRenderSwiftUI

/// Navigation is state: a stack's path expands like a keyed `repeat` (one screen per entry), a
/// sheet's children are planned only while it is presented, every tab stays planned. Pushing,
/// popping, selecting and presenting are validated writes to that state.
@Suite("Navigation: state and actions")
@MainActor
struct NavigationTests {
    // MARK: Specs

    /// A stack `stack` at `/nav/path` whose root has a link and a button per action under test, and
    /// destinations `detail` (a draft field, a required field) and `other`.
    static func stackSpec(path: JSONValue = [], extra: [String: JSONValue] = [:], rootChildren: [String] = []) -> Spec {
        var elements: [String: JSONValue] = [
            "stack": ["type": "NavigationStack", "props": ["path": ["$bindState": "/nav/path"], "title": "Home"],
                      "children": .array((["home", "detail", "other"] + rootChildren).map(JSONValue.string))],
            "home": ["type": "Text", "props": ["content": "Home"]],
            "detail": ["type": "NavigationDestination", "props": ["route": "detail", "title": ["$item": "params/name"]], "children": ["greeting", "draft", "name", "back"]],
            "greeting": ["type": "Text", "props": ["content": ["$template": "Hi ${params/name}"]]],
            "draft": ["type": "TextField", "props": ["label": "Draft"]],
            "name": ["type": "TextField", "props": ["label": "Name", "value": ["$bindState": "/form/name"],
                                                   "checks": [["type": "required", "message": "Required"]]]],
            "back": ["type": "Button", "props": ["label": "Back"], "on": ["press": ["action": "pop"]]],
            "other": ["type": "NavigationDestination", "props": ["route": "other"], "children": ["otherText"]],
            "otherText": ["type": "Text", "props": ["content": "Other"]],
        ]
        elements.merge(extra) { $1 }
        return screenSpec(elements, root: "stack", state: ["nav": ["path": path], "form": ["name": ""]])
    }

    static func entry(_ id: String, _ route: String = "detail", name: String = "Ann") -> JSONValue {
        ["id": .string(id), "route": .string(route), "params": ["name": .string(name)]]
    }

    static func screen(_ id: String, _ key: String, route: String = "detail") -> InstancePath {
        InstancePath(scope: .main, steps: [.init(key: "stack"), .init(key: route, item: .key(id, occurrence: 0)), .init(key: key)])
    }

    // MARK: Plan

    @Test func eachPathEntryPlansItsDestinationWithItsParams() throws {
        let session = FormSession(spec: Self.stackSpec(path: [Self.entry("a", name: "Ann"), Self.entry("b", name: "Bo"), Self.entry("c", "other")]), screenSemantics: true)
        let plan = session.renderPlan
        #expect(plan.instance(at: Self.screen("a", "greeting")) != nil)
        #expect(plan.instance(at: Self.screen("b", "greeting")) != nil)
        #expect(plan.instance(at: Self.screen("c", "otherText", route: "other")) != nil)
        #expect(plan.instance(at: InstancePath(keys: ["stack", "home"])) != nil)
        let instance = try #require(plan.instance(at: Self.screen("b", "greeting")))
        let scope = try #require(plan.instances[instance].scope)
        #expect(scope.basePath == "/nav/path/1")
        #expect(Expressions.resolve(["$template": "Hi ${params/name}"], state: session.store, scope: scope.repeatScope(in: session.store)) == "Hi Bo")
        #expect(session.navigationPath(of: InstancePath(keys: ["stack"])).map(\.key) == ["detail", "detail", "other"])
    }

    /// Two pushes of one route are two screens: their unbound values and validation are their own.
    @Test func twoPushesOfOneRouteKeepSeparateState() {
        let session = FormSession(spec: Self.stackSpec(path: [Self.entry("a"), Self.entry("b")]), screenSemantics: true)
        let a = session.lifetime(at: Self.screen("a", "draft")), b = session.lifetime(at: Self.screen("b", "draft"))
        #expect(a.id != b.id)
        a.set("typed in a", for: "value")
        #expect(b.value("value") == nil)
        let fields = session.visibleFields.filter { $0.key == "name" }
        #expect(fields.count == 2 && Set(fields.map(\.lifetime)).count == 2)
    }

    @Test func anEntryWithAnUnknownRoutePlansNothingButKeepsItsPlace() {
        let session = FormSession(spec: Self.stackSpec(path: [Self.entry("a", "missing"), Self.entry("b")]), screenSemantics: true)
        #expect(session.renderPlan.instance(at: Self.screen("b", "greeting")) != nil)
        #expect(session.navigationPath(of: InstancePath(keys: ["stack"])).map(\.key) == ["", "detail"])
    }

    // MARK: Actions

    @Test func pushAppendsAValidatedEntryAndPopEvictsIt() async throws {
        let session = FormSession(spec: Self.stackSpec(), screenSemantics: true)
        await session.perform("push", params: ["route": "detail", "params": ["name": "Zed"]])
        let path = try #require(session.store.peek(at: "/nav/path")?.arrayValue)
        #expect(path.count == 1)
        #expect(path[0]["route"] == "detail" && path[0]["params"] == ["name": "Zed"])
        let id = try #require(path[0]["id"]?.stringValue)
        let draft = session.lifetime(at: Self.screen(id, "draft"))
        draft.set("half typed", for: "value")
        let field = try #require(session.visibleFields.first { $0.key == "name" })
        #expect(!session.validate(field).valid)
        #expect(session.validation.keysWithState.contains(.lifetime(try #require(field.lifetime))))

        await session.perform("pop")
        #expect(session.store.peek(at: "/nav/path") == [])
        #expect(!draft.isLive, "the popped screen's lifetimes end")
        #expect(session.validation.keysWithState.isEmpty, "its validation records go")
        #expect(session.lifetime(at: Self.screen(id, "draft")).isLive == false, "a late view of the popped screen gets an ended lifetime")

        await session.perform("push", params: ["route": "detail", "params": ["name": "Zed"], "id": .string(id)])
        #expect(session.lifetime(at: Self.screen(id, "draft")).value("value") == nil, "pushing again starts afresh")
    }

    @Test func popToRootAndCountedPops() async {
        let session = FormSession(spec: Self.stackSpec(path: [Self.entry("a"), Self.entry("b"), Self.entry("c")]), screenSemantics: true)
        await session.perform("pop", params: ["count": 2])
        #expect(session.store.peek(at: "/nav/path") == [Self.entry("a")])
        await session.perform("popToRoot")
        #expect(session.store.peek(at: "/nav/path") == [])
        await session.perform("pop")
        #expect(session.store.peek(at: "/nav/path") == [], "popping an empty path does nothing")
    }

    /// An unknown route is refused: the chain's `onError` runs, the path is unchanged.
    @Test func anUnknownRouteIsRefused() async {
        let session = FormSession(spec: Self.stackSpec(), screenSemantics: true)
        await session.actions.dispatch(ActionBinding(json: [
            "action": "push", "params": ["route": "nowhere"], "onError": ["set": ["/error": "$error.message"]],
        ])!)
        #expect(session.store.peek(at: "/nav/path") == [])
        #expect(session.store.peek(at: "/error") == "push: unknown route \"nowhere\"")
    }

    @Test func aPathStopsGrowingAtItsMaximum() async {
        let path = JSONValue.array((0..<NavigationElements.maxPathLength).map { Self.entry("e\($0)") })
        let session = FormSession(spec: Self.stackSpec(path: path), screenSemantics: true)
        await session.perform("push", params: ["route": "detail"])
        #expect(session.store.peek(at: "/nav/path")?.arrayValue?.count == NavigationElements.maxPathLength)
    }

    @Test func aDuplicateEntryIDIsRefused() async {
        let session = FormSession(spec: Self.stackSpec(path: [Self.entry("a")]), screenSemantics: true)
        await session.perform("push", params: ["route": "detail", "id": "a"])
        #expect(session.store.peek(at: "/nav/path")?.arrayValue?.count == 1)
    }

    /// A button on a pushed screen pops its own stack; `dismiss` outside a sheet leaves its screen.
    @Test func actionsActOnTheStackOfTheScreenTheyAreOn() async throws {
        let session = FormSession(spec: Self.stackSpec(path: [Self.entry("a"), Self.entry("b")]), screenSemantics: true)
        let back = session.lifetime(at: Self.screen("a", "back"))
        await session.run([ActionBinding(action: "dismiss")], as: back)
        #expect(session.store.peek(at: "/nav/path") == [], "dismissing screen a pops it and everything above")
    }

    /// The chain's own pop retires its screen: later host actions and literal writes still run,
    /// a navigation action that would find its target from the gone screen is refused.
    @Test func aChainThatPopsItsOwnScreenGoesOnOnlyToNamedTargets() async throws {
        let session = FormSession(spec: Self.stackSpec(path: [Self.entry("a"), Self.entry("b")]), screenSemantics: true)
        var saved = 0
        session.actions.register("save") { _, _ in saved += 1 }
        let back = session.lifetime(at: Self.screen("b", "back"))
        await session.run([
            ActionBinding(action: "pop"), ActionBinding(action: "save"),
            ActionBinding(action: "setState", params: ["statePath": "/done", "value": true]),
            ActionBinding(action: "pop"),
        ], as: back)
        #expect(saved == 1)
        #expect(session.store.peek(at: "/done") == true)
        #expect(session.store.peek(at: "/nav/path") == [Self.entry("a")], "the second pop had no screen to act from")
    }

    /// Something else popping a screen halts a chain still running from it.
    @Test func aChainOfAPoppedScreenHalts() async throws {
        let session = FormSession(spec: Self.stackSpec(path: [Self.entry("a")]), screenSemantics: true)
        var continuation: CheckedContinuation<Void, Never>?
        var after = 0
        session.actions.register("wait") { _, _ in await withCheckedContinuation { continuation = $0 } }
        session.actions.register("after") { _, _ in after += 1 }
        let back = session.lifetime(at: Self.screen("a", "back"))
        let chain = Task { await session.run([ActionBinding(action: "wait"), ActionBinding(action: "after")], as: back) }
        #expect(await eventually { continuation != nil })
        session.store.set([], at: "/nav/path")
        continuation?.resume()
        _ = await chain.value
        #expect(after == 0)
    }

    // MARK: Host interception

    @Test func aHostHandlerInterceptsNavigationWithTheTargetResolved() async throws {
        let session = FormSession(spec: Self.stackSpec(), screenSemantics: true)
        var seen: [[String: JSONValue]] = []
        session.actions.register("push") { params, session in
            seen.append(params)
            guard params["route"] != "other" else { return }   // veto
            try session.navigate("push", params: params)
        }
        await session.perform("push", params: ["route": "other"])
        await session.perform("push", params: ["route": "detail"])
        #expect(seen.map { $0["stack"] } == ["stack", "stack"])
        #expect(session.store.peek(at: "/nav/path")?.arrayValue?.map { $0["route"] } == ["detail"])
    }

    // MARK: Deep links

    @Test func theHostDeepLinksByWritingThePath() {
        let session = FormSession(spec: Self.stackSpec(), screenSemantics: true)
        session.store.set([Self.entry("a"), Self.entry("x", "other")], at: "/nav/path")
        #expect(session.renderPlan.instance(at: Self.screen("x", "otherText", route: "other")) != nil)
        session.store.set([Self.entry("a")], at: "/nav/path")
        #expect(session.renderPlan.instance(at: Self.screen("x", "otherText", route: "other")) == nil)
    }
}
