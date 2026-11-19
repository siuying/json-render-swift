import Foundation
import Testing
@testable import JSONRenderSwiftUI

/// Specs with a `repeat` element over `/todos`.
enum RepeatSpecs {
    /// A required text field bound to the item's `title`, plus a note field nobody binds.
    static let titleField: JSONValue = [
        "type": "TextField",
        "props": [
            "label": ["$item": "title"],
            "value": ["$bindItem": "title"],
            "checks": [["type": "required", "message": "Title is required"]],
        ],
    ]

    static func item(_ id: String, _ title: String = "") -> JSONValue {
        ["id": .string(id), "title": .string(title)]
    }

    /// `list` (a VStack repeating over `/todos` with `key`) whose children are `rowChildren`.
    static func todos(
        _ items: [JSONValue], key: String? = "id", rowChildren: [String: JSONValue] = ["title": titleField],
        listType: String = "VStack", listVisible: JSONValue? = nil, extraState: [String: JSONValue] = [:]
    ) -> Spec {
        var repeatConfig: [String: JSONValue] = ["statePath": "/todos"]
        if let key { repeatConfig["key"] = .string(key) }
        var list: [String: JSONValue] = [
            "type": .string(listType), "repeat": .object(repeatConfig),
            "children": .array(rowChildren.keys.sorted().map { JSONValue.string($0) }),
        ]
        if let listVisible { list["visible"] = listVisible }
        var elements = rowChildren
        elements["root"] = ["type": "VStack", "children": ["list"]]
        elements["list"] = .object(list)
        var state = extraState
        state["todos"] = .array(items)
        return screenSpec(elements, state: .object(state))
    }
}

/// How the plan expands `repeat`: one instance per item and child, identified by the item.
@Suite("Repeat: plan")
@MainActor
struct RepeatPlanTests {
    private func plan(_ spec: Spec, limits: RenderLimits = .standard) -> RenderPlan {
        RenderPlan(spec: spec, state: spec.state ?? [:], limits: limits)
    }

    private func itemPaths(_ plan: RenderPlan, key: String = "title") -> [String] {
        (plan.instancesByKey[key] ?? []).map { plan.path(to: $0).description }
    }

    @Test func childrenRenderOncePerItemIdentifiedByKey() {
        let plan = plan(RepeatSpecs.todos([RepeatSpecs.item("a"), RepeatSpecs.item("b")]))
        #expect(itemPaths(plan) == ["root/list/title[a]", "root/list/title[b]"])
        #expect(plan.elementCount == 4)
        let scopes = (plan.instancesByKey["title"] ?? []).map { plan.instances[$0].scope }
        #expect(scopes == [.init(index: 0, basePath: "/todos/0"), .init(index: 1, basePath: "/todos/1")])
        #expect(plan.fieldInstances.count == 2, "each row is a field")
    }

    @Test func itemsWithoutAUsableKeyAreIdentifiedByIndex() {
        let items: [JSONValue] = [
            ["id": "a"], ["id": .null], ["title": "no id"], ["id": ["nested": 1]], ["id": [1]], "plain", 7,
        ]
        let plan = plan(RepeatSpecs.todos(items))
        #expect(itemPaths(plan) == [
            "root/list/title[a]", "root/list/title[#1]", "root/list/title[#2]", "root/list/title[#3]",
            "root/list/title[#4]", "root/list/title[#5]", "root/list/title[#6]",
        ])
        let keyless = self.plan(RepeatSpecs.todos([RepeatSpecs.item("a"), RepeatSpecs.item("b")], key: nil))
        #expect(itemPaths(keyless) == ["root/list/title[#0]", "root/list/title[#1]"])
    }

    @Test func keysCoerceLikeJavaScriptAndDuplicatesAllRender() {
        let items: [JSONValue] = [["id": 1], ["id": "1"], ["id": true], ["id": "true"], ["id": 1.5], ["id": 1]]
        let plan = plan(RepeatSpecs.todos(items))
        #expect(itemPaths(plan) == [
            "root/list/title[1]", "root/list/title[1 (2)]", "root/list/title[true]", "root/list/title[true (2)]",
            "root/list/title[1.5]", "root/list/title[1 (3)]",
        ])
        let identities = (plan.instancesByKey["title"] ?? []).compactMap { plan.instances[$0].item }
        #expect(Set(identities).count == items.count, "every item has its own identity")
    }

    @Test func emptyMissingAndNonArrayTargetsRenderNoItems() {
        for state in [JSONValue.array([]), .null, "text", ["id": "a"], 3] {
            let spec = RepeatSpecs.todos([], extraState: [:])
            var json = spec.json
            json = json.setting(.object(["todos": state]), at: "/state")
            let plan = plan(Spec(json: json))
            #expect(plan.elementCount == 2, "root and the list render, no rows: \(state)")
            #expect(plan.repeatSources.count == 1)
        }
        let missing = RepeatSpecs.todos([])
        let plan = RenderPlan(spec: missing, state: [:], limits: .standard)
        #expect(plan.elementCount == 2)
    }

    @Test func itemRelativePathsOutsideARepeatRenderNoItems() {
        let spec = screenSpec([
            "root": ["type": "VStack", "repeat": ["statePath": ["$item": "rows"]], "children": ["t"]],
            "t": ["type": "Text"],
        ], state: ["rows": [1, 2]])
        #expect(plan(spec).elementCount == 1)
    }

    @Test func nestedRepeatsUseItemRelativePathsAndChainIdentities() {
        let spec = screenSpec([
            "root": ["type": "VStack", "repeat": ["statePath": "/groups", "key": "name"], "children": ["name", "items"]],
            "name": ["type": "Text", "props": ["content": ["$item": "name"]]],
            "items": ["type": "VStack", "repeat": ["statePath": ["$item": "items"], "key": "id"], "children": ["label"]],
            "label": ["type": "Text", "props": ["content": ["$item": "label"]]],
        ], state: [
            "groups": [
                ["name": "Fruit", "items": [["id": "apple", "label": "Apple"], ["id": "pear", "label": "Pear"]]],
                ["name": "Empty", "items": []],
                ["name": "Veg", "items": [["id": "kale", "label": "Kale"]]],
            ],
        ])
        let plan = plan(spec)
        #expect(itemPaths(plan, key: "label") == [
            "root/items[Fruit]/label[apple]", "root/items[Fruit]/label[pear]", "root/items[Veg]/label[kale]",
        ])
        let scopes = (plan.instancesByKey["label"] ?? []).map { plan.instances[$0].scope?.basePath }
        #expect(scopes == ["/groups/0/items/0", "/groups/0/items/1", "/groups/2/items/0"])
        #expect(plan.repeatSources.map(\.pointer) == ["/groups", "/groups/0/items", "/groups/1/items", "/groups/2/items"])
    }

    @Test func repeatOnTheRootElement() {
        let spec = screenSpec([
            "root": ["type": "VStack", "repeat": ["statePath": "/rows"], "children": ["t"]],
            "t": ["type": "Text", "props": ["content": ["$item": ""]]],
        ], state: ["rows": ["x", "y", "z"]])
        let plan = plan(spec)
        #expect(plan.elementCount == 4)
        #expect(itemPaths(plan, key: "t") == ["root/t[#0]", "root/t[#1]", "root/t[#2]"])
    }

    /// A million items plan no more than the budget: the walk stops at `maxElements` and never
    /// looks at the items past it.
    @Test func hugeArraysStopAtTheBudget() {
        let items = JSONValue.array((0..<1_000_000).map { ["id": .string("i\($0)"), "title": "t"] })
        var json = RepeatSpecs.todos([]).json
        json = json.setting(["todos": items], at: "/state")
        let spec = Spec(json: json)
        let clock = ContinuousClock()
        var plan: RenderPlan?
        let elapsed = clock.measure {
            plan = RenderPlan(spec: spec, state: spec.state ?? [:], limits: RenderLimits(maxElements: 1_000))
        }
        let planned = try! #require(plan)
        #expect(planned.elementCount == 1_000)
        #expect(planned.truncations == [.elements])
        #expect(planned.cut.contains(1), "the list is marked cut, so it draws the placeholder")
        #if DEBUG
        #expect(planned.itemsVisited <= 1_000, "items looked at: \(planned.itemsVisited)")
        #endif
        #expect(elapsed < .seconds(2), "\(elapsed)")

        // Children that are all missing still count against the reference budget.
        let ghost = Spec(json: json.setting(["ghost"], at: "/elements/list/children"))
        let ghostPlan = RenderPlan(spec: ghost, state: ghost.state ?? [:], limits: RenderLimits(maxElements: 1_000))
        #expect(ghostPlan.truncations == [.references])
        #expect(ghostPlan.skippedReferences == 1_000)
        #if DEBUG
        #expect(ghostPlan.itemsVisited <= 1_001)
        #endif

        // A repeat without children never looks at its items.
        let empty = Spec(json: json.setting([], at: "/elements/list/children"))
        let emptyPlan = RenderPlan(spec: empty, state: empty.state ?? [:], limits: .standard)
        #expect(emptyPlan.elementCount == 2)
        #if DEBUG
        #expect(emptyPlan.itemsVisited == 0)
        #endif
    }

    @Test func depthCountsElementsNotItems() {
        let spec = RepeatSpecs.todos([RepeatSpecs.item("a")])
        #expect(plan(spec, limits: RenderLimits(maxDepth: 3)).elementCount == 3, "root, list, a row")
        let cut = plan(spec, limits: RenderLimits(maxDepth: 2))
        #expect(cut.elementCount == 2)
        #expect(cut.truncations == [.depth])
    }

    /// core `splitRepeatVisibility`: on a `repeat` element outside any item, conditions on the item
    /// filter its items, the rest gate the element.
    @Test func itemConditionsOnTheRepeatElementFilterItems() {
        let items: [JSONValue] = [
            ["id": "a", "done": true], ["id": "b", "done": false], ["id": "c", "done": true],
        ]
        let gated = RepeatSpecs.todos(
            items, listVisible: [["$state": "/show"], ["$item": "done"]], extraState: ["show": true]
        )
        let plan = plan(gated)
        #expect(plan.elementCount == 5, "filtered items are planned (like hidden elements)")
        var mounts = MountResolver(plan: plan, spec: gated, state: gated.state ?? [:])
        let mounted = (plan.instancesByKey["title"] ?? []).filter { mounts.isMounted($0) }
        #expect(mounted.map { plan.path(to: $0).description } == ["root/list/title[a]", "root/list/title[c]"])
        #expect(FormField.fields(in: gated, state: gated.state ?? [:]).map(\.path) == ["/todos/0/title", "/todos/2/title"])

        var hidden = MountResolver(plan: plan, spec: gated, state: (gated.state ?? [:]).setting(false, at: "/show"))
        let listMounts = hidden.isMounted(1)
        #expect(!listMounts, "the state conjunct gates the list itself")
    }
}
