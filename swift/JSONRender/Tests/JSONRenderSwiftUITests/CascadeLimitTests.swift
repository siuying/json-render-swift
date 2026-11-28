import Foundation
import Testing
@testable import JSONRenderSwiftUI

/// One change from outside the watchers starts a cascade that may start at most
/// `RenderLimits.maxCascadeRuns` watcher runs in total, whichever watchers they are.
@Suite("Watcher cascades: the run limit")
@MainActor
struct CascadeLimitTests {
    /// Counts the runs of the `tick` host action until no watcher chain runs any more
    /// (``watchersSettle(_:within:)``: no deadline, so independent of how busy the main actor is),
    /// and whether that happened within `limit` runs (past them the cascade is ended and this
    /// fails, so a broken limit fails instead of hanging). Each run is a main-actor task, and in a
    /// full run every other suite shares the main actor, so the loops below run against a
    /// configured limit of a few dozen runs; the default is checked directly.
    private static func runsUntilQuiet(_ session: FormSession, limit: Int, ticks: () -> Int, _ start: () -> Void) async -> (runs: Int, settled: Bool) {
        let before = ticks()
        start()
        let settled = await watchersSettle(session) { ticks() - before <= limit }
        return (ticks() - before, settled)
    }

    /// The default: a cascade admits 1,000 runs, of any watchers, and refuses the next.
    @Test func theDefaultLimitIsAThousandRunsOfAnyWatchers() {
        let cascade = WatcherCascade()
        let limit = RenderLimits.standard.maxCascadeRuns
        #expect(limit == 1_000)
        let watchers = (0..<limit).map { RenderPlan.WatcherID(scope: .main, key: "w\($0)", items: []) }
        #expect(watchers.allSatisfy { cascade.admit($0, limit: limit) }, "a new watcher every run")
        #expect(!cascade.admit(watchers[0], limit: limit))
        #expect(!cascade.admit(RenderPlan.WatcherID(scope: .main, key: "fresh", items: []), limit: limit))
        #expect(cascade.runs == limit && cascade.isExhausted)
    }

    /// A watcher on a pushed screen that pops its screen and pushes the same route again (a new
    /// entry id, so a new watcher every time) stops at the cascade limit.
    static func churnSpec() -> Spec {
        screenSpec([
            "stack": ["type": "NavigationStack", "props": ["path": ["$bindState": "/nav/path"]], "children": ["home", "screen"]],
            "home": ["type": "Text", "props": ["content": "Home"]],
            "screen": ["type": "NavigationDestination", "props": ["route": "again"], "children": ["w"]],
            "w": ["type": "Text", "props": ["content": "w"], "watch": ["/nav/path": [
                ["action": "tick"], ["action": "dismiss"], ["action": "push", "params": ["route": "again", "stack": "stack"]],
            ]]],
        ], root: "stack", state: ["nav": ["path": []]])
    }

    @Test func aScreenRePushingItselfStopsAtTheLimit() async {
        let session = FormSession(spec: Self.churnSpec(), renderLimits: RenderLimits(maxCascadeRuns: 60), screenSemantics: true)
        var ticks = 0
        session.actions.register("tick") { _, _ in ticks += 1 }
        let (runs, settled) = await Self.runsUntilQuiet(session, limit: 60, ticks: { ticks }) {
            session.store.set([["id": "first", "route": "again"]], at: "/nav/path")
        }
        #expect(settled)
        #expect(runs == 60, "\(runs)")
        #if DEBUG
        #expect(session.exhaustedCascades == 1, "the diagnostic is logged once")
        #endif
        // State is consistent: one entry on the path, the screen of the last push.
        #expect(session.store.peek(at: "/nav/path")?.arrayValue?.count == 1)
        #expect(session.navigationPath(of: InstancePath(keys: ["stack"])).count == 1)
    }

    /// Two different watchers toggling each other's state stop at the limit, counted together;
    /// the next change from outside starts a new cascade.
    @Test func alternatingWatchersStopAtTheLimitAndANewInputStartsAfresh() async {
        let toggle = { (pointer: String) -> JSONValue in ["$cond": ["$state": .string(pointer)], "$then": false, "$else": true] }
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["a", "b"]],
            "a": ["type": "Text", "props": ["content": "a"], "watch": ["/a": [["action": "tick"], ["action": "setState", "params": ["statePath": "/b", "value": toggle("/b")]]]]],
            "b": ["type": "Text", "props": ["content": "b"], "watch": ["/b": [["action": "tick"], ["action": "setState", "params": ["statePath": "/a", "value": toggle("/a")]]]]],
        ], state: ["a": false, "b": false]), renderLimits: RenderLimits(maxCascadeRuns: 50), screenSemantics: true)
        var ticks = 0
        session.actions.register("tick") { _, _ in ticks += 1 }
        let (runs, settled) = await Self.runsUntilQuiet(session, limit: 50, ticks: { ticks }) { session.store.set(true, at: "/a") }
        #expect(settled)
        #expect(runs == 50, "\(runs)")
        // The session stays usable: user input starts a new cascade with its own budget.
        let (more, settledAgain) = await Self.runsUntilQuiet(session, limit: 50, ticks: { ticks }) { session.store.set(.string("typed"), at: "/a") }
        #expect(settledAgain)
        #expect(more == 50, "\(more)")
        #if DEBUG
        #expect(session.exhaustedCascades == 2)
        #endif
    }

    /// One watcher advancing a counter one step per run through a host handler (the handler's
    /// write belongs to the watcher's cascade) runs to its end: 20 steps through an async handler,
    /// as at `fdc07f2`, and 500 within the default limit.
    @Test(arguments: [20, 500])
    func aFiniteCascadeRunsToItsEnd(steps: Int) async {
        let session = FormSession(spec: Spec(json: [
            "root": "form",
            "elements": [
                "form": ["type": "Form", "props": ["title": "Counter"], "children": ["w"]],
                "w": ["type": "Text", "props": ["content": "w"], "watch": ["/counter": ["action": "step"]]],
            ],
            "state": ["counter": 0],
        ]), screenSemantics: true)
        session.actions.register("step") { _, session in
            if steps < 100 { try await Task.sleep(for: .microseconds(50)) }
            let count = session.store.peek(at: "/counter")?.doubleValue ?? 0
            if count < Double(steps) { session.store.set(.number(count + 1), at: "/counter") }
        }
        session.store.set(1, at: "/counter")
        #expect(await watchersSettle(session))
        let reached = session.store.peek(at: "/counter") == .number(Double(steps))
        #expect(reached, "stopped at \(String(describing: session.store.peek(at: "/counter")))")
        #if DEBUG
        #expect(session.exhaustedCascades == 0)
        #endif
    }

    /// The host sets the limit, at least 1; changing only it re-plans nothing.
    @Test func theLimitIsConfigurable() async {
        #expect(RenderLimits(maxCascadeRuns: 0).maxCascadeRuns == 1)
        var limits = RenderLimits()
        limits.maxCascadeRuns = -5
        #expect(limits.maxCascadeRuns == 1)
        #expect(RenderLimits.standard.maxCascadeRuns == 1_000)

        let session = FormSession(spec: Self.churnSpec(), screenSemantics: true)
        var ticks = 0
        session.actions.register("tick") { _, _ in ticks += 1 }
        #if DEBUG
        let builds = session.planBuilds
        #endif
        session.renderLimits.maxCascadeRuns = 7
        #if DEBUG
        #expect(session.planBuilds == builds, "the plan doesn't depend on the cascade limit")
        #endif
        let (runs, settled) = await Self.runsUntilQuiet(session, limit: 7, ticks: { ticks }) {
            session.store.set([["id": "first", "route": "again"]], at: "/nav/path")
        }
        #expect(settled)
        #expect(runs == 7)
    }

    /// Each run is a task of its own: work enqueued on the main queue after a cascade started runs
    /// before the cascade ends.
    @Test func aLongCascadeLetsTheMainQueueRun() async {
        let session = FormSession(spec: Spec(json: [
            "root": "form",
            "elements": [
                "form": ["type": "Form", "children": ["w"]],
                "w": ["type": "Text", "props": ["content": "w"], "watch": ["/counter": ["action": "step"]]],
            ],
            "state": ["counter": 0],
        ]), screenSemantics: true)
        session.actions.register("step") { _, session in
            let count = session.store.peek(at: "/counter")?.doubleValue ?? 0
            if count < 150 { session.store.set(.number(count + 1), at: "/counter") }
        }
        var seenAt: Double?
        session.store.set(1, at: "/counter")
        DispatchQueue.main.async { seenAt = session.store.peek(at: "/counter")?.doubleValue }
        // Other suites share the main actor in a full run (some hold it for many seconds): no deadline.
        #expect(await watchersSettle(session))
        #expect(session.store.peek(at: "/counter") == 150)
        #expect((seenAt ?? 150) < 150, "the main queue ran at \(String(describing: seenAt))")
    }
}
