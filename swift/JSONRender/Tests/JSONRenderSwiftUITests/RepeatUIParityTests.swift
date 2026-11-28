import Foundation
import Testing
@testable import JSONRenderSwiftUI

/// `fixtures/parity/repeat-ui.json`: how `@json-render/react` renders `repeat` (generated from
/// `@json-render/core`), compared with what the SwiftUI session plans and mounts.
@Suite("Core parity: repeat in the SwiftUI renderer")
struct RepeatUIParityTests {
    static let cases = Fixtures.parityCases("repeat-ui")

    @Test func fixturesPresent() {
        #expect(Self.cases.count >= 15)
    }

    @Test("repeat-ui", arguments: cases)
    @MainActor
    func repeatUICase(_ testCase: ParityCase) throws {
        switch testCase["fn"]?.stringValue {
        case "splitRepeatVisibility":
            let split = Visibility.splitRepeat(testCase["condition"])
            #expect(split.container == testCase["expected"]?["container"])
            #expect(split.itemFilter == testCase["expected"]?["itemFilter"])
        case "renderUITree":
            let spec = Spec(json: try #require(testCase["spec"]))
            #expect(Self.tree(spec) == testCase["expected"])
        case let fn:
            Issue.record("Unknown fn \(fn ?? "nil")")
        }
    }

    /// The mounted instances of the session's plan, as the fixture's node tree. Every type
    /// renders its children here, as in the fixture.
    @MainActor
    static func tree(_ spec: Spec) -> JSONValue? {
        let state = spec.state ?? [:]
        let plan = RenderPlan(spec: spec, state: state, limits: .standard, childPolicy: ChildPolicy(childless: [], registered: nil))
        var mounts = MountResolver(plan: plan, spec: spec, state: state)
        func node(_ index: Int) -> JSONValue? {
            guard mounts.isMounted(index) else { return nil }
            let instance = plan.instances[index]
            guard let element = spec.elements[instance.key] else { return nil }
            let scope = instance.scope?.repeatScope(in: state)
            var members: [String: JSONValue] = [
                "key": .string(instance.key),
                "type": .string(element.type),
                "props": .object(Expressions.resolveProps(element.props, state: state, scope: scope)),
                "bindings": .object(Expressions.bindings(in: element.props, scope: scope).mapValues(JSONValue.string)),
                "children": .array(plan.children[index].compactMap(node)),
            ]
            if let itemScope = instance.scope {
                members["scope"] = ["index": .number(Double(itemScope.index)), "basePath": .string(itemScope.basePath)]
            }
            switch instance.item {
            case .key(let key, _)?: members["itemKey"] = .string(key)
            case .index(let index)?: members["itemKey"] = .string(String(index))
            case nil: break
            }
            return .object(members)
        }
        return plan.instances.isEmpty ? nil : node(0)
    }
}
