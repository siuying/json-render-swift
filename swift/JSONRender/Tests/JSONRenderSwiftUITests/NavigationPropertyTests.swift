import Foundation
import Testing
@testable import JSONRenderSwiftUI

/// Seeded random runs mixing navigation (push, pop, deep links, tab switches, presenting and
/// dismissing a sheet, streamed paths) with edits and list changes, and a differential test of
/// `submit`'s scope against a from-scratch reference.
@Suite("Navigation: properties")
@MainActor
struct NavigationPropertyTests {
    private typealias Random = IdentityPropertyTests.Random

    // MARK: Identity with navigation

    /// Tab one: a stack whose root lists `/rows` (each row an unbound draft) and whose `detail`
    /// destination has a draft and a sheet with a draft. Tab two: a draft.
    static func appSpec(path: JSONValue, rows: JSONValue) -> Spec {
        screenSpec([
            "tabs": ["type": "TabView", "props": ["selection": ["$bindState": "/nav/tab"]], "children": ["one", "two"]],
            "one": ["type": "Tab", "props": ["title": "One", "value": "one"], "children": ["stack"]],
            "stack": ["type": "NavigationStack", "props": ["path": ["$bindState": "/nav/path"]], "children": ["list", "detail"]],
            "list": ["type": "VStack", "repeat": ["statePath": "/rows", "key": "id"], "children": ["rowDraft"]],
            "rowDraft": ["type": "TextField", "props": ["label": ["$item": "id"]]],
            "detail": ["type": "NavigationDestination", "props": ["route": "detail"], "children": ["screenDraft", "sheet"]],
            "screenDraft": ["type": "TextField", "props": ["label": "Draft"]],
            "sheet": ["type": "Sheet", "props": ["isPresented": ["$bindState": "/ui/sheet"]], "children": ["sheetDraft"]],
            "sheetDraft": ["type": "TextField", "props": ["label": "Sheet"]],
            "two": ["type": "Tab", "props": ["title": "Two", "value": "two"], "children": ["twoDraft"]],
            "twoDraft": ["type": "TextField", "props": ["label": "Two"]],
        ], root: "tabs", state: ["nav": ["tab": "one", "path": path], "rows": rows, "ui": ["sheet": false]])
    }

    static let ids = ["a", "b", "c", "d"]

    /// After every step: a value typed into a lifetime is found only through that lifetime, and only
    /// while it lives; a retained binding of an ended lifetime writes nothing; every live lifetime is
    /// planned; a tab switch (or a write to the selection) ends nothing.
    @Test(arguments: 0..<150)
    func noEffectLandsInAnotherScopeOrAfterEviction(_ seed: Int) async {
        var random = Random(state: UInt64(seed) &* 0x2545_F491 &+ 7)
        let rows = JSONValue.array(Self.ids.filter { _ in random.chance(60) }.map { ["id": .string($0)] })
        var seedPath: JSONValue = random.chance(30) ? [NavigationTests.entry("a")] : []
        let session = FormSession(spec: Self.appSpec(path: seedPath, rows: rows), screenSemantics: true)
        /// Every value typed, with the lifetime it was typed into.
        var typed: [(lifetime: InstanceLifetime, value: JSONValue)] = []
        var retained: [(lifetime: InstanceLifetime, write: (JSONValue) -> Void)] = []
        var log: [String] = []

        for step in 0..<30 {
            let before = Set(session.localValues.all.filter(\.isLive).map(\.id))
            var switchedTab = false
            switch random.int(0..<11) {
            case 0, 1:
                let id = random.pick(Self.ids)!
                log.append("push \(id)")
                await session.perform("push", params: ["route": "detail", "id": .string(id)])
            case 2:
                log.append("pop")
                await session.perform("pop")
            case 3:
                let path = JSONValue.array(Self.ids.filter { _ in random.chance(40) }.map { NavigationTests.entry($0) })
                log.append("deep link \(path)")
                session.store.set(path, at: "/nav/path")
            case 4:
                let tab = random.pick(["one", "two"])!
                log.append("select \(tab)")
                switchedTab = true
                await session.perform("selectTab", params: ["tab": .string(tab)])
            case 5:
                let presented = random.chance(50)
                log.append("sheet \(presented)")
                session.store.set(.bool(presented), at: "/ui/sheet")
            case 6:
                let list = JSONValue.array(Self.ids.shuffled(using: &random).filter { _ in random.chance(60) }.map { ["id": .string($0)] })
                log.append("rows \(list)")
                session.store.set(list, at: "/rows")
            case 7:
                // A streamed same-root update, changing the seed path or not.
                let newPath: JSONValue = random.chance(50) ? seedPath : [NavigationTests.entry(random.pick(Self.ids)!)]
                log.append("stream path \(newPath)")
                session.spec = Self.appSpec(path: newPath, rows: rows).withState(session.initialState.setting(newPath, at: "/nav/path"))
                seedPath = newPath
            default:
                // Type into a planned draft, keeping a binding to it.
                let plan = session.renderPlan
                let drafts = plan.instances.indices.filter { ["rowDraft", "screenDraft", "sheetDraft", "twoDraft"].contains(plan.instances[$0].key) }
                guard let instance = random.pick(drafts) else { continue }
                let lifetime = session.lifetime(at: plan.path(to: instance))
                let value = JSONValue.string("typed \(step) into \(lifetime.id)")
                log.append("type \(lifetime.path)")
                lifetime.set(value, for: "value")
                typed.removeAll { $0.lifetime === lifetime }
                typed.append((lifetime, value))
                let context = ComponentContext(
                    key: plan.instances[instance].key, element: session.spec!.elements[plan.instances[instance].key]!,
                    props: Props([:]), session: session, bindings: [:], path: lifetime.path, itemScope: plan.instances[instance].scope
                )
                let binding = context.binding("value", emitsChange: false)
                retained.append((lifetime, { binding.wrappedValue = $0 }))
            }
            let context = "seed \(seed) step \(step)\n\(log.joined(separator: "\n"))"

            // Retained bindings of ended lifetimes write nothing.
            let state = session.store.peek(at: "")
            for handle in retained where !handle.lifetime.isLive {
                handle.write("late write")
            }
            #expect(session.store.peek(at: "") == state, "\(context)")

            for (lifetime, value) in typed {
                let now = session.lifetime(at: lifetime.path)
                if lifetime.isLive {
                    #expect(now === lifetime && now.value("value") == value, "\(lifetime.path)\n\(context)")
                } else {
                    #expect(now !== lifetime && now.value("value") != value && now.value("value") != "late write", "\(lifetime.path)\n\(context)")
                }
            }
            let plan = session.renderPlan
            for lifetime in session.localValues.all where lifetime.isLive {
                #expect(plan.instance(at: lifetime.path) != nil, "live lifetime off the plan \(lifetime.path)\n\(context)")
            }
            if switchedTab {
                let after = Set(session.localValues.all.filter(\.isLive).map(\.id))
                #expect(before.isSubset(of: after), "a tab switch ended lifetimes\n\(context)")
            }
            // The plan has exactly the screens the path names, and the sheet's draft while presented.
            let path = session.store.peek(at: "/nav/path")?.arrayValue ?? []
            let screens = plan.instancesByKey["screenDraft"]?.count ?? 0
            #expect(screens == path.count, "\(context)")
            let sheets = plan.instancesByKey["sheetDraft"]?.count ?? 0
            #expect(sheets == (session.store.peek(at: "/ui/sheet") == true ? path.count : 0), "\(context)")
        }
    }

    // MARK: Submit scope

    /// Random apps of forms, tabs, sheets, split views and pushed screens, with a submit button in each place:
    /// the fields a submit validates equal a reference worked out from instance paths, element types
    /// and state alone.
    @Test(arguments: 0..<300)
    func submitFieldsEqualAReference(_ seed: Int) {
        var random = Random(state: UInt64(seed) &* 0x9E37_79B9 &+ 101)
        var elements: [String: JSONValue] = [:]
        var state: [String: JSONValue] = ["show": .bool(random.chance(70)), "nav": ["tab": .string(random.pick(["t0", "t1", "none"])!)], "ui": [:]]
        var counter = 0
        /// A random subtree; returns its key.
        func node(_ depth: Int) -> String {
            counter += 1
            let key = "n\(counter)"
            let kind = depth >= 4 ? 0 : random.int(0..<10)
            switch kind {
            case 0, 1:
                elements[key] = ["type": "TextField", "props": [
                    "label": .string(key), "value": ["$bindState": .string("/f/\(key)")],
                    "checks": [["type": "required", "message": "Required"]],
                ], "visible": random.chance(20) ? ["$state": "/show"] : .bool(true)]
            case 2:
                elements[key] = ["type": "Button", "props": ["label": .string(key)], "on": ["press": ["action": "submit"]]]
            case 3:
                elements[key] = ["type": "Form", "children": .array((0..<random.int(1..<4)).map { _ in .string(node(depth + 1)) })]
            case 4:
                let presented = random.chance(60)
                state["ui"] = (state["ui"] ?? [:]).setting(.bool(presented), at: "/\(key)")
                elements[key] = ["type": "Sheet", "props": ["isPresented": ["$bindState": .string("/ui/\(key)")]],
                                 "children": .array((0..<random.int(1..<3)).map { _ in .string(node(depth + 1)) })]
            case 5:
                let tabs = (0..<2).map { index -> JSONValue in
                    let tab = "\(key)t\(index)"
                    elements[tab] = ["type": "Tab", "props": ["title": "T", "value": .string("t\(index)")], "children": [.string(node(depth + 1))]]
                    return .string(tab)
                }
                elements[key] = ["type": "TabView", "props": ["selection": ["$bindState": "/nav/tab"]], "children": .array(tabs)]
            case 6:
                let destination = "\(key)d"
                elements[destination] = ["type": "NavigationDestination", "props": ["route": "r"], "children": .array((0..<2).map { _ in .string(node(depth + 1)) })]
                state["nav"] = (state["nav"] ?? [:]).setting(.array((0..<random.int(0..<3)).map { NavigationTests.entry("e\($0)", "r") }), at: "/\(key)")
                elements[key] = ["type": "NavigationStack", "props": ["path": ["$bindState": .string("/nav/\(key)")]],
                                 "children": [.string(node(depth + 1)), .string(destination)]]
            case 7:
                elements[key] = ["type": "NavigationSplitView", "children": .array((0..<random.int(2..<4)).map { _ in .string(node(depth + 1)) })]
            default:
                elements[key] = ["type": "VStack", "children": .array((0..<random.int(1..<4)).map { _ in .string(node(depth + 1)) })]
            }
            return key
        }
        let root = node(0)
        let session = FormSession(spec: screenSpec(elements, root: root, state: .object(state)), screenSemantics: true)
        let spec = session.spec!
        let plan = session.renderPlan
        let live = session.store.peek(at: "") ?? [:]

        func type(_ step: InstancePath.Step) -> String? { spec.elements[step.key]?.type }
        func prefix(_ path: InstancePath, _ count: Int) -> InstancePath { InstancePath(scope: .main, steps: Array(path.steps.prefix(count))) }
        /// A tab (at `depth` of `path`) is shown when its tab view's selection names it, or names no
        /// tab and it is the first.
        func isShownTab(_ path: InstancePath, _ depth: Int) -> Bool {
            let tabView = spec.elements[path.steps[depth - 1].key]!
            let selection = live.value(at: "/nav/tab")?.stringValue
            let values = tabView.children.map { spec.elements[$0]?.props["value"]?.stringValue }
            let own = spec.elements[path.steps[depth].key]?.props["value"]?.stringValue
            return values.contains(selection) ? own == selection : tabView.children.first == path.steps[depth].key
        }
        /// Every element on the path passes its `visible` condition.
        func isVisible(_ path: InstancePath) -> Bool {
            path.steps.allSatisfy { step in Visibility.evaluate(spec.elements[step.key]?.visible, state: live) }
        }
        // A `Form` is no boundary; a screen and a split-view column are.
        let boundaries: Set<String> = ["Tab", "Sheet", "NavigationDestination"]
        func isBoundary(_ path: InstancePath, _ depth: Int) -> Bool {
            boundaries.contains(type(path.steps[depth - 1]) ?? "") || (depth >= 2 && type(path.steps[depth - 2]) == "NavigationSplitView")
        }

        for trigger in plan.instancesByKey.flatMap({ key, instances in spec.elements[key]?.type == "Button" ? instances : [] }) {
            let triggerPath = plan.path(to: trigger)
            // Reference: the nearest boundary on the trigger's own path, else the whole plan.
            let scopeDepth = (1...triggerPath.count).reversed().first { isBoundary(triggerPath, $0) }
            var expected: Set<InstancePath> = []
            for field in plan.fieldInstances {
                let path = plan.path(to: field)
                guard isVisible(path) else { continue }
                if let scopeDepth { guard path.count >= scopeDepth, prefix(path, scopeDepth) == prefix(triggerPath, scopeDepth) else { continue } }
                // Another screen nested below the scope: a sheet or pushed screen strictly between them.
                let scopeIndex = (scopeDepth ?? 0) - 1
                let nested = path.steps.indices.dropLast().contains {
                    $0 > scopeIndex && ["Sheet", "NavigationDestination"].contains(type(path.steps[$0]) ?? "")
                }
                if nested { continue }
                if (1..<path.count).contains(where: { type(path.steps[$0]) == "Tab" && !isShownTab(path, $0) }) { continue }
                expected.insert(path)
            }
            let actual = session.submitFields(trigger: triggerPath, scope: nil)
            // Plain fields are listed once per element: compare by element key and pointer.
            let expectedKeys = Set(expected.map { $0.steps.last!.key })
            #expect(Set(actual.map(\.key)) == expectedKeys, "seed \(seed) trigger \(triggerPath) actual \(actual.map(\.key).sorted()) expected \(expectedKeys.sorted())\nstate \(live)\n\(spec.json["elements"]!)")
        }
    }
}

private extension Spec {
    /// The spec with `state` replaced.
    func withState(_ state: JSONValue) -> Spec {
        Spec(json: json.setting(state, at: "/state"))
    }
}
