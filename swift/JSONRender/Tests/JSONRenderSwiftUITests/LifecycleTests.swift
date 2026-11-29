import Foundation
import SwiftUI
import Testing
@testable import JSONRenderSwiftUI

/// `appear` and `disappear`: once per appearance, `$item` / `$index` in repeats and lazy rows,
/// tabs, pushed screens and sheets, `visible`, the loop budget, streaming, render limits, and
/// what runs once the instance, the root or the view is gone.
@Suite("Lifecycle events", .serialized)
@MainActor
struct LifecycleTests {
    /// What the `log` action was called with, in order.
    final class Log {
        var entries: [String] = []
        func count(_ entry: String) -> Int { entries.filter { $0 == entry }.count }
    }

    private static func log(_ what: JSONValue) -> JSONValue {
        ["action": "log", "params": ["what": what]]
    }

    private static func logging(_ session: FormSession) -> Log {
        let log = Log()
        session.actions.register("log") { params, _ in log.entries.append(params["what"]?.stringValue ?? "?") }
        return log
    }

    /// Lays `host` out and waits until `condition` holds (about four seconds at most).
    private func until(_ host: ScreenHosting.Host, _ condition: () -> Bool) async -> Bool {
        for _ in 0..<400 {
            if condition() { return true }
            host.layout(settle: 0)
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    /// Lays `host` out and lets chains run for about `milliseconds`.
    private func idle(_ host: ScreenHosting.Host, milliseconds: Int = 300) async {
        for _ in 0..<(milliseconds / 10) {
            host.layout(settle: 0)
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    private static func banner(_ extra: [String: JSONValue] = [:]) -> [String: JSONValue] {
        var element: [String: JSONValue] = [
            "type": "Text", "props": ["content": "Banner"],
            "on": ["appear": log("appear"), "disappear": log("disappear")],
        ]
        element.merge(extra) { $1 }
        return element
    }

    // MARK: Once per appearance

    @Test func appearRunsOncePerAppearance() async {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["banner", "count"]],
            "banner": .object(Self.banner(["visible": ["$state": "/hidden", "not": true]])),
            "count": ["type": "Text", "props": ["content": ["$template": "${/n}"]]],
        ], state: ["hidden": false, "n": 0]))
        let log = Self.logging(session)
        let host = ScreenHosting.host(session)
        defer { host.close() }
        #expect(await until(host) { log.entries == ["appear"] })
        // Re-renders of the element and of its parent don't appear it again.
        for n in 1...5 { session.store.set(.number(Double(n)), at: "/n") }
        await idle(host)
        #expect(log.entries == ["appear"])

        // `visible` turning false makes it disappear, true again appear.
        session.store.set(true, at: "/hidden")
        #expect(await until(host) { log.entries == ["appear", "disappear"] })
        session.store.set(false, at: "/hidden")
        #expect(await until(host) { log.entries == ["appear", "disappear", "appear"] })
    }

    @Test func repeatedReportsOfOneLifetimeCountOnce() async {
        let session = FormSession(spec: screenSpec(["root": .object(Self.banner())]))
        let log = Self.logging(session)
        let lifetime = session.lifetime(at: InstancePath(keys: ["root"]))
        let first = UUID(), second = UUID()
        session.instanceAppeared(key: "root", lifetime: lifetime, view: first, dialogRoot: nil)
        session.instanceAppeared(key: "root", lifetime: lifetime, view: first, dialogRoot: nil)
        session.instanceAppeared(key: "root", lifetime: lifetime, view: second, dialogRoot: nil)
        session.instanceDisappeared(lifetime: lifetime, view: first)
        #expect(await eventually { log.entries == ["appear"] })
        for _ in 0..<20 { await Task.yield() }
        #expect(log.entries == ["appear"], "a second view of the instance, or a repeated onAppear, is not a new appearance")
        session.instanceDisappeared(lifetime: lifetime, view: second)
        session.instanceDisappeared(lifetime: lifetime, view: second)
        #expect(await eventually { log.entries == ["appear", "disappear"] })
        for _ in 0..<20 { await Task.yield() }
        #expect(log.entries == ["appear", "disappear"])
    }

    @Test func anElementWithoutLifecycleBindingsIsNotTracked() async {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["a", "b"]],
            "a": ["type": "Text", "props": ["content": "A"]],
            "b": ["type": "Text", "props": ["content": "B"], "on": ["appear": Self.log("b")]],
        ]))
        let log = Self.logging(session)
        let host = ScreenHosting.host(session)
        defer { host.close() }
        #expect(await until(host) { log.entries == ["b"] })
        #expect(session.shownInstances.count == 1, "only the element binding a lifecycle event is tracked")
    }

    // MARK: Repeats and lazy rows

    @Test func lazyRowsAppearAsTheyScrollInWithTheirItem() async {
        let items = JSONValue.array((0..<200).map { ["id": .string("i\($0)")] })
        let session = FormSession(spec: screenSpec([
            "root": ["type": "ScrollView", "children": ["list"]],
            "list": ["type": "LazyVStack", "repeat": ["statePath": "/items", "key": "id"], "children": ["row"]],
            "row": [
                "type": "Text", "props": ["content": ["$item": "id"], "frame": ["height": 40]],
                "on": ["appear": ["action": "seen", "params": ["row": ["id": ["$item": "id"]], "index": ["$index": true]]]],
            ],
        ], state: ["items": items]))
        var seen: [String: Int] = [:]
        session.actions.register("seen") { params, _ in
            seen[params["row"]?["id"]?.stringValue ?? "?"] = params["index"]?.doubleValue.map(Int.init) ?? -1
        }
        let host = ScreenHosting.host(session)
        defer { host.close() }
        #expect(await until(host) { seen["i0"] == 0 })
        #expect(seen.count < 100, "only the rows on screen appeared: \(seen.count)")
        #expect(seen["i199"] == nil)
        host.scroll(to: 1)
        #expect(await until(host) { seen["i199"] == 199 }, "the last row appeared with its item and index")
    }

    @Test func aRemovedRowsDisappearRunsWithItsLastItem() async {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "repeat": ["statePath": "/items", "key": "id"], "children": ["row"]],
            "row": [
                "type": "Text", "props": ["content": ["$item": "id"]],
                "on": [
                    "appear": Self.log(["$template": "appear ${id}"]),
                    "disappear": [
                        Self.log(["$template": "disappear ${id} at ${/items/0/id}"]),
                        // A computed destination after the row is gone stops the chain.
                        ["action": "setState", "params": ["statePath": ["$item": "gone"], "value": true]],
                        Self.log("not reached"),
                    ],
                ],
            ],
        ], state: ["items": [["id": "a"], ["id": "b"]]]))
        let log = Self.logging(session)
        let host = ScreenHosting.host(session)
        defer { host.close() }
        #expect(await until(host) { Set(log.entries) == ["appear a", "appear b"] })
        session.store.set([["id": "b"]], at: "/items")
        #expect(await until(host) { log.entries.contains { $0.hasPrefix("disappear a") } })
        await idle(host)
        // Templates read state, not the row (it is gone); `$item` params use its last value.
        #expect(log.entries.filter { $0.hasPrefix("disappear") } == ["disappear a at b"])
        #expect(!log.entries.contains("not reached"))
        #expect(session.store.peek(at: "/items") == [["id": "b"]])
    }

    @Test func aRowsDisappearParamsUseItsLastItem() async {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "repeat": ["statePath": "/items", "key": "id"], "children": ["row"]],
            "row": [
                "type": "Text", "props": ["content": ["$item": "id"]],
                "on": ["disappear": ["action": "gone", "params": ["row": ["id": ["$item": "id"]], "index": ["$index": true]]]],
            ],
        ], state: ["items": [["id": "a"], ["id": "b"]]]))
        var gone: [JSONValue] = []
        session.actions.register("gone") { params, _ in gone.append(.object(params)) }
        let host = ScreenHosting.host(session)
        defer { host.close() }
        await idle(host, milliseconds: 100)
        session.store.set([["id": "a"]], at: "/items")
        #expect(await until(host) { gone == [["row": ["id": "b"], "index": 1]] })
    }

    // MARK: Tabs, pushed screens, sheets

    @Test func tabsAppearAndDisappearWhenSelected() async {
        let session = FormSession(spec: screenSpec([
            "tabs": ["type": "TabView", "props": ["selection": ["$bindState": "/tab"]], "children": ["one", "two"]],
            "one": [
                "type": "Tab", "props": ["title": "One", "systemImage": "1.circle", "value": "one"], "children": ["oneText"],
                "on": ["appear": Self.log("appear one"), "disappear": Self.log("disappear one")],
            ],
            "oneText": ["type": "Text", "props": ["content": "One"]],
            "two": [
                "type": "Tab", "props": ["title": "Two", "systemImage": "2.circle", "value": "two"], "children": ["twoText"],
                "on": ["appear": Self.log("appear two"), "disappear": Self.log("disappear two")],
            ],
            "twoText": ["type": "Text", "props": ["content": "Two"]],
        ], root: "tabs", state: ["tab": "one"]))
        let log = Self.logging(session)
        let host = ScreenHosting.Host(JSONRenderView(session: session).jsonRenderRegistry(.screen))
        defer { host.close() }
        #expect(await until(host) { log.entries == ["appear one"] })
        session.store.set("two", at: "/tab")
        #expect(await until(host) { log.count("appear two") == 1 && log.count("disappear one") == 1 }, "\(log.entries)")
        session.store.set("one", at: "/tab")
        #expect(await until(host) { log.count("appear one") == 2 && log.count("disappear two") == 1 }, "\(log.entries)")
    }

    @Test func pushedScreensAppearWithTheirParamsAndDisappearWhenPopped() async {
        let session = FormSession(spec: screenSpec([
            "stack": ["type": "NavigationStack", "props": ["path": ["$bindState": "/nav/path"], "title": "Home"], "children": ["home", "detail"]],
            "home": ["type": "Text", "props": ["content": "Home"], "on": ["appear": Self.log("appear home"), "disappear": Self.log("disappear home")]],
            "detail": [
                "type": "NavigationDestination", "props": ["route": "detail", "title": "Detail"], "children": ["detailText"],
                "on": [
                    "appear": Self.log(["$template": "${params/name}"]),
                    "disappear": ["action": "log", "params": ["what": "left", "screen": ["name": ["$item": "params/name"]]]],
                ],
            ],
            "detailText": ["type": "Text", "props": ["content": "Detail"]],
        ], root: "stack", state: ["nav": ["path": []]]))
        var names: [String] = []
        let log = Log()
        session.actions.register("log") { params, _ in
            log.entries.append(params["what"]?.stringValue ?? "?")
            if let name = params["screen"]?["name"]?.stringValue { names.append(name) }
        }
        let host = ScreenHosting.Host(JSONRenderView(session: session).jsonRenderRegistry(.screen))
        defer { host.close() }
        #expect(await until(host) { log.entries == ["appear home"] })
        session.store.set([["id": "e1", "route": "detail", "params": ["name": "Zed"]]], at: "/nav/path")
        #expect(await until(host) { log.entries.contains("Zed") }, "the pushed screen appears with its params: \(log.entries)")
        session.store.set([], at: "/nav/path")
        #expect(await until(host) { names == ["Zed"] }, "a popped screen's disappear runs with its last params: \(log.entries)")
        #expect(await until(host) { log.count("appear home") >= 1 })
    }

    @Test func aSheetAppearsWhenPresentedAndDisappearsWhenDismissed() async {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["title", "sheet"]],
            "title": ["type": "Text", "props": ["content": "Home"]],
            "sheet": [
                "type": "Sheet", "props": ["isPresented": ["$bindState": "/ui/sheet"], "title": "Edit"], "children": ["sheetText"],
                "on": ["appear": Self.log("appear sheet"), "disappear": Self.log("disappear sheet")],
            ],
            "sheetText": ["type": "Text", "props": ["content": "Sheet"]],
        ], state: ["ui": ["sheet": false]]))
        let log = Self.logging(session)
        let host = ScreenHosting.host(session)
        defer { host.close() }
        await idle(host, milliseconds: 200)
        #expect(log.entries.isEmpty, "a sheet that isn't presented doesn't appear (its placeholder is not the sheet)")
        session.store.set(true, at: "/ui/sheet")
        #expect(await until(host) { log.entries == ["appear sheet"] }, "\(log.entries)")
        session.store.set(false, at: "/ui/sheet")
        #expect(await until(host) { log.entries == ["appear sheet", "disappear sheet"] }, "\(log.entries)")
    }

    // MARK: Loops

    @Test func anAppearThatHidesItselfStopsAfterAFewRounds() async {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["banner"]],
            "banner": [
                "type": "Text", "props": ["content": "Banner"], "visible": ["$state": "/hidden", "not": true],
                "on": [
                    "appear": [Self.log("appear"), ["action": "setState", "params": ["statePath": "/hidden", "value": true]]],
                    "disappear": [Self.log("disappear"), ["action": "setState", "params": ["statePath": "/hidden", "value": false]]],
                ],
            ],
        ], state: ["hidden": false]))
        let log = Self.logging(session)
        let host = ScreenHosting.host(session)
        defer { host.close() }
        #expect(await until(host) { session.refusedLifecycleRuns > 0 }, "the cascade ran out: \(log.entries.count) runs")
        await idle(host)
        let runs = log.entries.count
        #expect(log.count("appear") <= LifecycleCascade.maxRunsPerInstance)
        #expect(log.count("disappear") <= LifecycleCascade.maxRunsPerInstance)
        await idle(host)
        #expect(log.entries.count == runs, "nothing more runs")

        // A change from outside starts a new cascade.
        session.store.set(true, at: "/hidden")
        await idle(host, milliseconds: 100)
        session.store.set(false, at: "/hidden")
        #expect(await until(host) { log.entries.count > runs })
    }

    @Test func anAppearThatAddsRowsStopsAtTheCascadeTotal() async {
        let session = FormSession(
            spec: screenSpec([
                "root": ["type": "VStack", "repeat": ["statePath": "/items"], "children": ["row"]],
                "row": [
                    "type": "Text", "props": ["content": "Row"],
                    "on": ["appear": ["action": "pushState", "params": ["statePath": "/items", "value": ["n": 1]]]],
                ],
            ], state: ["items": [["n": 0]]]),
            renderLimits: RenderLimits(maxCascadeRuns: 12)
        )
        let host = ScreenHosting.host(session)
        defer { host.close() }
        #expect(await until(host) { session.refusedLifecycleRuns > 0 })
        await idle(host)
        let count = session.store.peek(at: "/items")?.arrayValue?.count ?? 0
        #expect(count <= 13, "each run added one row, up to the cascade's total: \(count)")
        await idle(host)
        #expect(session.store.peek(at: "/items")?.arrayValue?.count == count)
    }

    @Test func rowsMarkingThemselvesSeenWhileScrollingAreNotALoop() async {
        let items = JSONValue.array((0..<60).map { ["id": .string("i\($0)"), "seen": false] })
        let session = FormSession(spec: screenSpec([
            "root": ["type": "ScrollView", "children": ["list"]],
            "list": ["type": "LazyVStack", "repeat": ["statePath": "/items", "key": "id"], "children": ["row"]],
            "row": [
                "type": "Text", "props": ["content": ["$item": "id"], "frame": ["height": 40]],
                "on": ["appear": ["action": "setState", "params": ["statePath": ["$item": "seen"], "value": true]]],
            ],
        ], state: ["items": items]))
        let host = ScreenHosting.host(session)
        defer { host.close() }
        let seen = { (session.store.peek(at: "/items")?.arrayValue ?? []).filter { $0["seen"] == true }.count }
        #expect(await until(host) { seen() > 0 })
        for fraction in [0.25, 0.5, 0.75, 1, 0.5, 0, 1] {
            host.scroll(to: fraction)
            await idle(host, milliseconds: 50)
        }
        #expect(await until(host) { seen() == 60 }, "every row was marked seen: \(seen())")
        #expect(session.refusedLifecycleRuns == 0)
    }

    // MARK: Streaming, limits, replaced roots

    @Test func nothingAppearsWhileStreamingAndWhatIsShownAppearsWhenItEnds() async {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["a", "b"]],
            "a": ["type": "Text", "props": ["content": "A"], "on": ["appear": Self.log("appear a"), "disappear": Self.log("disappear a")]],
            "b": ["type": "Text", "props": ["content": "B"], "visible": ["$state": "/showB"], "on": ["appear": Self.log("appear b"), "disappear": Self.log("disappear b")]],
        ], state: ["showB": true]))
        session.isStreaming = true
        let log = Self.logging(session)
        let host = ScreenHosting.host(session)
        defer { host.close() }
        await idle(host, milliseconds: 150)
        // b came and went during the stream: it runs neither.
        session.store.set(false, at: "/showB")
        await idle(host, milliseconds: 150)
        #expect(log.entries.isEmpty)
        session.isStreaming = false
        #expect(await until(host) { log.entries == ["appear a"] })
        await idle(host, milliseconds: 100)
        #expect(log.entries == ["appear a"])
    }

    @Test func elementsCutByTheRenderLimitsNeverAppear() async {
        var elements: [String: JSONValue] = ["root": ["type": "VStack", "children": .array((0..<8).map { .string("t\($0)") })]]
        for index in 0..<8 {
            elements["t\(index)"] = ["type": "Text", "props": ["content": .string("T\(index)")], "on": ["appear": Self.log(.string("t\(index)"))]]
        }
        let session = FormSession(spec: screenSpec(elements), renderLimits: RenderLimits(maxElements: 4))
        let log = Self.logging(session)
        let host = ScreenHosting.host(session)
        defer { host.close() }
        #expect(await until(host) { log.entries.count == 3 })
        await idle(host, milliseconds: 150)
        #expect(Set(log.entries) == ["t0", "t1", "t2"], "the root and three children are within the limits: \(log.entries)")
    }

    @Test func aNewRootRunsNoDisappearOfTheOldOne() async {
        let session = FormSession(spec: screenSpec(["root": .object(Self.banner())]))
        let log = Self.logging(session)
        let host = ScreenHosting.host(session)
        defer { host.close() }
        #expect(await until(host) { log.entries == ["appear"] })
        session.spec = screenSpec(["other": ["type": "Text", "props": ["content": "Other"]]], root: "other")
        await idle(host)
        #expect(log.entries == ["appear"], "the old root's disappear doesn't run in the new one")
    }

    @Test func leavingTheViewRunsNoDisappear() async {
        let session = FormSession(spec: screenSpec(["root": .object(Self.banner())]))
        let log = Self.logging(session)
        let host = ScreenHosting.host(session)
        #expect(await until(host) { log.entries == ["appear"] })
        host.close()
        for _ in 0..<30 {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(log.entries == ["appear"], "a view that went away with its JSONRenderView runs no disappear")
        #expect(session.shownInstances.isEmpty)
    }
}
