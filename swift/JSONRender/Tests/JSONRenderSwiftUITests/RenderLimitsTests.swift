import Foundation
import SwiftUI
import Testing
@testable import JSONRenderSwiftUI

@Suite("Render limits")
@MainActor
struct RenderLimitsTests {
    /// `count` VStacks nested in a chain, ending in a Text.
    private func chain(_ count: Int) -> Spec {
        var elements: [String: JSONValue] = [:]
        for index in 0..<count {
            elements["n\(index)"] = ["type": "VStack", "children": [.string("n\(index + 1)")]]
        }
        elements["n\(count)"] = ["type": "Text", "props": ["content": "leaf"]]
        return screenSpec(elements, root: "n0")
    }

    /// Each level lists the next level's key twice under two different keys, so the rendered
    /// tree has 2^levels leaves from about 2 × levels elements.
    private func exponential(levels: Int) -> Spec {
        var elements: [String: JSONValue] = [:]
        for level in 0..<levels {
            let children: JSONValue = [.string("a\(level + 1)"), .string("b\(level + 1)")]
            elements["a\(level)"] = ["type": "VStack", "children": children]
            elements["b\(level)"] = ["type": "HStack", "children": children]
        }
        elements["a\(levels)"] = ["type": "Text", "props": ["content": "a"]]
        elements["b\(levels)"] = ["type": "Text", "props": ["content": "b"]]
        return screenSpec(elements, root: "a0")
    }

    @Test func ordinarySpecsAreNotLimited() throws {
        let spec = Spec(json: try Fixtures.json("specs/registration.json"))
        let plan = RenderPlan(spec: spec, limits: .standard)
        #expect(plan.truncations.isEmpty)
        #expect(plan.elementCount == spec.elements.count)
        #expect(plan.childLimit(at: ["form"]) == nil)
    }

    @Test func depthIsCut() {
        let plan = RenderPlan(spec: chain(100), limits: RenderLimits(maxDepth: 5))
        #expect(plan.truncations == [.depth])
        #expect(plan.elementCount == 5)
        #expect(plan.childLimit(at: ["n0", "n1", "n2", "n3"]) == nil)
        #expect(plan.childLimit(at: ["n0", "n1", "n2", "n3", "n4"]) == 0)
    }

    @Test func sharedChildrenCountOncePerPlace() {
        let spec = exponential(levels: 40)
        let plan = RenderPlan(spec: spec, limits: RenderLimits(maxDepth: 64, maxElements: 100))
        #expect(plan.truncations == [.elements])
        #expect(plan.elementCount == 100)
        // Pre-order: the first branch is followed down to the leaves, so the cut sits on that path.
        var path = ["a0"]
        for level in 1...40 { path.append("a\(level)") }
        #expect(plan.childLimit(at: ["a0"]) == 1, "only the first child of the root renders")
        #expect(plan.childLimit(at: InstancePath(keys: Array(path.prefix(2)))) != nil)
    }

    @Test func elementsBudgetCutsAtTheExactInstance() {
        // root → [x, y, z], each a leaf: with 3 elements, root + x + y render.
        let spec = screenSpec([
            "root": ["type": "VStack", "children": ["x", "y", "z", "y"]],
            "x": ["type": "Text"], "y": ["type": "Text"], "z": ["type": "Text"],
        ])
        let plan = RenderPlan(spec: spec, limits: RenderLimits(maxElements: 3))
        #expect(plan.elementCount == 3)
        #expect(plan.childLimit(at: ["root"]) == 2)
        #expect(RenderPlan(spec: spec, limits: RenderLimits(maxElements: 4)).truncations.isEmpty, "duplicates render once")
    }

    @Test func cyclesAndMissingChildrenAreNotCounted() {
        let spec = screenSpec([
            "root": ["type": "VStack", "children": ["root", "ghost", "loop"]],
            "loop": ["type": "VStack", "children": ["root", "loop", "leaf"]],
            "leaf": ["type": "Text"],
        ])
        let plan = RenderPlan(spec: spec, limits: .standard)
        #expect(plan.truncations.isEmpty)
        #expect(plan.elementCount == 3)
        #expect(RenderPlan(spec: nil, limits: .standard).elementCount == 0)
        #expect(RenderPlan(spec: screenSpec([:], root: "missing"), limits: .standard).elementCount == 0)
    }

    /// Chosen with `LayoutDepthBenchmark` (see ``RenderLimits``): the worst-case nesting they
    /// admit lays out within 250 ms in a release build on an iOS 26.2 simulator.
    @Test func defaultsBoundTheWorstCaseLayout() {
        #expect(RenderLimits.standard == RenderLimits(maxDepth: 11, maxElements: 10_000, maxNestedFrames: 4))
        #expect(FormSession().renderLimits == .standard)
    }

    @Test func limitsAreAtLeastOne() {
        #expect(RenderLimits(maxDepth: 0, maxElements: -3) == RenderLimits(maxDepth: 1, maxElements: 1))
        let plan = RenderPlan(spec: chain(3), limits: RenderLimits(maxDepth: 0, maxElements: 0))
        #expect(plan.elementCount == 1, "the root always renders")
    }

    @Test func hostileSpecsRenderWithinBudget() {
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            ScreenHosting.mount(FormSession(spec: chain(5_000)))
            ScreenHosting.mount(FormSession(spec: exponential(levels: 60)), limits: RenderLimits(maxElements: 500))
            ScreenHosting.mount(FormSession(spec: exponential(levels: 60)), registry: .standard,
                                limits: RenderLimits(maxDepth: 12, maxElements: 300))
        }
        #expect(elapsed < .seconds(30))
    }

    @Test func thePlanFollowsStreamedSpecs() {
        let session = FormSession(spec: chain(3))
        let limits = RenderLimits(maxDepth: 2)
        #expect(session.renderPlan(limits: limits).elementCount == 2)
        session.spec = chain(1)
        #expect(session.renderPlan(limits: limits).elementCount == 2)
        #expect(session.renderPlan(limits: .standard).elementCount == 2)
        session.spec = chain(0)
        #expect(session.renderPlan(limits: .standard).elementCount == 1)
    }
}
