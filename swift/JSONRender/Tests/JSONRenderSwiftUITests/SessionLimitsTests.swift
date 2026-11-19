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
    /// The leaves list `fanOut` references to one Text.
    static func exponential(levels: Int, fanOut: Int = 1) -> Spec {
        var elements: [String: JSONValue] = [:]
        for level in 0..<levels {
            let children: JSONValue = [.string("a\(level + 1)"), .string("b\(level + 1)")]
            elements["a\(level)"] = ["type": "VStack", "children": children]
            elements["b\(level)"] = ["type": "HStack", "children": children]
        }
        let leaves = JSONValue.array(Array(repeating: "x", count: fanOut))
        elements["a\(levels)"] = ["type": "VStack", "children": leaves]
        elements["b\(levels)"] = ["type": "VStack", "children": leaves]
        elements["x"] = ["type": "Text", "props": ["content": "x"]]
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
        let limits = RenderLimits(maxElements: 1_000)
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
        while pings.isEmpty { await Task.yield() }
        for _ in 0..<50 { await Task.yield() }
        #expect(pings == ["inside"])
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
