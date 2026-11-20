import Foundation
import SwiftUI
import Testing
@testable import JSONRenderSwiftUI

/// Lists, lazy stacks and grids: rows are created lazily through the registry's `AnyView` path,
/// their values outlive their views, and `endReached` runs once per new end of the list.
@Suite("Collections", .serialized)
@MainActor
struct CollectionTests {
    /// Counts `Probe` rows created, and keeps each row's unbound value binding.
    final class Rows {
        var rendered: Set<String> = []
        var bindings: [String: Binding<JSONValue?>] = [:]
        var shown: [String: String] = [:]
        /// The value each row showed when it last appeared.
        var appeared: [String: String] = [:]
    }

    private func registry(_ rows: Rows) -> ComponentRegistry {
        ComponentRegistry.screen.registering("Probe", acceptsChildren: false) { context in
            let path = context.path.description
            let value = context.binding("value", emitsChange: false)
            let _ = rows.rendered.insert(path)
            let _ = (rows.bindings[path] = value)
            let _ = (rows.shown[path] = value.wrappedValue?.stringValue ?? "")
            Text("\(context.props.string("title") ?? "") \(value.wrappedValue?.stringValue ?? "")")
                .frame(height: 30)
                .onAppear { rows.appeared[path] = value.wrappedValue?.stringValue ?? "" }
        }
    }

    /// `root` (a ScrollView, or the collection itself for a List) holding `list` (`type`) that
    /// repeats a Probe over `count` items.
    private func spec(_ type: String, count: Int, props: [String: JSONValue] = [:], on: [String: JSONValue] = [:]) -> Spec {
        let items = JSONValue.array((0..<count).map { ["id": .string("i\($0)"), "title": .string("Item \($0)")] })
        var elements: [String: JSONValue] = [
            "list": [
                "type": .string(type), "props": .object(props), "on": .object(on),
                "repeat": ["statePath": "/items", "key": "id"], "children": ["row"],
            ],
            "row": ["type": "Probe", "props": ["title": ["$item": "title"]]],
        ]
        if type == "List" {
            return screenSpec(elements, root: "list", state: ["items": items])
        }
        let axis: JSONValue = type == "LazyHStack" ? "horizontal" : "vertical"
        elements["root"] = ["type": "ScrollView", "props": ["axis": axis], "children": ["list"]]
        return screenSpec(elements, state: ["items": items])
    }

    @Test(arguments: ["LazyVStack", "LazyVGrid", "List"])
    func rowsAreCreatedLazily(_ type: String) {
        let rows = Rows()
        let session = FormSession(spec: spec(type, count: 1_000))
        let host = ScreenHosting.host(session, registry: registry(rows))
        defer { host.close() }
        #expect(!rows.rendered.isEmpty)
        #expect(rows.rendered.count < 200, "\(type) created \(rows.rendered.count) of 1,000 rows")
        #expect(session.renderPlan.instancesByKey["row"]?.count == 1_000, "every row is planned")
    }

    @Test func lazyHStackCreatesItemsLazily() {
        let rows = Rows()
        let session = FormSession(spec: spec("LazyHStack", count: 1_000))
        let host = ScreenHosting.host(session, registry: registry(rows))
        defer { host.close() }
        #expect(!rows.rendered.isEmpty)
        #expect(rows.rendered.count < 200, "created \(rows.rendered.count) of 1,000 items")
    }

    /// A row scrolled out of view loses its view, not its value: unbound values live in the
    /// session per item.
    @Test(arguments: ["LazyVStack", "List"])
    func valuesSurviveRowsScrollingAway(_ type: String) throws {
        let rows = Rows()
        let session = FormSession(spec: spec(type, count: 300))
        let host = ScreenHosting.host(session, registry: registry(rows))
        defer { host.close() }
        let first = "\(type == "List" ? "list" : "root/list")/row[i0]"
        try #require(rows.bindings[first]).wrappedValue = "typed"
        host.layout()
        #expect(rows.shown[first] == "typed")
        host.scroll(to: 1)
        let last = "\(type == "List" ? "list" : "root/list")/row[i299]"
        #expect(rows.rendered.contains(last), "scrolled to the end")
        rows.appeared[first] = nil
        host.scroll(to: 0)
        #expect(rows.appeared[first] == "typed", "the row's value came back with it")
    }

    /// Validation covers every planned row, not only the rows a lazy container created.
    @Test func validationCoversRowsThatWereNeverCreated() async {
        let field: JSONValue = [
            "type": "TextField",
            "props": ["label": "Title", "value": ["$bindItem": "title"], "checks": [["type": "required", "message": "Required"]]],
        ]
        var items = (0..<500).map { JSONValue.object(["id": .string("i\($0)"), "title": "ok"]) }
        items[480] = ["id": "i480", "title": ""]
        let session = FormSession(spec: screenSpec([
            "root": ["type": "ScrollView", "children": ["list"]],
            "list": ["type": "LazyVStack", "repeat": ["statePath": "/items", "key": "id"], "children": ["field"]],
            "field": field,
        ], state: ["items": .array(items)]))
        ScreenHosting.mount(session)
        var submitted = 0
        session.actions.register("submit") { _, _ in submitted += 1 }
        await session.perform("submit")
        #expect(submitted == 0, "row 480 was never created but blocks submit")
        #expect(session.visibleFields.filter { !session.validation.field(for: $0).errors.isEmpty }.map(\.path) == ["/items/480/title"])
    }

    /// Editing an item re-renders its row only: the list itself observes which rows exist, not
    /// their data.
    @Test func editingAListRowRerendersOnlyThatRow() {
        final class Counts { var list = 0; var rows: [String: Int] = [:] }
        let counts = Counts()
        let registry = ComponentRegistry.screen
            .registering("CountedList") { context in
                let _ = counts.list += 1
                List { context.children }
                    .environment(\.jsonRenderListRows, ListRows(list: context, selection: nil, pressable: false, deletable: false))
            }
            .registering("Probe", acceptsChildren: false) { context in
                let _ = counts.rows[context.path.description, default: 0] += 1
                Text(context.props.string("title") ?? "")
            }
        var json = spec("List", count: 40).json
        json = json.setting("CountedList", at: "/elements/list/type")
        let session = FormSession(spec: Spec(json: json))
        let host = ScreenHosting.host(session, registry: registry)
        defer { host.close() }
        let listRenders = counts.list
        counts.rows = [:]
        session.store.set("Edited", at: "/items/2/title")
        host.layout()
        #expect(counts.list == listRenders, "the list did not re-render")
        #expect(counts.rows == ["list/row[i2]": 1], "\(counts.rows)")
    }

    // MARK: endReached

    @Test func endReachedRunsOncePerNewEnd() async throws {
        let session = FormSession(spec: spec("LazyVStack", count: 3, on: ["endReached": ["action": "loadMore"]]))
        var loads = 0
        session.actions.register("loadMore") { _, _ in loads += 1 }
        let host = ScreenHosting.host(session, registry: registry(Rows()))
        defer { host.close() }
        #expect(await eventually { loads == 1 })
        // Re-rendering, scrolling or unrelated state changes don't run it again.
        session.store.set(true, at: "/unrelated")
        host.layout()
        host.scroll(to: 0)
        host.scroll(to: 1)
        for _ in 0..<20 { await Task.yield() }
        #expect(loads == 1)
        // A new item at the end re-arms it.
        let items = session.store.peek(at: "/items")?.arrayValue ?? []
        session.store.set(.array(items + [["id": "new", "title": "New"]]), at: "/items")
        host.layout()
        #expect(await eventually { loads == 2 })
    }

    @Test func aNewEndSupersedesARunningLoad() async throws {
        final class Gate { var continuations: [CheckedContinuation<Void, Never>] = [] }
        let gate = Gate()
        let session = FormSession(spec: spec("LazyVStack", count: 2, on: ["endReached": [
            ["action": "wait"], ["action": "done"],
        ]]))
        var done = 0
        session.actions.register("wait") { _, _ in await withCheckedContinuation { gate.continuations.append($0) } }
        session.actions.register("done") { _, _ in done += 1 }
        let host = ScreenHosting.host(session, registry: registry(Rows()))
        defer { host.close() }
        #expect(await eventually { gate.continuations.count == 1 })
        let items = session.store.peek(at: "/items")?.arrayValue ?? []
        session.store.set(.array(items + [["id": "new", "title": "New"]]), at: "/items")
        host.layout()
        #expect(await eventually { gate.continuations.count == 2 })
        for continuation in gate.continuations { continuation.resume() }
        gate.continuations = []
        #expect(await eventually { done >= 1 })
        for _ in 0..<20 { await Task.yield() }
        #expect(done == 1, "the superseded run stopped")
    }

    @Test func endReachedDoesNotRunWhileRowsAreCutOff() async {
        let session = FormSession(
            spec: spec("LazyVStack", count: 50, on: ["endReached": ["action": "loadMore"]]),
            renderLimits: RenderLimits(maxElements: 10)
        )
        var loads = 0
        session.actions.register("loadMore") { _, _ in loads += 1 }
        let host = ScreenHosting.host(session, registry: registry(Rows()))
        defer { host.close() }
        host.scroll(to: 1)
        for _ in 0..<50 { await Task.yield() }
        #expect(loads == 0, "loading more cannot show anything past the limits")
    }

    /// The last row hidden (by its own `visible` or the repeat's item filter) never appears, so
    /// `endReached` follows the last row that is visible.
    @Test(arguments: ["row", "repeat"])
    func endReachedFollowsTheLastVisibleRow(_ hiddenBy: String) async {
        var elements: [String: JSONValue] = [
            "root": ["type": "ScrollView", "children": ["list"]],
            "list": ["type": "LazyVStack", "on": ["endReached": ["action": "loadMore"]],
                     "repeat": ["statePath": "/items", "key": "id"], "children": ["row"]],
            "row": ["type": "Text", "props": ["content": ["$item": "title"]]],
        ]
        let hidden: JSONValue = ["$item": "hidden", "not": true]
        if hiddenBy == "row" {
            elements["row"] = elements["row"]!.setting(hidden, at: "/visible")
        } else {
            elements["list"] = elements["list"]!.setting(hidden, at: "/visible")
        }
        let session = FormSession(spec: screenSpec(elements, state: [
            "items": [["id": "a", "title": "A"], ["id": "b", "title": "B"], ["id": "c", "title": "C", "hidden": true]],
        ]))
        var loads = 0
        session.actions.register("loadMore") { _, _ in loads += 1 }
        let host = ScreenHosting.host(session, registry: registry(Rows()))
        defer { host.close() }
        #expect(await eventually { loads == 1 })
        // Showing c makes it the new end.
        session.store.set(false, at: "/items/2/hidden")
        host.layout()
        #expect(await eventually { loads == 2 })
    }

    // MARK: Grid columns

    @Test func gridColumns() {
        #expect(LazyVGridComponent.columns(count: 3, minWidth: nil, spacing: 4).count == 3)
        #expect(LazyVGridComponent.columns(count: 40, minWidth: nil, spacing: nil).count == 6)
        #expect(LazyVGridComponent.columns(count: 0, minWidth: 100, spacing: nil).count == 1)
        #expect(LazyVGridComponent.columns(count: nil, minWidth: 100, spacing: nil).count == 1, "one adaptive item")
        #expect(LazyVGridComponent.columns(count: nil, minWidth: nil, spacing: nil).count == 2)
    }
}
