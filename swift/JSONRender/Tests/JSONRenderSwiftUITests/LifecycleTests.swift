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
        let view = LifecycleView(key: "root", lifetime: lifetime, renderView: nil, dialogRoot: nil)
        let first = UUID(), second = UUID()
        session.lifecycleViewAppeared(view, id: first)
        session.lifecycleViewAppeared(view, id: first)
        session.lifecycleViewAppeared(view, id: second)
        session.lifecycleViewDisappeared(first)
        #expect(await eventually { log.entries == ["appear"] })
        for _ in 0..<20 { await Task.yield() }
        #expect(log.entries == ["appear"], "a second view of the instance, or a repeated onAppear, is not a new appearance")
        session.lifecycleViewDisappeared(second)
        session.lifecycleViewDisappeared(second)
        #expect(await eventually { log.entries == ["appear", "disappear"] })
        for _ in 0..<20 { await Task.yield() }
        #expect(log.entries == ["appear", "disappear"])
    }

    @Test func aViewReplacedInOneUpdateIsNoNewAppearance() async {
        let session = FormSession(spec: screenSpec(["root": .object(Self.banner())]))
        let log = Self.logging(session)
        let lifetime = session.lifetime(at: InstancePath(keys: ["root"]))
        let view = LifecycleView(key: "root", lifetime: lifetime, renderView: nil, dialogRoot: nil)
        let old = UUID()
        session.lifecycleViewAppeared(view, id: old)
        #expect(await eventually { log.entries == ["appear"] })
        // SwiftUI replaces the view: the new one appears before (or after) the old one leaves.
        session.lifecycleViewDisappeared(old)
        session.lifecycleViewAppeared(view, id: UUID())
        for _ in 0..<30 { await Task.yield() }
        #expect(log.entries == ["appear"])
    }

    @Test func anAppearanceQueuedBeforeAStreamWaitsForItsEnd() async {
        let session = FormSession(spec: screenSpec(["root": .object(Self.banner())]))
        let log = Self.logging(session)
        let lifetime = session.lifetime(at: InstancePath(keys: ["root"]))
        session.lifecycleViews[UUID()] = LifecycleView(key: "root", lifetime: lifetime, renderView: nil, dialogRoot: nil)
        session.reconcileLifecycle(cause: nil)
        // The appear chain is queued; a stream starts before it runs.
        session.isStreaming = true
        for _ in 0..<30 { await Task.yield() }
        #expect(log.entries.isEmpty, "a queued appear doesn't run on a partial spec")
        session.isStreaming = false
        #expect(await eventually { log.entries == ["appear"] })
        for _ in 0..<20 { await Task.yield() }
        #expect(log.entries == ["appear"])
    }

    @Test func streamingRunsBodyWithTheFlagSet() async {
        let session = FormSession(spec: screenSpec(["root": .object(Self.banner())]))
        var during: Bool?
        await session.streaming { during = session.isStreaming }
        #expect(during == true)
        #expect(!session.isStreaming)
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
                "on": [
                    "appear": ["action": "seen", "params": ["row": ["id": ["$item": "id"]], "index": ["$index": true]]],
                    "disappear": ["action": "left", "params": ["row": ["id": ["$item": "id"]]]],
                ],
            ],
        ], state: ["items": items]))
        var seen: [String: Int] = [:]
        var appearances: [String: Int] = [:]
        var left: [String: Int] = [:]
        session.actions.register("seen") { params, _ in
            let id = params["row"]?["id"]?.stringValue ?? "?"
            seen[id] = params["index"]?.doubleValue.map(Int.init) ?? -1
            appearances[id, default: 0] += 1
        }
        session.actions.register("left") { params, _ in left[params["row"]?["id"]?.stringValue ?? "?", default: 0] += 1 }
        let host = ScreenHosting.host(session)
        defer { host.close() }
        #expect(await until(host) { seen["i0"] == 0 })
        #expect(seen.count < 100, "only the rows on screen appeared: \(seen.count)")
        #expect(seen["i199"] == nil)
        host.scroll(to: 1)
        #expect(await until(host) { seen["i199"] == 199 }, "the last row appeared with its item and index")
        #expect(await until(host) { left["i0"] == 1 }, "the first row left as it scrolled out")
        host.scroll(to: 0)
        #expect(await until(host) { appearances["i0"] == 2 }, "and appears again as it scrolls back in")
        #expect(await until(host) { left["i199"] == 1 })
        #expect(appearances["i0"] == 2 && left["i0"] == 1)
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

    // MARK: Review regressions

    @Test func aSlowRemovalTransitionKeepsTheLoopBudget() async {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "props": ["animation": ["curve": "easeInOut", "duration": 1.4]], "children": ["banner"]],
            "banner": [
                "type": "Text", "props": ["content": "Banner", "transition": "opacity"], "visible": ["$state": "/hidden", "not": true],
                "on": [
                    "appear": [Self.log("appear"), ["action": "setState", "params": ["statePath": "/hidden", "value": true]]],
                    "disappear": [Self.log("disappear"), ["action": "setState", "params": ["statePath": "/hidden", "value": false]]],
                ],
            ],
        ], state: ["hidden": false]))
        let log = Self.logging(session)
        let host = ScreenHosting.host(session)
        defer { host.close() }
        #expect(await until(host) { session.refusedLifecycleRuns > 0 }, "the cascade ran out: \(log.entries)")
        await idle(host, milliseconds: 3_000)
        #expect(log.count("appear") <= LifecycleCascade.maxRunsPerInstance, "\(log.entries)")
        #expect(log.count("disappear") <= LifecycleCascade.maxRunsPerInstance, "\(log.entries)")
    }

    @Test func independentAppearancesAfterUnrelatedWritesEachRun() async {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["banner", "count"]],
            "banner": [
                "type": "Text", "props": ["content": "Banner"], "visible": ["$state": "/hidden", "not": true],
                "on": ["appear": ["action": "impression"]],
            ],
            "count": ["type": "Text", "props": ["content": ["$template": "${/impressions}"]]],
        ], state: ["hidden": false, "impressions": 0]))
        var impressions = 0
        session.actions.register("impression") { _, session in
            impressions += 1
            session.store.set(.number(Double(impressions)), at: "/impressions")
        }
        let host = ScreenHosting.host(session)
        defer { host.close() }
        #expect(await until(host) { impressions == 1 })
        for round in 2...7 {
            session.store.set(true, at: "/hidden")
            await idle(host, milliseconds: 40)
            session.store.set(false, at: "/hidden")
            #expect(await until(host) { impressions == round }, "appearance \(round) ran")
        }
        #expect(session.refusedLifecycleRuns == 0)
    }

    @Test func tabContentFollowsTheSelectionNotTheHierarchy() async {
        let session = FormSession(spec: screenSpec([
            "tabs": ["type": "TabView", "props": ["selection": ["$bindState": "/tab"]], "children": ["one", "two"]],
            "one": ["type": "Tab", "props": ["title": "One", "systemImage": "1.circle", "value": "one"], "children": ["oneText"]],
            "oneText": ["type": "Text", "props": ["content": "One"], "on": ["appear": Self.log("appear one"), "disappear": Self.log("disappear one")]],
            "two": ["type": "Tab", "props": ["title": "Two", "systemImage": "2.circle", "value": "two"], "children": ["twoText"]],
            "twoText": ["type": "Text", "props": ["content": "Two"], "on": ["appear": Self.log("appear two"), "disappear": Self.log("disappear two")]],
        ], root: "tabs", state: ["tab": "one"]))
        let log = Self.logging(session)
        let host = ScreenHosting.Host(JSONRenderView(session: session).jsonRenderRegistry(.screen))
        defer { host.close() }
        #expect(await until(host) { log.entries == ["appear one"] })
        session.store.set("two", at: "/tab")
        // The outgoing tab's content leaves at the switch, whatever the platform keeps alive.
        #expect(!session.shownInstances.values.contains { $0.key == "oneText" }, "it left at the switch")
        #expect(await until(host) { log.entries == ["appear one", "disappear one", "appear two"] }, "\(log.entries)")
        session.store.set("one", at: "/tab")
        #expect(await until(host) { log.entries.suffix(2) == ["disappear two", "appear one"] }, "\(log.entries)")
        // A view the platform keeps alive in an unselected tab never makes it appear.
        let path = InstancePath(keys: ["tabs", "two", "twoText"])
        session.lifecycleViewAppeared(LifecycleView(key: "twoText", lifetime: session.lifetime(at: path), renderView: nil, dialogRoot: nil), id: UUID())
        await idle(host, milliseconds: 100)
        #expect(log.count("appear two") == 1)
    }

    @Test func pushingCoversTheRootAndPoppingShowsItAgain() async {
        let session = FormSession(spec: screenSpec([
            "stack": ["type": "NavigationStack", "props": ["path": ["$bindState": "/nav/path"], "title": "Home"], "children": ["home", "detail"]],
            "home": ["type": "Text", "props": ["content": "Home"], "on": ["appear": Self.log("appear home"), "disappear": Self.log("disappear home")]],
            "detail": [
                "type": "NavigationDestination", "props": ["route": "detail", "title": "Detail"], "children": ["detailText"],
                "on": ["appear": Self.log("appear detail"), "disappear": Self.log("disappear detail")],
            ],
            "detailText": ["type": "Text", "props": ["content": "Detail"]],
        ], root: "stack", state: ["nav": ["path": []]]))
        let log = Self.logging(session)
        let host = ScreenHosting.Host(JSONRenderView(session: session).jsonRenderRegistry(.screen))
        defer { host.close() }
        #expect(await until(host) { log.entries == ["appear home"] })
        session.store.set([["id": "e1", "route": "detail", "params": [:]]], at: "/nav/path")
        #expect(await until(host) { log.entries == ["appear home", "disappear home", "appear detail"] }, "\(log.entries)")
        session.store.set([], at: "/nav/path")
        #expect(await until(host) { log.entries.count == 5 }, "\(log.entries)")
        #expect(Array(log.entries.suffix(2)) == ["disappear detail", "appear home"], "\(log.entries)")
    }

    // The iOS test host never attaches a presented sheet; the demo's HelpScreenUITests covers it there.
    #if os(macOS)
    @Test func sheetContentAppearsWhenPresentedAndLeavesWhenDismissed() async {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["title", "sheet"]],
            "title": ["type": "Text", "props": ["content": "Home"]],
            "sheet": ["type": "Sheet", "props": ["isPresented": ["$bindState": "/ui/sheet"], "title": "Edit"], "children": ["sheetText"]],
            "sheetText": ["type": "Text", "props": ["content": "Sheet"], "on": ["appear": Self.log("appear content"), "disappear": Self.log("disappear content")]],
        ], state: ["ui": ["sheet": false]]))
        let log = Self.logging(session)
        let host = ScreenHosting.host(session)
        defer { host.close() }
        session.store.set(true, at: "/ui/sheet")
        #expect(await until(host) { log.entries == ["appear content"] }, "\(log.entries)")
        session.store.set(false, at: "/ui/sheet")
        #expect(await until(host) { log.entries == ["appear content", "disappear content"] }, "\(log.entries)")
    }
    #endif

    @Test func aSessionSwappedInPlaceLeavesNoReports() async {
        let old = FormSession(spec: screenSpec(["root": .object(Self.banner())]))
        let new = FormSession(spec: screenSpec(["root": .object(Self.banner())]))
        let oldLog = Self.logging(old), newLog = Self.logging(new)
        let box = SessionBox(old)
        let host = ScreenHosting.Host(SessionSwapper(box: box))
        defer { host.close() }
        #expect(await until(host) { oldLog.entries == ["appear"] })
        box.session = new
        #expect(await until(host) { newLog.entries == ["appear"] })
        await idle(host, milliseconds: 100)
        #expect(old.shownInstances.isEmpty && old.lifecycleViews.isEmpty, "the old session keeps no report")
        #expect(oldLog.entries == ["appear"], "and runs no disappear: its view now shows another session")
        #expect(new.shownInstances.count == 1)
    }

    @Test func aDisappearWhoseViewWentAwayWritesNothingMore() async {
        final class Gate { var continuation: CheckedContinuation<Void, Never>? }
        let gate = Gate()
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["banner"]],
            "banner": [
                "type": "Text", "props": ["content": "Banner"], "visible": ["$state": "/hidden", "not": true],
                "on": ["disappear": [["action": "wait"], ["action": "setState", "params": ["statePath": "/late", "value": true]]]],
            ],
        ], state: ["hidden": false, "late": false]))
        session.actions.register("wait") { _, _ in await withCheckedContinuation { gate.continuation = $0 } }
        let host = ScreenHosting.host(session)
        await idle(host, milliseconds: 100)
        session.store.set(true, at: "/hidden")
        #expect(await until(host) { gate.continuation != nil })
        host.close()
        for _ in 0..<10 { try? await Task.sleep(for: .milliseconds(10)) }
        gate.continuation?.resume()
        for _ in 0..<30 { await Task.yield() }
        #expect(session.store.peek(at: "/late") == false, "the step after the await didn't run")
    }

    /// A row whose item is replaced by another (a new key at the same index) exits before the
    /// new row enters; an edit of the same item (same key) is neither.
    @Test func aReplacedRowExitsBeforeItsReplacementEnters() async {
        for sameKey in [true, false] {
            final class Gate { var continuation: CheckedContinuation<Void, Never>? }
            let gate = Gate()
            let session = FormSession(spec: screenSpec([
                "root": ["type": "VStack", "repeat": ["statePath": "/items", "key": "id"], "children": ["row"]],
                "row": [
                    "type": "Text", "props": ["content": ["$item": "name"]],
                    "on": [
                        "appear": [Self.log(["$template": "enter ${name}"]), ["action": "setState", "params": ["statePath": "/shared", "value": ["$template": "${name}"]]]],
                        "disappear": [Self.log(["$template": "leave ${name}"]), ["action": "wait"], ["action": "setState", "params": ["statePath": "/shared", "value": "stale"]]],
                    ],
                ],
            ], state: ["items": [["id": "a", "name": "old"]], "shared": ""]))
            let log = Self.logging(session)
            session.actions.register("wait") { _, _ in await withCheckedContinuation { gate.continuation = $0 } }
            let host = ScreenHosting.host(session)
            defer { host.close() }
            #expect(await until(host) { log.entries == ["enter old"] })
            session.store.set([["id": sameKey ? "a" : "b", "name": "new"]], at: "/items")
            if sameKey {
                // The same key is the same item, edited: it stays shown, nothing exits or enters.
                await idle(host, milliseconds: 150)
                #expect(log.entries == ["enter old"])
                continue
            }
            #expect(await until(host) { log.entries.count == 3 && gate.continuation != nil }, "sameKey \(sameKey): \(log.entries)")
            #expect(log.entries == ["enter old", "leave old", "enter new"], "\(log.entries)")
            gate.continuation?.resume()
            await idle(host, milliseconds: 100)
            #expect(session.store.peek(at: "/shared") == "new", "a late exit doesn't overwrite what the entry set up")
        }
    }

    // MARK: Second review regressions

    @Test func aRowReplacedAtTheSamePathKeepsTheCascade() async {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "repeat": ["statePath": "/rows", "key": "id"], "children": ["row"]],
            "row": ["type": "Text", "props": ["content": "Row"], "on": ["appear": ["action": "replace"]]],
        ], state: ["rows": [["id": "a", "n": 0]]]))
        var runs = 0
        session.actions.register("replace") { _, session in
            runs += 1
            // Not the row's own handle: the slot is replaced, so the row gets a new lifetime.
            session.store.set(["id": "a", "n": .number(Double(runs))], at: "/rows/0")
        }
        let host = ScreenHosting.host(session)
        defer { host.close() }
        #expect(await until(host) { session.refusedLifecycleRuns > 0 }, "runs: \(runs)")
        await idle(host)
        #expect(runs <= LifecycleCascade.maxRunsPerInstance, "the same path's new lifetimes stay in the cascade: \(runs)")
    }

    @Test func anOpenSheetStaysShownWhenItsPresentersTabIsDeselected() async {
        let session = FormSession(spec: screenSpec([
            "tabs": ["type": "TabView", "props": ["selection": ["$bindState": "/tab"]], "children": ["one", "two"]],
            "one": ["type": "Tab", "props": ["title": "One", "systemImage": "1.circle", "value": "one"], "children": ["oneBody"]],
            "oneBody": ["type": "VStack", "children": ["oneText", "sheet"]],
            "oneText": ["type": "Text", "props": ["content": "One"]],
            "sheet": [
                "type": "Sheet", "props": ["isPresented": ["$bindState": "/ui/sheet"], "title": "Edit"], "children": ["sheetText"],
                "on": ["appear": Self.log("appear sheet"), "disappear": Self.log("disappear sheet")],
            ],
            "sheetText": ["type": "Text", "props": ["content": "In the sheet"], "on": ["appear": Self.log("appear content"), "disappear": Self.log("disappear content")]],
            "two": ["type": "Tab", "props": ["title": "Two", "systemImage": "2.circle", "value": "two"], "children": ["twoText"]],
            "twoText": ["type": "Text", "props": ["content": "Two"]],
        ], root: "tabs", state: ["tab": "one", "ui": ["sheet": false]]))
        let log = Self.logging(session)
        let host = ScreenHosting.Host(JSONRenderView(session: session).jsonRenderRegistry(.screen))
        defer { host.close() }
        session.store.set(true, at: "/ui/sheet")
        #expect(await until(host) { log.count("appear sheet") == 1 }, "\(log.entries)")
        // A button in the sheet selects the other tab: the sheet is still presented.
        session.store.set("two", at: "/tab")
        await idle(host, milliseconds: 200)
        #expect(log.count("disappear sheet") == 0 && log.count("disappear content") == 0, "\(log.entries)")
        session.store.set(false, at: "/ui/sheet")
        #expect(await until(host) { log.count("disappear sheet") == 1 }, "\(log.entries)")
    }

    @Test func anUnboundTabSelectionReconciles() async {
        let session = FormSession(spec: screenSpec([
            "tabs": ["type": "TabView", "children": ["one", "two"]],
            "one": ["type": "Tab", "props": ["title": "One", "systemImage": "1.circle", "value": "one"], "children": ["oneText"]],
            "oneText": ["type": "Text", "props": ["content": "One"], "on": ["appear": Self.log("appear one"), "disappear": Self.log("disappear one")]],
            "two": ["type": "Tab", "props": ["title": "Two", "systemImage": "2.circle", "value": "two"], "children": ["twoText"]],
            "twoText": ["type": "Text", "props": ["content": "Two"], "on": ["appear": Self.log("appear two"), "disappear": Self.log("disappear two")]],
        ], root: "tabs"))
        let log = Self.logging(session)
        let host = ScreenHosting.Host(JSONRenderView(session: session).jsonRenderRegistry(.screen))
        defer { host.close() }
        #expect(await until(host) { log.entries == ["appear one"] })
        // Both tabs' content registered, as a platform keeping them alive would.
        let twoPath = InstancePath(keys: ["tabs", "two", "twoText"])
        session.lifecycleViewAppeared(LifecycleView(key: "twoText", lifetime: session.lifetime(at: twoPath), renderView: nil, dialogRoot: nil), id: UUID())
        await idle(host, milliseconds: 50)
        #expect(log.entries == ["appear one"])
        await session.perform("selectTab", params: ["tab": "two"])
        #expect(await until(host) { log.entries == ["appear one", "disappear one", "appear two"] }, "\(log.entries)")
    }

    @Test func unrelatedKeystrokesDontReconcileAThousandRows() async {
        let items = JSONValue.array((0..<1_000).map { ["id": .string("i\($0)")] })
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["field", "list"]],
            "field": ["type": "TextField", "props": ["label": "Name", "value": ["$bindState": "/form/name"]]],
            "list": ["type": "VStack", "repeat": ["statePath": "/items", "key": "id"], "children": ["row"]],
            "row": ["type": "Text", "props": ["content": ["$item": "id"]], "visible": ["$state": "/ui/showRows"], "on": ["appear": ["action": "seen"]]],
        ], state: ["items": items, "form": ["name": ""], "ui": ["showRows": true]], ), renderLimits: RenderLimits(maxElements: 20_000))
        session.actions.register("seen") { _, _ in }
        let plan = session.renderPlan
        for instance in plan.instancesByKey["row"] ?? [] {
            let path = plan.path(to: instance)
            session.lifecycleViewAppeared(LifecycleView(key: "row", lifetime: session.lifetime(at: path), renderView: nil, dialogRoot: nil), id: UUID())
        }
        #expect(await eventually { session.shownInstances.count == 1_000 })
        let reconciles = session.lifecycleReconciles
        let checks = session.lifecycleShownChecks
        for n in 0..<200 { session.store.set(.string(String(repeating: "a", count: n)), at: "/form/name") }
        #expect(session.lifecycleReconciles == reconciles, "typing in an unrelated field reconciles nothing")
        #expect(session.lifecycleShownChecks == checks)
        // A write visibility reads does reconcile, once per write.
        session.store.set(false, at: "/ui/showRows")
        #expect(session.lifecycleReconciles == reconciles + 1)
        #expect(session.shownInstances.isEmpty)
    }

    @Test func pendingCausesAndSlotRecordsDontAccumulate() async {
        let session = FormSession(
            spec: screenSpec([
                "root": ["type": "VStack", "children": ["header", "list"]],
                "header": ["type": "Text", "props": ["content": "Header"], "on": ["appear": ["action": "cycle"]]],
                "list": ["type": "VStack", "repeat": ["statePath": "/rows", "key": "id"], "children": ["row"]],
                "row": ["type": "Text", "props": ["content": ["$item": "id"]], "on": ["appear": ["action": "noop"]]],
            ], state: ["rows": []]),
            renderLimits: RenderLimits(maxElements: 3)
        )
        session.actions.register("noop") { _, _ in }
        session.actions.register("cycle") { _, session in
            for index in 0..<64 { session.store.set([["id": .string("k\(index)")]], at: "/rows") }
        }
        let host = ScreenHosting.host(session)
        defer { host.close() }
        await idle(host, milliseconds: 300)
        #expect(session.pendingLifecycleCauses.count <= 1, "one record per element at most: \(session.pendingLifecycleCauses.count)")
        #expect(session.lifecycleSlotEpochs.isEmpty, "no chain runs, so no slot is kept")
    }

    @Test func overlappingStreamingScopesClearOnceTheLastEnds() async {
        final class Gate { var continuations: [CheckedContinuation<Void, Never>] = [] }
        let gate = Gate()
        let session = FormSession(spec: screenSpec(["root": .object(Self.banner())]))
        let log = Self.logging(session)
        let first = Task { await session.streaming { await withCheckedContinuation { gate.continuations.append($0) } } }
        let second = Task { await session.streaming { await withCheckedContinuation { gate.continuations.append($0) } } }
        #expect(await eventually { gate.continuations.count == 2 })
        let lifetime = session.lifetime(at: InstancePath(keys: ["root"]))
        session.lifecycleViewAppeared(LifecycleView(key: "root", lifetime: lifetime, renderView: nil, dialogRoot: nil), id: UUID())
        for _ in 0..<20 { await Task.yield() }
        gate.continuations[0].resume()
        await first.value
        #expect(session.isStreaming, "the other stream still runs")
        for _ in 0..<20 { await Task.yield() }
        #expect(log.entries.isEmpty)
        gate.continuations[1].resume()
        await second.value
        #expect(!session.isStreaming)
        #expect(await eventually { log.entries == ["appear"] })
    }

    @Test func closingOneOfTwoRenderersKeepsTheInstanceShown() async {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["banner", "other"]],
            "banner": .object(Self.banner()),
            "other": ["type": "Text", "props": ["content": "Other"], "visible": ["$state": "/other"]],
        ], state: ["other": true]))
        let log = Self.logging(session)
        let first = ScreenHosting.host(session)
        let second = ScreenHosting.host(session)
        defer { second.close() }
        #expect(await until(first) { log.entries == ["appear"] })
        await idle(second, milliseconds: 100)
        first.close()
        await idle(second, milliseconds: 100)
        session.store.set(false, at: "/other")
        await idle(second, milliseconds: 150)
        #expect(log.entries == ["appear"], "the surviving renderer still shows it: \(log.entries)")
        #expect(session.shownInstances.count == 1)
    }

    @Test func theStreamEndRunsEveryWaitingAppearInRenderOrder() async {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["z", "a", "b"]],
            "z": ["type": "Text", "props": ["content": "Z"], "on": ["appear": Self.log("z")]],
            "a": ["type": "Text", "props": ["content": "A"], "on": ["appear": Self.log("a")]],
            "b": ["type": "Text", "props": ["content": "B"], "on": ["appear": Self.log("b")]],
        ]))
        let log = Self.logging(session)
        session.isStreaming = true
        func view(_ key: String) -> LifecycleView {
            LifecycleView(key: key, lifetime: session.lifetime(at: InstancePath(keys: ["root", key])), renderView: nil, dialogRoot: nil)
        }
        session.lifecycleViews[UUID()] = view("a")
        session.lifecycleViews[UUID()] = view("b")
        session.reconcileLifecycle(cause: nil)
        // z's view registers just before the stream ends, before its reconcile ran.
        session.lifecycleViews[UUID()] = view("z")
        session.isStreaming = false
        #expect(await eventually { log.entries.count == 3 })
        #expect(log.entries == ["z", "a", "b"])
    }
}

/// Holds the session a ``SessionSwapper`` renders.
@MainActor
@Observable
final class SessionBox {
    var session: FormSession
    init(_ session: FormSession) { self.session = session }
}

/// Renders whichever session its box holds, in one JSONRenderView (swapped in place).
struct SessionSwapper: View {
    let box: SessionBox
    var body: some View { JSONRenderView(session: box.session).jsonRenderRegistry(.screen) }
}
