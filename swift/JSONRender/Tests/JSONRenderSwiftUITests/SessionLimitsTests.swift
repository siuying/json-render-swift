import Foundation
import Testing
@testable import JSONRenderSwiftUI

/// Hostile element graphs: deep chains, shared subtrees, huge child lists and cycles.
enum HostileSpecs {
    /// `count` VStacks nested in a chain, ending in `leaf` (a Text by default).
    static func chain(_ count: Int, leaf: JSONValue = ["type": "Text", "props": ["content": "leaf"]]) -> Spec {
        var elements: [String: JSONValue] = [:]
        for index in 0..<count {
            elements["n\(index)"] = ["type": "VStack", "children": [.string("n\(index + 1)")]]
        }
        elements["n\(count)"] = leaf
        return screenSpec(elements, root: "n0")
    }

    /// Each level lists the next level's two keys, so `levels` levels expand to 2^levels leaves.
    /// The leaves list `fanOut` references to one `leaf` (a Text by default), keyed `x`.
    static func exponential(levels: Int, fanOut: Int = 1, leaf: JSONValue = ["type": "Text", "props": ["content": "x"]]) -> Spec {
        var elements: [String: JSONValue] = [:]
        for level in 0..<levels {
            let children: JSONValue = [.string("a\(level + 1)"), .string("b\(level + 1)")]
            elements["a\(level)"] = ["type": "VStack", "children": children]
            elements["b\(level)"] = ["type": "HStack", "children": children]
        }
        let leaves = JSONValue.array(Array(repeating: "x", count: fanOut))
        elements["a\(levels)"] = ["type": "VStack", "children": leaves]
        elements["b\(levels)"] = ["type": "VStack", "children": leaves]
        elements["x"] = leaf
        return screenSpec(elements, root: "a0")
    }

    /// A root whose children list repeats, misses and cycles `count` times.
    static func junkReferences(_ count: Int) -> Spec {
        let junk = (0..<count).map { index -> JSONValue in
            switch index % 3 {
            case 0: "x"
            case 1: .string("missing\(index)")
            default: "root"
            }
        }
        return screenSpec([
            "root": ["type": "VStack", "children": .array(junk + ["last"])],
            "x": ["type": "Text"], "last": ["type": "Text"],
        ])
    }

    /// A required TextField bound to `/name`, optionally watching `/trigger`.
    static func requiredField(watching label: String? = nil) -> JSONValue {
        var field: [String: JSONValue] = [
            "type": "TextField",
            "props": ["label": "Name", "value": ["$bindState": "/name"], "checks": [["type": "required", "message": "Required"]]],
        ]
        if let label {
            field["watch"] = ["/trigger": ["action": "ping", "params": ["from": .string(label)]]]
        }
        return .object(field)
    }
}

/// The session's traversals (validation, watchers, spec updates) share the renderer's
/// ``RenderPlan``: iterative, bounded by the session's ``RenderLimits``, and blind to cut-off
/// elements.
@Suite("Render limits: session")
@MainActor
struct SessionLimitsTests {
    @Test func deepSameRootUpdatesStayWithinLimits() {
        let field = HostileSpecs.requiredField(watching: "deep")
        let session = FormSession(spec: HostileSpecs.chain(200_000, leaf: field), renderLimits: RenderLimits(maxDepth: 2))
        // Same root: state merges, validation reconciles and watchers are re-checked.
        session.spec = HostileSpecs.chain(200_000, leaf: ["type": "Text", "props": ["content": "changed"]])
        session.spec = HostileSpecs.chain(200_000, leaf: field)
        session.store.set("typed", at: "/name")
        session.store.set(true, at: "/trigger")
        #expect(session.validateAll())
        #expect(session.visibleFields.isEmpty)
        #expect(session.renderPlan.elementCount == 2)
        ScreenHosting.mount(session)
        session.spec = HostileSpecs.chain(200_000, leaf: ["type": "Text", "props": ["content": "again"]])
        ScreenHosting.mount(session)
    }

    @Test func hostileUpdatesStayWithinBudget() {
        // Few enough elements that the deep HStack/VStack alternation of `exponential` lays out
        // quickly on iOS too; planning still walks the full hostile graphs.
        let limits = RenderLimits(maxElements: 500)
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            for spec in [
                HostileSpecs.exponential(levels: 60),
                HostileSpecs.exponential(levels: 12, fanOut: 100_000),
                HostileSpecs.junkReferences(300_000),
            ] {
                let session = FormSession(spec: spec, renderLimits: limits)
                session.spec = Spec(json: spec.json.merging(state: ["edited": true]))
                session.store.set("x", at: "/name")
                session.validateAll()
                ScreenHosting.mount(session)
            }
        }
        #expect(elapsed < .seconds(20))
    }

    @Test func childReferencesAreBounded() {
        // Deep enough to reach the fanned-out leaves 13 levels down.
        let limits = RenderLimits(maxDepth: 32, maxElements: 1_000)
        let shared = RenderPlan(spec: HostileSpecs.exponential(levels: 12, fanOut: 100_000), limits: limits)
        #expect(shared.elementCount <= 1_000)
        #expect(shared.skippedReferences <= 1_000)
        #expect(shared.truncations.contains(.references))

        let junk = RenderPlan(spec: HostileSpecs.junkReferences(300_000), limits: limits)
        #expect(junk.truncations == [.references])
        #expect(junk.skippedReferences == 1_000)
        #expect(junk.childLimit(at: ["root"]) == 1_001, "the root's first 1,001 references are visited")
        #expect(junk.instances.map(\.key) == ["root", "x"])
    }

    @Test func cutOffFieldsAreNotValidated() async {
        let deep = screenSpec([
            "root": ["type": "VStack", "children": ["middle"]],
            "middle": ["type": "VStack", "children": ["field"]],
            "field": HostileSpecs.requiredField(),
        ])
        let session = FormSession(spec: deep, renderLimits: RenderLimits(maxDepth: 2))
        #expect(session.visibleFields.isEmpty)
        #expect(session.validateAll(), "a field beyond maxDepth cannot be filled, so it is not validated")
        var submitted = 0
        session.actions.register("submit") { _, _ in submitted += 1 }
        await session.perform("submit")
        #expect(submitted == 1)

        session.renderLimits = .standard
        #expect(session.visibleFields.map(\.key) == ["field"])
        #expect(!session.validateAll())

        let wide = screenSpec([
            "root": ["type": "VStack", "children": ["text", "field"]],
            "text": ["type": "Text"],
            "field": HostileSpecs.requiredField(),
        ])
        let cut = FormSession(spec: wide, renderLimits: RenderLimits(maxElements: 2))
        #expect(cut.visibleFields.isEmpty)
        #expect(cut.validateAll(), "a field past maxElements is not validated")
    }

    @Test func cutOffWatchersDoNotFire() async {
        let spec = screenSpec([
            "root": ["type": "VStack", "children": ["inside", "middle"]],
            "inside": HostileSpecs.requiredField(watching: "inside"),
            "middle": ["type": "VStack", "children": ["outside"]],
            "outside": HostileSpecs.requiredField(watching: "outside"),
        ])
        let session = FormSession(spec: spec, renderLimits: RenderLimits(maxDepth: 2))
        var pings: [String] = []
        session.actions.register("ping") { params, _ in pings.append(params["from"]?.stringValue ?? "") }
        session.store.set(true, at: "/trigger")
        #expect(await eventually { !pings.isEmpty })
        for _ in 0..<50 { await Task.yield() }
        #expect(pings == ["inside"])
    }
}

/// Limits set at runtime are normalized, and every change of the plan reconciles validation.
@Suite("Render limits: runtime changes")
@MainActor
struct RuntimeLimitTests {
    @Test func limitsCannotBeDisabled() {
        var limits = RenderLimits.standard
        limits.maxElements = 0
        limits.maxDepth = -4
        #expect(limits == RenderLimits(maxDepth: 1, maxElements: 1))
        limits.maxNestedFrames = -1
        #expect(limits.maxNestedFrames == 0)
        #expect(RenderLimits(maxNestedFrames: -3).maxNestedFrames == 0)

        let session = FormSession(spec: HostileSpecs.chain(10))
        session.renderLimits.maxElements = 0
        #expect(session.renderLimits.maxElements == 1)
        #expect(session.renderPlan.elementCount == 1, "a non-positive budget renders the root only")
        session.renderLimits.maxDepth = -1
        #expect(session.renderPlan.elementCount == 1)
    }

    @Test func limitChangesReconcileValidation() {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["middle"]],
            "middle": ["type": "VStack", "children": ["field"]],
            "field": HostileSpecs.requiredField(),
        ]))
        #expect(!session.validateAll())
        #expect(session.validation.field("/name").errors == ["Required"])

        session.renderLimits.maxDepth = 2
        #expect(session.validation.field("/name").errors.isEmpty, "a cut-off field drops its result")
        session.renderLimits.maxDepth = 32
        #expect(session.validation.field("/name").errors.isEmpty, "raising the limit does not restore the old error")
        #expect(!session.validation.field("/name").validated)
        #expect(!session.validateAll())
    }
}

/// Session work on a state change or a spec assignment follows the watchers, fields and render
/// budget, not the size of the spec.
@Suite("Session scaling")
@MainActor
struct SessionScalingTests {
    /// A VStack of `watchers` Texts that each watch `/trigger`, plus `idle` Texts that don't.
    private func watchingSpec(watchers: Int, idle: Int = 0) -> Spec {
        var elements: [String: JSONValue] = [:]
        var children: [JSONValue] = []
        for index in 0..<watchers {
            elements["w\(index)"] = ["type": "Text", "watch": ["/trigger": ["action": "ping"]]]
            children.append(.string("w\(index)"))
        }
        for index in 0..<idle {
            elements["i\(index)"] = ["type": "Text"]
            children.append(.string("i\(index)"))
        }
        elements["root"] = ["type": "VStack", "children": .array(children)]
        return screenSpec(elements)
    }

    #if DEBUG
    /// Fires every watcher once; returns the visibility evaluations dispatch and the
    /// currentness checks around each action needed. A watcher that never fires fails the test
    /// (bounded wait) instead of hanging it.
    private func dispatchCost(watchers: Int, idle: Int = 0) async -> Int {
        let session = FormSession(spec: watchingSpec(watchers: watchers, idle: idle))
        var pings = 0
        session.actions.register("ping") { _, _ in pings += 1 }
        session.store.set(true, at: "/trigger")
        let fired = await eventually { pings >= watchers }
        #expect(fired, "\(pings) of \(watchers) watchers fired")
        for _ in 0..<20 { await Task.yield() }
        return session.watcherMountChecks
    }

    @Test func watcherDispatchGrowsLinearly() async {
        let small = await dispatchCost(watchers: 250)
        let large = await dispatchCost(watchers: 1_000)
        // Four times the watchers: linear work grows about 4×, per-check rescans 16×.
        #expect(large <= small * 5, "dispatch cost \(small) → \(large)")
        #expect(large <= 1_000 * 8, "a few checks per watcher, each of its instance and the root: \(large)")
    }

    /// An element shared by many parents is one watcher: the index lists each watched pointer
    /// once per element, not once per place the element renders.
    @Test func sharedWatchersAreIndexedOncePerElement() async {
        let pointers = 200
        var watch: [String: JSONValue] = [:]
        for index in 0..<pointers {
            watch["/p\(index)"] = ["action": "ping"]
        }
        let leaf: JSONValue = ["type": "Text", "watch": .object(watch)]
        let session = FormSession(
            spec: HostileSpecs.exponential(levels: 10, leaf: leaf), renderLimits: RenderLimits(maxDepth: 32)
        )
        let plan = session.renderPlan
        #expect(plan.instancesByKey["x"]?.count == 1_024, "the leaf renders in 1,024 places")
        let entries = plan.watchingKeys.values.reduce(0) { $0 + $1.count }
        #expect(entries == pointers, "index entries: \(entries)")

        var pings = 0
        session.actions.register("ping") { _, _ in pings += 1 }
        session.store.set(true, at: "/p7")
        let fired = await eventually { pings >= 1 }
        #expect(fired)
        for _ in 0..<20 { await Task.yield() }
        #expect(pings == 1, "one watcher, fired once")
    }

    @Test func watcherDispatchIgnoresElementsThatDontWatch() async {
        let alone = await dispatchCost(watchers: 50)
        let crowded = await dispatchCost(watchers: 50, idle: 5_000)
        #expect(crowded == alone, "5,000 idle elements changed the dispatch cost: \(alone) → \(crowded)")
    }
    #endif

    /// Assigning a spec never compares it element by element with the previous one, so content
    /// past the render limits adds no work.
    @Test func specAssignmentDoesNotWalkContentPastTheLimits() {
        let references = JSONValue.array(Array(repeating: "x", count: 1_000_000))
        let document: JSONValue = [
            "root": "root",
            "elements": ["root": ["type": "VStack", "children": references], "x": ["type": "Text"]],
        ]
        let first = Spec(json: document), second = Spec(json: document)
        let clock = ContinuousClock()
        let comparison = clock.measure { #expect(first == second) }

        let session = FormSession(spec: first, renderLimits: RenderLimits(maxElements: 10))
        let assignment = clock.measure {
            session.spec = second
            session.spec = second
            _ = session.visibleFields
        }
        #expect(session.renderPlan.elementCount == 2)
        #expect(session.renderPlan.skippedReferences == 10, "the plan stops at the budget")
        #expect(assignment * 10 < comparison, "assignment \(assignment) vs one structural comparison \(comparison)")
    }
}

private extension JSONValue {
    /// The spec document with `state` replaced.
    func merging(state: JSONValue) -> JSONValue {
        guard case .object(var members) = self else { return self }
        members["state"] = state
        return .object(members)
    }
}
