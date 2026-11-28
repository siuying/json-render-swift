import Foundation
import SwiftUI
import Testing
@testable import JSONRenderSwiftUI

/// Each wrong-item case the second M2 review reproduced: a handle (binding, field, event, action
/// chain, watcher, registration) acting on an item other than the one it was created for, or after
/// that item was removed.
@Suite("Identity: review regressions", .serialized)
@MainActor
struct IdentityRegressionTests {
    private typealias Item = RepeatSpecs

    private func path(_ item: ItemIdentity, _ key: String) -> InstancePath {
        InstancePath(scope: .main, steps: [.init(key: "root"), .init(key: "list"), .init(key: key, item: item)])
    }

    /// The context a row's view renders with now (its lifetime captured now).
    private func context(_ session: FormSession, _ item: ItemIdentity, _ key: String) throws -> ComponentContext {
        let plan = session.renderPlan
        let instance = try #require(plan.instance(at: path(item, key)))
        let element = try #require(session.spec?.elements[key])
        let scope = plan.instances[instance].scope
        let repeatScope = scope?.repeatScope(in: session.store)
        return ComponentContext(
            key: key, element: element, props: Props(Expressions.resolveProps(element.props, state: session.store, scope: repeatScope)),
            session: session, bindings: Expressions.bindings(in: element.props, scope: repeatScope), path: path(item, key),
            itemScope: scope
        )
    }

    private func titles(_ session: FormSession, _ array: String = "/todos") -> [String] {
        (session.store.peek(at: array)?.arrayValue ?? []).map { $0["title"]?.stringValue ?? "" }
    }

    private func button(_ press: JSONValue) -> JSONValue {
        ["type": "Button", "props": ["label": "Go"], "on": ["press": press]]
    }

    private let confirm: JSONValue = ["title": "Sure?", "message": ""]

    private func settle() async {
        for _ in 0..<30 { await Task.yield() }
    }

    // MARK: 1. Duplicate keys

    /// Two rows keyed `b`: deleting the first, which another change removes while the confirmation
    /// is open, must not delete the second (now the only `b`).
    @Test func aConfirmedDeleteOfADuplicateNeverRemovesTheSurvivor() async throws {
        let rows = [Item.item("a", "A"), Item.item("b", "B1"), Item.item("b", "B2")]
        let session = FormSession(spec: Item.todos(rows, rowChildren: ["button": button([
            "action": "removeState", "params": ["statePath": "/todos", "index": ["$index": true]], "confirm": confirm,
        ])]))
        try context(session, .key("b", occurrence: 0), "button").emit("press")
        #expect(await eventually { session.confirmation != nil })
        session.store.set(.array([rows[0], rows[2]]), at: "/todos")
        session.resolveConfirmation(true)
        await settle()
        #expect(titles(session) == ["A", "B2"])
    }

    // MARK: 2. Source switches

    /// A streamed spec re-points the repeat at another array while a row's confirmation is open:
    /// the chain was for `/todos`' `b`, so it touches neither `/todos` nor `/other`'s `b`.
    @Test func aRepeatRepointedAtAnotherArrayRetiresItsChains() async throws {
        func spec(_ source: String) -> Spec {
            screenSpec([
                "root": ["type": "VStack", "children": ["list"]],
                "list": ["type": "VStack", "repeat": ["statePath": .string(source), "key": "id"], "children": ["button", "remove"]],
                "button": button(["action": "setState", "params": ["statePath": ["$item": "title"], "value": "hit"], "confirm": confirm]),
                "remove": button(["action": "removeState", "params": ["statePath": "/todos", "index": ["$index": true]],
                                  "confirm": confirm]),
            ], state: [
                "todos": [Item.item("a", "A"), Item.item("b", "B")],
                "other": [Item.item("b", "other B"), Item.item("a", "other A")],
            ])
        }
        let session = FormSession(spec: spec("/todos"))
        try context(session, .key("b", occurrence: 0), "button").emit("press")
        #expect(await eventually { session.confirmation != nil })
        session.spec = spec("/other")
        session.resolveConfirmation(true)
        await settle()
        #expect(titles(session, "/other") == ["other B", "other A"], "the other array's b is not written")
        #expect(titles(session) == ["A", "B"])

        // A positional removal re-pointed the same way removes nothing either.
        session.spec = spec("/todos")
        try context(session, .key("b", occurrence: 0), "remove").emit("press")
        #expect(await eventually { session.confirmation != nil })
        session.spec = spec("/other")
        session.resolveConfirmation(true)
        await settle()
        #expect(titles(session) == ["A", "B"], "a is not removed at b's index in /other")
    }

    // MARK: 3. Merges don't depend on what renders

    /// Rows nested in groups, cut off by `maxDepth`: the rows are still a list a repeat expands, so
    /// a streamed reorder replaces them (the stream wins) instead of merging the edit by index.
    @Test func aCutOffRepeatStillTakesStreamedListsWhole() {
        let elements: [String: JSONValue] = [
            "root": ["type": "VStack", "repeat": ["statePath": "/groups", "key": "id"], "children": ["rows"]],
            "rows": ["type": "VStack", "repeat": ["statePath": ["$item": "rows"], "key": "id"], "children": ["row"]],
            "row": ["type": "TextField", "props": ["label": "Row", "value": ["$bindItem": "v"]]],
        ]
        let rows = { (order: [String]) -> JSONValue in .array(order.map { ["id": .string($0), "v": .string($0.uppercased())] }) }
        let session = FormSession(spec: screenSpec(elements, state: ["groups": [["id": "g", "rows": rows(["a", "b"])]]]))
        session.store.set("edited", at: "/groups/0/rows/1/v")
        session.renderLimits = RenderLimits(maxDepth: 1)
        #expect(session.renderPlan.repeatSources.map(\.pointer) == ["/groups"], "the rows are not planned")
        session.spec = screenSpec(elements, state: ["groups": [["id": "g", "rows": rows(["b", "a"])]]])
        #expect(session.store.peek(at: "/groups/0/rows") == [["id": "b", "v": "B"], ["id": "a", "v": "A"]])
    }

    /// A keyless repeated array: a streamed change to its items replaces them rather than merging
    /// an edit into whatever item is at its index now.
    @Test func editsInKeylessRepeatedArraysNeverMoveInAMerge() {
        let session = FormSession(spec: Item.todos([Item.item("a", "A"), Item.item("b", "B")], key: nil))
        session.store.set("edited", at: "/todos/1/title")
        session.spec = Item.todos([Item.item("b", "B"), Item.item("a", "A")], key: nil)
        #expect(titles(session) == ["B", "A"], "the edit is dropped, not moved onto a")
    }

    /// An ordinary form (no repeat) still merges arrays by index: the user's edits stand and
    /// streamed appends follow them.
    @Test func plainArraysStillMergeByIndex() {
        let elements: [String: JSONValue] = [
            "root": ["type": "Form", "children": ["name"]],
            "name": ["type": "TextField", "props": ["label": "Name", "value": ["$bindState": "/form/name"]]],
        ]
        let session = FormSession(spec: Spec(json: ["root": "root", "elements": .object(elements), "state": ["form": ["name": "", "tags": ["x", "y"]]]]))
        session.store.set("mine", at: "/form/tags/1")
        session.spec = Spec(json: ["root": "root", "elements": .object(elements), "state": ["form": ["name": "", "tags": ["x", "z", "w"]]]])
        #expect(session.store.peek(at: "/form/tags") == ["x", "mine", "w"])
    }

    /// An ordinary form's chain (no repeat) keeps core's order: params resolve before the
    /// confirmation, and the chain runs on whatever happens meanwhile.
    @Test func plainChainsStillResolveParamsBeforeTheirConfirmation() async {
        let session = FormSession(spec: Spec(json: ["root": "form", "elements": [
            "form": ["type": "Form", "children": ["save"]],
            "save": ["type": "Button", "props": ["label": "Save"], "on": ["press": [
                ["action": "setState", "params": ["statePath": "/saved", "value": ["$state": "/draft"]], "confirm": confirm],
                ["action": "after"],
            ]]],
        ], "state": ["draft": "first"]]))
        var after = 0
        session.actions.register("after") { _, _ in after += 1 }
        let element = session.spec!.elements["save"]!
        ComponentContext(key: "save", element: element, props: Props([:]), session: session, bindings: [:], path: ["form", "save"])
            .emit("press")
        #expect(await eventually { session.confirmation != nil })
        session.store.set("second", at: "/draft")
        session.resolveConfirmation(true)
        #expect(await eventually { after == 1 })
        #expect(session.store.peek(at: "/saved") == "first")
    }

    // MARK: 4. Keyless self-removal

    /// `[removeState, save]` from the middle keyless row saves that row, not the row that slid into
    /// its index.
    @Test func aKeylessRemoveThenSaveSavesTheRemovedRow() async throws {
        let session = FormSession(spec: Item.todos([Item.item("a", "A"), Item.item("b", "B"), Item.item("c", "C")], key: nil,
                                                   rowChildren: ["button": button([
            ["action": "removeState", "params": ["statePath": "/todos", "index": ["$index": true]]],
            ["action": "save", "params": ["row": ["title": ["$item": "title"]], "index": ["$index": true]]],
            ["action": "setState", "params": ["statePath": ["$item": "title"], "value": "late"]],
        ])]))
        var saved: [JSONValue] = []
        session.actions.register("save") { params, _ in saved.append(.object(params)) }
        try context(session, .index(1), "button").emit("press")
        #expect(await eventually { saved.count == 1 })
        await settle()
        #expect(saved.first == ["row": ["title": "B"], "index": 1])
        #expect(titles(session) == ["A", "C"], "c is not renamed")
    }

    // MARK: 5. Retired handles

    /// A `$bindState` binding kept from a removed row writes nothing, even after a row with the
    /// same key comes back.
    @Test func aRetainedBindStateBindingOfARemovedRowWritesNothing() throws {
        let field: JSONValue = ["type": "TextField", "props": ["label": "Pick", "value": ["$bindState": "/picked"]]]
        let session = FormSession(spec: Item.todos([Item.item("a"), Item.item("b")], rowChildren: ["pick": field],
                                                   extraState: ["picked": "none"]))
        let binding = try context(session, "b", "pick").binding("value")
        session.store.set(.array([Item.item("a")]), at: "/todos")
        session.store.set(.array([Item.item("a"), Item.item("b")]), at: "/todos")
        binding.wrappedValue = "late"
        #expect(session.store.peek(at: "/picked") == "none")
        try context(session, "b", "pick").binding("value").wrappedValue = "new b"
        #expect(session.store.peek(at: "/picked") == "new b", "the new row's own binding writes")
    }

    /// A field from `visibleFields` kept across its row's removal marks nothing on the row that
    /// comes back with the same key.
    @Test func aRetainedFieldOfARemovedRowMarksNothing() throws {
        let session = FormSession(spec: Item.todos([Item.item("a"), Item.item("b")], rowChildren: ["title": [
            "type": "TextField",
            "props": ["label": "T", "value": ["$bindItem": "title"], "checks": [["type": "required", "message": "Required"]], "validateOn": "blur"],
        ]]))
        let old = try #require(session.visibleFields.first { $0.instance == path(.key("b", occurrence: 0), "title") })
        session.store.set(.array([Item.item("a")]), at: "/todos")
        session.store.set(.array([Item.item("a"), Item.item("b")]), at: "/todos")
        session.fieldDidBlur(old)
        session.validate(old)
        let new = try #require(session.visibleFields.first { $0.instance == path(.key("b", occurrence: 0), "title") })
        #expect(!session.validation.field(for: new).touched)
        #expect(session.validation.field(for: new).errors.isEmpty)
        session.fieldDidBlur(new)
        #expect(session.validation.field(for: new).errors == ["Required"], "the new row's own field validates")
    }

    /// An element outside any repeat, removed by a streamed spec and added back: an event from the
    /// removed instance's view dispatches nothing.
    @Test func aRetiredComponentOutsideARepeatDispatchesNothing() async throws {
        let withButton = screenSpec([
            "root": ["type": "VStack", "children": ["go"]],
            "go": button(["action": "record"]),
        ])
        let session = FormSession(spec: withButton)
        var recorded = 0
        session.actions.register("record") { _, _ in recorded += 1 }
        let element = try #require(withButton.elements["go"])
        let retired = ComponentContext(key: "go", element: element, props: Props([:]), session: session, bindings: [:], path: ["root", "go"])
        session.spec = screenSpec(["root": ["type": "VStack", "children": []]])
        session.spec = screenSpec([
            "root": ["type": "VStack", "children": ["go"]],
            "go": button(["action": "record"]),
        ])
        retired.emit("press")
        await settle()
        #expect(recorded == 0)
        ComponentContext(key: "go", element: element, props: Props([:]), session: session, bindings: [:], path: ["root", "go"]).emit("press")
        #expect(await eventually { recorded == 1 }, "the current instance dispatches")
    }

    // MARK: 7. Watchers

    /// Under one group, `{ "$item": "rows" }` and `/groups/0/rows` are the same array: each row is
    /// one watcher, whichever way its array is reached.
    @Test func oneLogicalRowIsOneWatcherWhicheverWayItsArrayIsReached() async {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "repeat": ["statePath": "/groups", "key": "id"], "children": ["relative", "absolute"]],
            "relative": ["type": "VStack", "repeat": ["statePath": ["$item": "rows"], "key": "id"], "children": ["watcher"]],
            "absolute": ["type": "VStack", "repeat": ["statePath": "/groups/0/rows", "key": "id"], "children": ["watcher"]],
            "watcher": ["type": "Text", "watch": ["/trigger": ["action": "ping", "params": ["row": ["id": ["$item": "id"]]]]]],
        ], state: ["groups": [["id": "g1", "rows": [["id": "r1"], ["id": "r2"]]]]]))
        #expect(session.renderPlan.watchers(of: "/trigger").count == 2)
        var pings: [JSONValue] = []
        session.actions.register("ping") { params, _ in pings.append(.object(params)) }
        session.store.set(true, at: "/trigger")
        #expect(await eventually { pings.count >= 2 })
        await settle()
        #expect(pings == [["row": ["id": "r1"]], ["row": ["id": "r2"]]])
    }

    // MARK: 8. Sectioned pagination

    /// A list whose limit admits its trailing Section but none of that section's rows: the list is
    /// not complete, so the preceding section's last row doesn't load more; once the limit admits
    /// them, the trailing section's last row does.
    @Test func aTrailingSectionWhoseRowsAreCutKeepsTheListFromLoading() async {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "List", "on": ["endReached": ["action": "loadMore"]], "children": ["first", "second"]],
            "first": ["type": "Section", "repeat": ["statePath": "/rows", "key": "id"], "children": ["row"]],
            "second": ["type": "Section", "repeat": ["statePath": "/more", "key": "id"], "children": ["row"]],
            "row": ["type": "Text", "props": ["content": ["$item": "id"]]],
        ], state: ["rows": [["id": "a"], ["id": "b"]], "more": [["id": "c"], ["id": "d"]]]), renderLimits: RenderLimits(maxElements: 5))
        let plan = session.renderPlan
        #expect(plan.cut == [4], "only the trailing section is cut: \(plan.cut)")
        var loads = 0
        session.actions.register("loadMore") { _, _ in loads += 1 }
        let host = ScreenHosting.host(session)
        defer { host.close() }
        await settle()
        host.layout()
        await settle()
        #expect(loads == 0)
        session.renderLimits = .standard
        host.layout()
        #expect(await eventually { loads == 1 }, "the trailing section's rows complete the list")
    }

    /// The list is cut after its only item section, whose last row is on screen: clearing the cut
    /// (a higher limit) loads more without the row reappearing.
    @Test func clearingTheListsCutWhileItsLastRowStaysOnScreenLoads() async {
        var elements: [String: JSONValue] = [
            "items": ["type": "Section", "repeat": ["statePath": "/rows", "key": "id"], "children": ["row"]],
            "row": ["type": "Text", "props": ["content": ["$item": "title"]]],
        ]
        var children: [JSONValue] = ["items"]
        for index in 0..<20 {
            elements["more\(index)"] = ["type": "Section", "children": []]
            children.append(.string("more\(index)"))
        }
        elements["root"] = ["type": "List", "on": ["endReached": ["action": "loadMore"]], "children": .array(children)]
        let session = FormSession(
            spec: screenSpec(elements, state: ["rows": [["id": "a", "title": "A"], ["id": "b", "title": "B"]]]),
            renderLimits: RenderLimits(maxElements: 6)
        )
        var loads = 0
        session.actions.register("loadMore") { _, _ in loads += 1 }
        let host = ScreenHosting.host(session)
        defer { host.close() }
        await settle()
        host.layout()
        await settle()
        #expect(loads == 0, "the list is cut")
        session.renderLimits = .standard
        host.layout()
        #expect(await eventually { loads == 1 })
    }

    // MARK: 9. Detached writes that don't depend on the item

    /// After its keyed row is removed, a chain may still write to a literal path, with the row's
    /// last index as the value; writes whose destination depends on the row halt it.
    @Test func aDetachedChainStillRunsWritesWhoseDestinationIsLiteral() async throws {
        let session = FormSession(spec: Item.todos([Item.item("a", "A"), Item.item("b", "B")], rowChildren: ["button": button([
            ["action": "removeState", "params": ["statePath": "/todos", "index": ["$index": true]]],
            ["action": "setState", "params": ["statePath": "/lastRemoved", "value": ["index": ["$index": true], "title": ["$item": "title"]]]],
            ["action": "pushState", "params": ["statePath": "/log", "value": "removed", "clearStatePath": "/draft"]],
            ["action": "pushState", "params": ["statePath": "/log", "value": "late", "clearStatePath": ["$item": "draft"]]],
            ["action": "after"],
        ])]))
        var after = 0
        session.actions.register("after") { _, _ in after += 1 }
        try context(session, "b", "button").emit("press")
        await settle()
        #expect(session.store.peek(at: "/lastRemoved") == ["index": 1, "title": "B"])
        #expect(session.store.peek(at: "/log") == ["removed"], "a clearStatePath on the item halts the chain")
        #expect(after == 0)
        #expect(titles(session) == ["A"])
    }
}

extension IdentityRegressionTests {
    fileprivate func context(_ session: FormSession, _ id: String, _ key: String) throws -> ComponentContext {
        try context(session, .key(id, occurrence: 0), key)
    }
}
