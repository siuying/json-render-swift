import Foundation
import Testing
@testable import JSONRenderSwiftUI

/// A chain from inside a navigation boundary (here a `Tab`) acts for its instance: it halts once
/// the boundary leaves the plan, never on a mere tab switch.
@Suite("Navigation: boundary lifetimes")
@MainActor
struct BoundaryLifetimeTests {
    final class Gate { var continuations: [CheckedContinuation<Void, Never>] = [] }

    static func tabSpec(tabs: [String] = ["a", "b"]) -> Spec {
        let elements: [String: JSONValue] = [
            "tabs": ["type": "TabView", "props": ["selection": ["$bindState": "/nav/tab"]], "children": .array(tabs.map { .string($0) })],
            "a": ["type": "Tab", "props": ["title": "A", "value": "a"], "children": ["go", "w"]],
            "b": ["type": "Tab", "props": ["title": "B", "value": "b"], "children": ["w"]],
            "go": ["type": "Button", "props": ["label": "Go"], "on": ["press": [
                ["action": "wait"],
                ["action": "setState", "params": ["statePath": "/written", "value": true]],
            ]]],
            "w": ["type": "Text", "props": ["content": "w"], "watch": ["/x": [
                ["action": "wait"],
                ["action": "setState", "params": ["statePath": "/watched", "value": ["$state": "/x"]]],
            ]]],
        ]
        return screenSpec(elements, root: "tabs", state: ["nav": ["tab": "a"], "x": 0])
    }

    /// A chain from a tab, suspended, then the tab is streamed away: nothing more of it runs.
    @Test func aChainOfATabRemovedByTheStreamHalts() async {
        let session = FormSession(spec: Self.tabSpec(), screenSemantics: true)
        let gate = Gate()
        session.actions.register("wait") { _, _ in await withCheckedContinuation { gate.continuations.append($0) } }
        let chain = Task { await session.emit("press", from: "go") }
        #expect(await eventually { gate.continuations.count == 1 })
        session.spec = Self.tabSpec(tabs: ["b"])
        gate.continuations.removeFirst().resume()
        await chain.value
        #expect(session.store.peek(at: "/written") == nil, "the tab it started from is gone")
    }

    /// Switching tabs retires nothing: the chain goes on.
    @Test func aChainOfATabGoesOnAcrossATabSwitch() async {
        let session = FormSession(spec: Self.tabSpec(), screenSemantics: true)
        let gate = Gate()
        session.actions.register("wait") { _, _ in await withCheckedContinuation { gate.continuations.append($0) } }
        let chain = Task { await session.emit("press", from: "go") }
        #expect(await eventually { gate.continuations.count == 1 })
        session.store.set("b", at: "/nav/tab")
        gate.continuations.removeFirst().resume()
        await chain.value
        #expect(session.store.peek(at: "/written") == true)
    }

    /// A watcher shared by two tabs runs for the tab it started from (the first in render order);
    /// once that tab is streamed away its chain halts, though the other tab still shows it.
    @Test func aWatcherSharedByTwoTabsHonoursTheTabItStartedFrom() async {
        let session = FormSession(spec: Self.tabSpec(), screenSemantics: true)
        let gate = Gate()
        session.actions.register("wait") { _, _ in await withCheckedContinuation { gate.continuations.append($0) } }
        session.store.set(1, at: "/x")
        #expect(await eventually { gate.continuations.count == 1 })
        session.spec = Self.tabSpec(tabs: ["b"])
        gate.continuations.removeFirst().resume()
        for _ in 0..<50 { await Task.yield() }
        #expect(session.store.peek(at: "/watched") == nil, "its tab is gone")

        // The remaining tab's placement runs the next change to its end.
        session.store.set(2, at: "/x")
        #expect(await eventually { gate.continuations.count == 1 })
        gate.continuations.removeFirst().resume()
        #expect(await eventually { session.store.peek(at: "/watched") == 2 })
    }

    // MARK: Split-view columns

    static func splitSpec(columns: [String] = ["sidebar", "detail"]) -> Spec {
        screenSpec([
            "split": ["type": "NavigationSplitView", "children": .array(columns.map { .string($0) })],
            "sidebar": ["type": "VStack", "children": ["go"]],
            "detail": ["type": "VStack", "visible": ["$state": "/ui/detail"], "children": ["text"]],
            "text": ["type": "Text", "props": ["content": "Detail"]],
            "go": ["type": "Button", "props": ["label": "Go"], "on": ["press": [
                ["action": "wait"],
                ["action": "setState", "params": ["statePath": "/written", "value": true]],
            ]]],
        ], root: "split", state: ["ui": ["detail": true]])
    }

    /// A chain from a column halts once the stream removes the column, and goes on while another
    /// column is hidden.
    @Test func aChainOfAColumnHaltsOnlyOnceTheColumnLeavesThePlan() async {
        for removeColumn in [false, true] {
            let session = FormSession(spec: Self.splitSpec(), screenSemantics: true)
            let gate = Gate()
            session.actions.register("wait") { _, _ in await withCheckedContinuation { gate.continuations.append($0) } }
            let chain = Task { await session.emit("press", from: "go") }
            #expect(await eventually { gate.continuations.count == 1 })
            session.store.set(false, at: "/ui/detail")
            if removeColumn { session.spec = Self.splitSpec(columns: ["detail"]) }
            gate.continuations.removeFirst().resume()
            await chain.value
            #expect(session.store.peek(at: "/written") == (removeColumn ? nil : true), "removed: \(removeColumn)")
        }
    }
}
