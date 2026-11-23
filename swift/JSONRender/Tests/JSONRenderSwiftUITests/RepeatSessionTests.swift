import Foundation
import SwiftUI
import Testing
@testable import JSONRenderSwiftUI

/// Repeated items in a session: identity across insert, remove and reorder; per-item
/// validation, bindings, events and watchers; and work that follows the items that changed.
@Suite("Repeat: session", .serialized)
@MainActor
struct RepeatSessionTests {
    private typealias Item = RepeatSpecs

    private func titles(_ session: FormSession) -> [String] {
        (session.store.peek(at: "/todos")?.arrayValue ?? []).map { $0["title"]?.stringValue ?? "" }
    }

    private func path(_ id: String, _ key: String = "title") -> InstancePath {
        InstancePath(scope: .main, steps: [.init(key: "root"), .init(key: "list"), .init(key: key, item: .key(id, occurrence: 0))])
    }

    private func keylessPath(_ index: Int, _ key: String = "title") -> InstancePath {
        InstancePath(scope: .main, steps: [.init(key: "root"), .init(key: "list"), .init(key: key, item: .index(index))])
    }

    // MARK: Identity

    @Test func unboundValuesAndValidationStayWithTheirItemThroughInsertRemoveAndReorder() async throws {
        let note: JSONValue = ["type": "TextField", "props": ["label": "Note"]]
        let session = FormSession(spec: Item.todos(
            [Item.item("a", "A"), Item.item("b"), Item.item("c", "C")],
            rowChildren: ["title": Item.titleField, "note": note]
        ))
        session.lifetime(at: path("b", "note")).set("note b", for: "value")
        #expect(!session.validateAll())
        let errors = { (id: String) in
            session.validation.field(for: try #require(session.visibleFields.first { $0.instance == self.path(id) })).errors
        }
        #expect(try errors("b") == ["Title is required"])
        #expect(try errors("a").isEmpty)

        // Insert at the front.
        session.store.set(.array([Item.item("z", "Z")] + (session.store.peek(at: "/todos")?.arrayValue ?? [])), at: "/todos")
        #expect(session.localValues.value("value", at: path("b", "note")) == "note b")
        #expect(try errors("b") == ["Title is required"], "b's error moved with b to index 2")
        #expect(session.visibleFields.first { $0.instance == path("b") }?.path == "/todos/2/title")

        // Reorder: reverse.
        session.store.set(.array((session.store.peek(at: "/todos")?.arrayValue ?? []).reversed()), at: "/todos")
        #expect(session.localValues.value("value", at: path("b", "note")) == "note b")
        #expect(try errors("b") == ["Title is required"])
        #expect(try errors("c").isEmpty)

        // Remove b through the removeState action.
        let index = try #require(session.visibleFields.firstIndex { $0.instance == path("b") })
        await session.perform("removeState", params: ["statePath": "/todos", "index": .number(Double(index))])
        #expect(session.localValues.value("value", at: path("b", "note")) == nil, "b's unbound value is evicted")
        #expect(!session.visibleFields.contains { $0.instance == path("b") })
        #expect(session.validateAll(), "every remaining item has a title")
        #expect(session.validation.count <= 3, "b's validation record is gone: \(session.validation.count)")

        // Re-adding an item with the same key starts fresh.
        await session.perform("pushState", params: ["statePath": "/todos", "value": Item.item("b")])
        #expect(session.localValues.value("value", at: path("b", "note")) == nil)
        #expect(try errors("b").isEmpty, "a new b has not been validated")
    }

    /// A keyless item is identified by its position, only while nothing can have moved it: edits
    /// inside items and appends keep its values; an insert in front, a removal or a reorder ends
    /// them instead of handing them to whatever item is at the position now.
    @Test func keylessItemsAreIdentifiedByPosition() {
        let session = FormSession(spec: Item.todos([Item.item("a"), Item.item("b")], key: nil))
        session.lifetime(at: keylessPath(0)).set("first", for: "value")
        session.store.set("A", at: "/todos/0/title")
        session.store.set(.array([Item.item("a", "A"), Item.item("b"), Item.item("c")]), at: "/todos")
        #expect(session.localValues.value("value", at: keylessPath(0)) == "first", "an edit and an append move nothing")
        session.store.set(.array([Item.item("z"), Item.item("a", "A"), Item.item("b"), Item.item("c")]), at: "/todos")
        #expect(session.localValues.value("value", at: keylessPath(0)) == nil, "a's value does not pass to z")
        session.lifetime(at: keylessPath(0)).set("z's", for: "value")
        session.store.set(.array([Item.item("z")]), at: "/todos")
        #expect(session.localValues.value("value", at: keylessPath(0)) == nil, "nor survives a removal it can't tell apart")
        session.lifetime(at: keylessPath(0)).set("again", for: "value")
        session.store.set(.array([]), at: "/todos")
        #expect(session.localValues.value("value", at: keylessPath(0)) == nil, "removed positions are evicted")
    }

    @Test func streamedPatchesInsertAndReorderItems() throws {
        let session = FormSession(spec: Item.todos([Item.item("a"), Item.item("b")]))
        session.lifetime(at: path("b")).set("kept", for: "value")
        // A same-root spec whose list seed is unchanged keeps the list's values.
        session.spec = Item.todos([Item.item("a"), Item.item("b")], extraState: ["heading": "Todos"])
        #expect(session.localValues.value("value", at: path("b")) == "kept")
        // One whose list seed gained an item: the stream wins the list, whose values reset.
        session.spec = Item.todos([Item.item("c"), Item.item("a"), Item.item("b")], extraState: ["heading": "Todos"])
        #expect(session.renderPlan.instancesByKey["title"]?.count == 3)
        #expect(titles(session).count == 3)
        #expect(session.localValues.value("value", at: path("b")) == nil)
        session.lifetime(at: path("b")).set("kept", for: "value")
        // A spec that drops the list: its rows leave the plan.
        session.spec = screenSpec(["root": ["type": "VStack", "children": []]], state: ["todos": []])
        #expect(session.localValues.value("value", at: path("b")) == nil)
    }

    @Test func itemsPastTheBudgetLeaveThePlan() {
        let items = (0..<10).map { Item.item("i\($0)", "t") }
        let session = FormSession(spec: Item.todos(items), renderLimits: RenderLimits(maxElements: 6))
        session.lifetime(at: path("i1")).set("x", for: "value")
        #expect(session.isRenderTruncated)
        #expect(session.visibleFields.count == 4)
        // Move i1 to the end, past the budget.
        var moved = items
        moved.append(moved.remove(at: 1))
        session.store.set(.array(moved), at: "/todos")
        #expect(session.localValues.value("value", at: path("i1")) == nil, "an item past the budget is evicted")
        #expect(!session.visibleFields.contains { $0.instance == path("i1") })
    }

    /// A source path whose index token is not canonical (`0foo` reads index 0 from an array but a
    /// member from an object) is not supported: it renders nothing, whatever the state.
    @Test func aNonCanonicalSourcePathRendersNothing() {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["rows"]],
            "rows": ["type": "VStack", "repeat": ["statePath": "/groups/0foo/rows", "key": "id"], "children": ["row"]],
            "row": ["type": "Text", "props": ["content": ["$item": "title"]]],
        ], state: ["groups": [["rows": [["id": "a", "title": "A"]]]]]))
        #expect(session.renderPlan.repeatSources.isEmpty)
        #expect(session.renderPlan.instancesByKey["row"] == nil)
        session.store.set(["0foo": ["rows": [["id": "b", "title": "B"]]]], at: "/groups")
        #expect(session.renderPlan.instancesByKey["row"] == nil)
        #expect(session.repeatDeclarations.outermostArrays.isEmpty)
    }

    /// A write through an alias of a source's location (`0foo` writes index 0 of an array) is
    /// tracked at the canonical location.
    @Test func aliasedWritesTrackTheSourceLocation() throws {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["rows"]],
            "rows": ["type": "VStack", "repeat": ["statePath": "/groups/0/rows", "key": "id"], "children": ["row"]],
            "row": ["type": "Text", "props": ["content": ["$item": "title"]]],
        ], state: ["groups": [["rows": [["id": "a", "title": "A"]]]]]))
        #expect(session.renderPlan.repeatSources.map(\.pointer) == ["/groups/0/rows"])
        #expect(session.renderPlan.instancesByKey["row"]?.count == 1)
        session.store.set(.array([["id": "a", "title": "A"], ["id": "b", "title": "B"]]), at: "/groups/0/rows")
        #expect(session.renderPlan.instancesByKey["row"]?.count == 2, "a write at the location re-plans")
        session.store.set(["rows": [["id": "c", "title": "C"]]], at: "/groups/0foo")
        let rows = try #require(session.renderPlan.instancesByKey["row"])
        #expect(rows.map { session.renderPlan.instances[$0].item } == [.key("c", occurrence: 0)],
                "a write through an alias of the group re-plans too")
    }

    // MARK: Work that follows the change

    #if DEBUG
    /// What decides whether lifetimes still hold their items grows with the rows a change can move:
    /// typing in rows looks at no lifetime or item, inserting in front of N rows at most a few per row.
    @Test func lifetimeChecksFollowTheRowsAChangeMoves() {
        func cost(_ count: Int, key: String?) -> (typing: Int, insert: Int) {
            let session = FormSession(spec: Item.todos((0..<count).map { Item.item("i\($0)") }, key: key))
            #expect(session.visibleFields.count == count, "a lifetime per row")
            var start = session.localValues.lifetimeChecks
            for index in 0..<20 {
                session.store.set(.string("typed \(index)"), at: "/todos/\(index)/title")
            }
            let typing = session.localValues.lifetimeChecks - start
            start = session.localValues.lifetimeChecks
            session.store.set(.array([Item.item("new")] + (session.store.peek(at: "/todos")?.arrayValue ?? [])), at: "/todos")
            return (typing, session.localValues.lifetimeChecks - start)
        }
        for key in ["id", nil] as [String?] {
            let small = cost(1_000, key: key), large = cost(4_000, key: key)
            #expect(small.typing == 0 && large.typing == 0, "\(key ?? "keyless"): \(small.typing), \(large.typing)")
            #expect(large.insert <= small.insert * 5, "\(key ?? "keyless"): \(small.insert) → \(large.insert)")
            #expect(large.insert <= 4_000 * 4, "\(key ?? "keyless"): \(large.insert)")
        }
    }

    @Test func typingInARowDoesNotReplan() {
        let session = FormSession(spec: Item.todos((0..<500).map { Item.item("i\($0)") }))
        let builds = session.planBuilds
        for index in 0..<50 {
            session.store.set(.string("typed \(index)"), at: "/todos/\(index)/title")
        }
        #expect(session.planBuilds == builds, "editing item data never re-plans")
        session.store.set("unrelated", at: "/other")
        #expect(session.planBuilds == builds)
        session.store.set(.string("renamed"), at: "/todos/3/id")
        #expect(session.planBuilds == builds + 1, "changing an item's key re-plans once")
        session.store.set(.array((0..<501).map { Item.item("i\($0)") }), at: "/todos")
        #expect(session.planBuilds == builds + 2, "appending re-plans once")
    }
    #endif

    /// A million items with a watching, validated field each: planning, validation, the watcher
    /// index and dispatch all stop at the budget.
    #if DEBUG
    @Test func aMillionItemsCostNoMoreThanTheBudget() async {
        var field = Item.titleField
        field = field.setting(["/trigger": ["action": "ping"]], at: "/watch")
        let items = JSONValue.array((0..<1_000_000).map { ["id": .string("i\($0)"), "title": ""] })
        let spec = Spec(json: Item.todos([], rowChildren: ["title": field]).json.setting(["todos": items], at: "/state"))
        // One change watched by every planned row is one cascade of 1,998 runs: past the default
        // cascade limit (1,000), so the limit is raised to see every row's watcher run.
        let session = FormSession(spec: spec, renderLimits: RenderLimits(maxElements: 2_000, maxCascadeRuns: 2_000))
        let plan = session.renderPlan
        #expect(plan.elementCount == 2_000)
        #expect(plan.itemsVisited <= 1_999, "the item at which the budget runs out is started")
        #expect(session.isRenderTruncated)
        #expect(plan.watchers(of: "/trigger").count == 1_998, "one watcher per planned item")
        #expect(session.visibleFields.count == 1_998)
        #expect(!session.validateAll())
        #expect(session.validation.count <= 1_998)
        var pings = 0
        session.actions.register("ping") { _, _ in pings += 1 }
        let builds = session.planBuilds
        session.store.set(true, at: "/trigger")
        #expect(await eventually { pings == 1_998 })
        // Dispatch, then three currentness checks of a three-level path, per watcher.
        #expect(session.watcherMountChecks <= 1_998 * 12, "\(session.watcherMountChecks)")
        session.store.set("typed", at: "/todos/500000/title")
        #expect(session.planBuilds == builds, "a write past the budget does not re-plan")
    }
    #endif

    // MARK: Validation

    @Test func rowsOfOneElementHaveIndependentErrorsAndSubmitValidatesEveryRow() async {
        let session = FormSession(spec: Item.todos([Item.item("a", "A"), Item.item("b"), Item.item("c", "C")]))
        // Nothing is mounted: eligibility follows the plan, not realised rows.
        #expect(session.visibleFields.count == 3)
        var submitted = 0
        session.actions.register("submit") { _, _ in submitted += 1 }
        await session.perform("submit")
        #expect(submitted == 0, "row b blocks submit")
        let fields = session.visibleFields
        #expect(fields.map { session.validation.field(for: $0).errors } == [[], ["Title is required"], []])
        #expect(session.validation.field("/todos/1/title").errors.isEmpty, "repeated fields are not keyed by pointer")
        session.store.set("B", at: "/todos/1/title")
        await session.perform("submit")
        #expect(submitted == 1)
    }

    @Test func blurValidatesTheItemWhereItIsNow() throws {
        var field = HostileSpecs.requiredField()
        field = field.setting(["$bindItem": "title"], at: "/props/value").setting("blur", at: "/props/validateOn")
        let session = FormSession(spec: Item.todos([Item.item("a"), Item.item("b", "B")], rowChildren: ["title": field]))
        let rendered = try #require(session.visibleFields.first { $0.instance == path("a") })
        // a moves to index 1 before its blur arrives.
        session.store.set(.array([Item.item("b", "B"), Item.item("a")]), at: "/todos")
        session.fieldDidBlur(rendered)
        let current = try #require(session.visibleFields.first { $0.instance == path("a") })
        #expect(current.path == "/todos/1/title")
        #expect(session.validation.field(for: current).errors == ["Required"])
        #expect(session.validation.field(for: try #require(session.visibleFields.first { $0.instance == path("b") })).errors.isEmpty)
    }

    @Test func checkArgsAndEnabledResolveAgainstTheItem() {
        let field: JSONValue = [
            "type": "TextField",
            "props": [
                "label": "Title", "value": ["$bindItem": "title"],
                "checks": [["type": "matches", "args": ["other": ["$item": "confirm"]], "message": "Must match"]],
                "enabled": ["$item": "strict"],
            ],
        ]
        let session = FormSession(spec: Item.todos([
            ["id": "a", "title": "x", "confirm": "x", "strict": true],
            ["id": "b", "title": "x", "confirm": "y", "strict": true],
            ["id": "c", "title": "x", "confirm": "y", "strict": false],
        ], rowChildren: ["title": field]))
        #expect(!session.validateAll())
        #expect(session.visibleFields.map { session.validation.field(for: $0).errors } == [[], ["Must match"], []])
    }

    // MARK: Bindings and events

    @Test func itemBindingsWriteToTheirItemAfterAReorder() throws {
        final class Captured { var bindings: [String: Binding<JSONValue?>] = [:] }
        let captured = Captured()
        let registry = ComponentRegistry.screen.registering("Probe") { context in
            let binding = context.binding("value", emitsChange: false)
            let _ = (captured.bindings[context.path.description] = binding)
            Text(binding.wrappedValue?.stringValue ?? "")
        }
        let probe: JSONValue = ["type": "Probe", "props": ["value": ["$bindItem": "title"]]]
        let session = FormSession(spec: Item.todos([Item.item("a", "A"), Item.item("b", "B")], rowChildren: ["title": probe]))
        let host = ScreenHosting.host(session, registry: registry)
        defer { host.close() }
        let bindingOfA = try #require(captured.bindings["root/list/title[a]"])
        session.store.set(.array([Item.item("b", "B"), Item.item("a", "A")]), at: "/todos")
        // Retained across the reorder: still a's.
        #expect(bindingOfA.wrappedValue == "A")
        bindingOfA.wrappedValue = "A2"
        #expect(titles(session) == ["B", "A2"])
        session.store.set(.array([Item.item("b", "B")]), at: "/todos")
        bindingOfA.wrappedValue = "late"
        #expect(titles(session) == ["B"], "a binding whose item is gone writes nothing")
    }

    @Test func eventsResolveItemParamsAtDispatchAgainstTheItemsCurrentPosition() async throws {
        final class Gate { var continuations: [CheckedContinuation<Void, Never>] = [] }
        let gate = Gate()
        let button: JSONValue = [
            "type": "Button", "props": ["label": ["$item": "title"]],
            "on": ["press": [
                ["action": "wait"],
                ["action": "record", "params": ["index": ["$index": true], "title": ["value": ["$item": "title"]]]],
                ["action": "removeState", "params": ["statePath": "/todos", "index": ["$index": true]]],
                ["action": "record", "params": ["index": ["$index": true]]],
            ]],
        ]
        let session = FormSession(spec: Item.todos([Item.item("a", "A"), Item.item("b", "B")], rowChildren: ["button": button]))
        var recorded: [JSONValue] = []
        session.actions.register("wait") { _, _ in await withCheckedContinuation { gate.continuations.append($0) } }
        session.actions.register("record") { params, _ in recorded.append(.object(params)) }
        let plan = session.renderPlan
        let instance = try #require(plan.instance(at: path("b", "button")))
        let context = ComponentContext(
            key: "button", element: try #require(session.spec?.elements["button"]), props: Props([:]), session: session,
            bindings: [:], path: path("b", "button"), itemScope: plan.instances[instance].scope
        )
        context.emit("press")
        #expect(await eventually { gate.continuations.count == 1 })
        // b moves to the front while the chain waits.
        session.store.set(.array([Item.item("b", "B"), Item.item("a", "A")]), at: "/todos")
        gate.continuations.removeFirst().resume()
        #expect(await eventually { recorded.count == 2 })
        #expect(recorded[0] == ["index": 0, "title": ["value": "B"]], "resolved where b is now")
        #expect(titles(session) == ["A"], "removeState removed b, not a")
        #expect(recorded[1] == ["index": 0], "once b is gone, its last position")
    }

    // MARK: Watchers

    @Test func watchersInRepeatedRowsRunPerItemAndStopWithTheirItem() async {
        final class Gate { var continuations: [CheckedContinuation<Void, Never>] = [] }
        let gate = Gate()
        let watcher: JSONValue = [
            "type": "Text",
            "watch": ["/trigger": [
                ["action": "ping", "params": ["title": ["value": ["$item": "title"]]]],
                ["action": "wait"],
                ["action": "ping", "params": ["title": ["value": ["$item": "title"]], "after": true]],
            ]],
        ]
        let session = FormSession(spec: Item.todos(
            [Item.item("a", "A"), Item.item("b", "B")], rowChildren: ["watcher": watcher, "copy": watcher]
        ))
        #expect(session.renderPlan.watchers(of: "/trigger").count == 4, "each element once per item")
        var pings: [JSONValue] = []
        session.actions.register("ping") { params, _ in pings.append(.object(params)) }
        session.actions.register("wait") { _, _ in await withCheckedContinuation { gate.continuations.append($0) } }
        session.store.set(true, at: "/trigger")
        #expect(await eventually { gate.continuations.count == 4 })
        #expect(Set(pings) == [["title": ["value": "A"]], ["title": ["value": "B"]]])
        #expect(pings.count == 4)
        // a is removed and b renamed while the chains wait.
        session.store.set(.array([Item.item("b", "B2")]), at: "/todos")
        for continuation in gate.continuations { continuation.resume() }
        gate.continuations = []
        for _ in 0..<50 { await Task.yield() }
        let after = pings.filter { $0["after"] != nil }
        #expect(after == [["title": ["value": "B2"], "after": true], ["title": ["value": "B2"], "after": true]],
                "a's chains stopped; b's resolve against b now: \(after)")
    }
}
