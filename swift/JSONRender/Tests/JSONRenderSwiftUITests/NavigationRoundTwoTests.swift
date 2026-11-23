import Foundation
import Testing
@testable import JSONRenderSwiftUI

/// Regressions from the second review of navigation (M3): back write-backs carry the revision of
/// the path they were made on, an intercepted action keeps a target it didn't resolve, a watcher
/// stays on the screen it started on, and push ids compare like entry identities.
@Suite("Navigation: review round two")
@MainActor
struct NavigationRoundTwoTests {
    static let stack = InstancePath(keys: ["stack"])

    // MARK: 5. Back write-backs and the path revision

    /// The stream replaces `[a, b]` with `[c, d]` and `d` shows; SwiftUI then reports the back the
    /// user made on `b`, rebased onto the new path (`[c]`): it carries the revision of `[a, b]` and
    /// writes nothing.
    @Test func aRebasedBackAfterTheNewTopAppearedWritesNothing() {
        let session = FormSession(spec: NavigationTests.stackSpec(path: [NavigationTests.entry("a"), NavigationTests.entry("b")]), screenSemantics: true)
        let lifetime = session.lifetime(at: Self.stack)
        let shown = session.navigationRevision(of: Self.stack)
        session.store.set([NavigationTests.entry("c"), NavigationTests.entry("d")], at: "/nav/path")
        let current = session.navigationPath(of: Self.stack)
        session.setNavigationPath(Array(current.prefix(1)), of: Self.stack, revision: shown, as: lifetime)
        #expect(session.store.peek(at: "/nav/path") == [NavigationTests.entry("c"), NavigationTests.entry("d")])
    }

    /// UIKit started popping `b` before the stream replaced the path; SwiftUI reports the back
    /// later through the binding of its latest update (which captured the new revision): the
    /// revision noted when the pop started decides, and nothing is written. A pop that started on
    /// the current path, or was cancelled, leaves the binding's revision to decide.
    @Test func aBackCarriesTheRevisionOfWhenThePopStarted() {
        let session = FormSession(spec: NavigationTests.stackSpec(path: [NavigationTests.entry("a"), NavigationTests.entry("b")]), screenSemantics: true)
        let lifetime = session.lifetime(at: Self.stack)
        let old = session.navigationPath(of: Self.stack)
        session.backStarted(on: Self.stack, at: old[1], revision: session.navigationRevision(of: Self.stack))
        session.store.set([NavigationTests.entry("c"), NavigationTests.entry("d")], at: "/nav/path")
        let current = session.navigationPath(of: Self.stack)
        session.setNavigationPath(Array(current.prefix(1)), of: Self.stack, revision: session.navigationRevision(of: Self.stack), as: lifetime)
        #expect(session.store.peek(at: "/nav/path") == [NavigationTests.entry("c"), NavigationTests.entry("d")])

        // A pop started on the current path applies; the noted revision is used once.
        session.backStarted(on: Self.stack, at: current[1], revision: session.navigationRevision(of: Self.stack))
        session.setNavigationPath(Array(current.prefix(1)), of: Self.stack, revision: session.navigationRevision(of: Self.stack), as: lifetime)
        #expect(session.store.peek(at: "/nav/path") == [NavigationTests.entry("c")])
        #expect(session.backStarts.isEmpty)

        // A cancelled pop notes nothing.
        session.store.set([NavigationTests.entry("c"), NavigationTests.entry("d")], at: "/nav/path")
        let again = session.navigationPath(of: Self.stack)
        let stale = session.navigationRevision(of: Self.stack)
        session.backStarted(on: Self.stack, at: again[1], revision: session.navigationRevision(of: Self.stack))
        session.backCancelled(on: Self.stack, at: again[1])
        #expect(session.backStarts.isEmpty)
        session.setNavigationPath(Array(again.prefix(1)), of: Self.stack, revision: stale, as: lifetime)
        #expect(session.store.peek(at: "/nav/path") == [NavigationTests.entry("c")])
    }

    /// Backs made one after the other (a write-back doesn't change the revision) are all applied;
    /// a write by the host, the stream or an action does change it.
    @Test func successiveBacksApplyAndOtherWritesChangeTheRevision() async {
        let session = FormSession(spec: NavigationTests.stackSpec(path: [NavigationTests.entry("a"), NavigationTests.entry("b"), NavigationTests.entry("c")]), screenSemantics: true)
        let lifetime = session.lifetime(at: Self.stack)
        let revision = session.navigationRevision(of: Self.stack)
        let path = session.navigationPath(of: Self.stack)
        session.setNavigationPath(Array(path.prefix(2)), of: Self.stack, revision: revision, as: lifetime)
        session.setNavigationPath(Array(path.prefix(1)), of: Self.stack, revision: revision, as: lifetime)
        #expect(session.store.peek(at: "/nav/path") == [NavigationTests.entry("a")])
        #expect(session.navigationRevision(of: Self.stack) == revision)

        await session.perform("push", params: ["route": "detail", "id": "x"])
        let afterPush = session.navigationRevision(of: Self.stack)
        #expect(afterPush != revision)
        // A write that leaves the path as it is changes nothing.
        session.store.set("typed", at: "/form/name")
        #expect(session.navigationRevision(of: Self.stack) == afterPush)
    }

    /// The revision is per stack: a write to another stack's path doesn't refuse a back.
    @Test func anotherStacksPathDoesNotRefuseABack() {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["stack", "other"]],
            "stack": ["type": "NavigationStack", "props": ["path": ["$bindState": "/one"]], "children": ["d1"]],
            "d1": ["type": "NavigationDestination", "props": ["route": "detail"], "children": []],
            "other": ["type": "NavigationStack", "props": ["path": ["$bindState": "/two"]], "children": ["d2"]],
            "d2": ["type": "NavigationDestination", "props": ["route": "detail"], "children": []],
        ], state: ["one": [NavigationTests.entry("a")], "two": []]), screenSemantics: true)
        let stack = InstancePath(keys: ["root", "stack"])
        let lifetime = session.lifetime(at: stack)
        let revision = session.navigationRevision(of: stack)
        session.store.set([NavigationTests.entry("z")], at: "/two")
        session.setNavigationPath([], of: stack, revision: revision, as: lifetime)
        #expect(session.store.peek(at: "/one") == [])
    }

    // MARK: 6. Interception without a target

    /// A push to a stack inside a closed sheet resolves no target; the host opens the sheet while
    /// it awaits and passes the params on: `navigate` refuses, as the built-in would have.
    @Test func anInterceptedPushThatResolvedNoTargetStaysRefused() async {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["open", "sheet"]],
            "open": ["type": "Button", "props": ["label": "Open"], "on": ["press": ["action": "push", "params": ["route": "x", "stack": "inner"]]]],
            "sheet": ["type": "Sheet", "props": ["isPresented": ["$bindState": "/ui/sheet"]], "children": ["inner"]],
            "inner": ["type": "NavigationStack", "props": ["path": ["$bindState": "/nav/inner"]], "children": ["home", "x"]],
            "home": ["type": "Text", "props": ["content": "Home"]],
            "x": ["type": "NavigationDestination", "props": ["route": "x"], "children": []],
        ], state: ["ui": ["sheet": false], "nav": ["inner": []]]), screenSemantics: true)
        var thrown: [String] = []
        session.actions.register("push") { params, session in
            try await Task.sleep(for: .milliseconds(1))
            await session.perform("present", params: ["sheet": "sheet"])
            do { try session.navigate("push", params: params) } catch { thrown.append(error.localizedDescription); throw error }
        }
        await session.emit("press", from: "open")
        #expect(session.store.peek(at: "/ui/sheet") == true)
        #expect(session.store.peek(at: "/nav/inner") == [], "nothing pushed")
        #expect(thrown == ["push: it had no target when it was intercepted"])

        // A host navigating with its own params (no `$target`) still resolves them.
        try? session.navigate("push", params: ["route": "x", "stack": "inner"])
        #expect(session.store.peek(at: "/nav/inner")?.arrayValue?.count == 1)
    }

    /// A chain whose screen its own step popped pushes without naming a stack: the built-in refuses
    /// (the screen that started it is gone), and so does `navigate` with the intercepted params,
    /// instead of pushing onto the first stack.
    @Test func anInterceptedPushFromAGoneScreenIsRefused() async {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["first", "second"]],
            "first": ["type": "NavigationStack", "props": ["path": ["$bindState": "/one"]], "children": ["d1"]],
            "d1": ["type": "NavigationDestination", "props": ["route": "detail"], "children": []],
            "second": ["type": "NavigationStack", "props": ["path": ["$bindState": "/two"]], "children": ["d2"]],
            "d2": ["type": "NavigationDestination", "props": ["route": "detail"], "children": ["again"]],
            "again": ["type": "Button", "props": ["label": "Again"], "on": ["press": [["action": "dismiss"], ["action": "push", "params": ["route": "detail"]]]]],
        ], state: ["one": [], "two": [NavigationTests.entry("b")]]), screenSemantics: true)
        var thrown: [String] = []
        session.actions.register("push") { params, session in
            do { try session.navigate("push", params: params) } catch { thrown.append(error.localizedDescription); throw error }
        }
        let again = session.lifetime(at: InstancePath(scope: .main, steps: [.init(key: "root"), .init(key: "second"), .init(key: "d2", item: .key("b", occurrence: 0)), .init(key: "again")]))
        await session.emit("press", from: "again", origin: again)
        #expect(again.isLive == false)
        #expect(session.store.peek(at: "/two") == [])
        #expect(session.store.peek(at: "/one") == [], "not pushed onto the first stack")
        #expect(thrown == ["push: it had no target when it was intercepted"])
    }

    // MARK: 7. A watcher stays on its screen

    /// One watcher element in two presented sheets: dismissing the sheet the watcher started in
    /// while its handler awaits halts the chain; it doesn't go on through the other sheet.
    @Test func aWatcherDoesNotContinueThroughASiblingSheet() async {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["one", "two"]],
            "one": ["type": "Sheet", "props": ["isPresented": ["$bindState": "/ui/one"]], "children": ["w"]],
            "two": ["type": "Sheet", "props": ["isPresented": ["$bindState": "/ui/two"]], "children": ["w"]],
            "w": ["type": "Text", "props": ["content": "w"], "watch": ["/trigger": [
                ["action": "wait"], ["action": "setState", "params": ["statePath": "/after", "value": true]],
            ]]],
        ], state: ["ui": ["one": true, "two": true], "trigger": 0]), screenSemantics: true)
        var continuation: CheckedContinuation<Void, Never>?
        session.actions.register("wait") { _, _ in await withCheckedContinuation { continuation = $0 } }
        session.store.set(1, at: "/trigger")
        #expect(await eventually { continuation != nil })
        session.store.set(false, at: "/ui/one")
        continuation?.resume()
        #expect(await eventually { session.watchTasks.isEmpty })
        #expect(session.store.peek(at: "/after") == nil, "the chain halted with its sheet")
    }

    // MARK: 11. Push ids

    /// An entry with id `1` blocks a push of `"1"`: ids compare like entry identities.
    @Test func pushIdsCompareLikeEntryIdentities() async {
        let session = FormSession(spec: NavigationTests.stackSpec(path: [["id": 1, "route": "detail"]]), screenSemantics: true)
        let push = ActionBinding(json: ["action": "push", "params": ["route": "detail", "id": "1"], "onError": ["set": ["/error": "$error.message"]]])!
        await session.actions.dispatch(push)
        #expect(session.store.peek(at: "/nav/path")?.arrayValue?.count == 1)
        #expect(session.store.peek(at: "/error") == #"push: an entry with id "1" is already on the path"#)
        // A numeric id param is the same id too.
        #expect(throws: NavigationError.self) { try session.navigate("push", params: ["route": "detail", "id": 1]) }
        try? session.navigate("push", params: ["route": "detail", "id": 2])
        #expect(session.store.peek(at: "/nav/path/1/id") == "2")
    }
}
