import Foundation
import Testing
@testable import JSONRenderSwiftUI

/// Which watchers a plan has: one per element and logical repeat item (the item's array and its
/// identity there), and an index that grows with the pointers each element watches, not with
/// pointers × rows.
@Suite("Watcher identity", .serialized)
@MainActor
struct WatcherIdentityTests {
    final class Gate { var continuations: [CheckedContinuation<Void, Never>] = [] }

    /// A `row` template watching `/trigger`: `ping` with its title, `wait`, `ping` again.
    private let row: JSONValue = [
        "type": "Text", "props": ["content": ["$item": "title"]],
        "watch": ["/trigger": [
            ["action": "ping", "params": ["title": ["value": ["$item": "title"]]]],
            ["action": "wait"],
            ["action": "ping", "params": ["title": ["value": ["$item": "title"]], "after": true]],
        ]],
    ]

    /// `todo` repeats `row` over `/todos`, `done` over `/done`; both arrays hold an item `x`.
    private func twoArrays() -> Spec {
        screenSpec([
            "root": ["type": "VStack", "children": ["todo", "done"]],
            "todo": ["type": "VStack", "repeat": ["statePath": "/todos", "key": "id"], "children": ["row"]],
            "done": ["type": "VStack", "repeat": ["statePath": "/done", "key": "id"], "children": ["row"]],
            "row": row,
        ], state: ["todos": [["id": "x", "title": "todo x"]], "done": [["id": "x", "title": "done x"]]])
    }

    @Test func oneTemplateOverTwoArraysIsOneWatcherPerArray() async {
        let gate = Gate()
        let session = FormSession(spec: twoArrays())
        #expect(session.renderPlan.watchers(of: "/trigger").count == 2)
        var pings: [JSONValue] = []
        session.actions.register("ping") { params, _ in pings.append(.object(params)) }
        session.actions.register("wait") { _, _ in await withCheckedContinuation { gate.continuations.append($0) } }
        session.store.set(true, at: "/trigger")
        #expect(await eventually { gate.continuations.count == 2 })
        #expect(Set(pings) == [["title": ["value": "todo x"]], ["title": ["value": "done x"]]])

        // x leaves /todos while both chains wait: its chain stops instead of moving to /done's x.
        session.store.set(.array([]), at: "/todos")
        for continuation in gate.continuations { continuation.resume() }
        gate.continuations = []
        for _ in 0..<50 { await Task.yield() }
        #expect(pings.filter { $0["after"] != nil } == [["title": ["value": "done x"], "after": true]])
    }

    /// The same item placed twice (two `repeat` elements over one array, or one element listed
    /// under two parents in an item) is one watcher.
    @Test func sharedPlacementsOfOneItemAreOneWatcher() async {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["first", "second"]],
            "first": ["type": "VStack", "repeat": ["statePath": "/todos", "key": "id"], "children": ["card"]],
            "second": ["type": "VStack", "repeat": ["statePath": "/todos", "key": "id"], "children": ["card"]],
            "card": ["type": "VStack", "children": ["left", "right"]],
            "left": ["type": "VStack", "children": ["watcher"]],
            "right": ["type": "VStack", "children": ["watcher"]],
            "watcher": ["type": "Text", "watch": ["/trigger": ["action": "ping", "params": ["id": ["value": ["$item": "id"]]]]]],
        ], state: ["todos": [["id": "a"], ["id": "b"]]]))
        #expect(session.renderPlan.instancesByKey["watcher"]?.count == 8)
        #expect(session.renderPlan.watchers(of: "/trigger").count == 2)
        var pings: [JSONValue] = []
        session.actions.register("ping") { params, _ in pings.append(.object(params)) }
        session.store.set(true, at: "/trigger")
        #expect(await eventually { pings.count == 2 })
        for _ in 0..<20 { await Task.yield() }
        #expect(pings == [["id": ["value": "a"]], ["id": ["value": "b"]]])
    }

    /// A nested item's watcher is identified by its group's key and its own, not by where the
    /// group is: reordering the groups keeps its chain running.
    @Test func nestedWatchersSurviveTheirGroupMoving() async {
        let gate = Gate()
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "repeat": ["statePath": "/groups", "key": "id"], "children": ["rows"]],
            "rows": ["type": "VStack", "repeat": ["statePath": ["$item": "rows"], "key": "id"], "children": ["row"]],
            "row": row,
        ], root: "root", state: ["groups": [
            ["id": "g1", "rows": [["id": "r", "title": "g1 r"]]],
            ["id": "g2", "rows": [["id": "r", "title": "g2 r"]]],
        ]]))
        let group = { (id: String) in
            ItemAnchor.Identity(array: [.member("groups")], keyField: "id", item: .key(id, occurrence: 0))
        }
        let row = { (group: String) in
            ItemAnchor.Identity(
                array: [.member("groups"), .item(.key(group, occurrence: 0), keyedBy: "id"), .member("rows")],
                keyField: "id", item: .key("r", occurrence: 0)
            )
        }
        let expected: Set<[ItemAnchor.Identity]> = [[group("g1"), row("g1")], [group("g2"), row("g2")]]
        #expect(Set(session.renderPlan.watchers(of: "/trigger").map(\.items)) == expected)
        var pings: [JSONValue] = []
        session.actions.register("ping") { params, _ in pings.append(.object(params)) }
        session.actions.register("wait") { _, _ in await withCheckedContinuation { gate.continuations.append($0) } }
        session.store.set(true, at: "/trigger")
        #expect(await eventually { gate.continuations.count == 2 })
        let groups = session.store.peek(at: "/groups")?.arrayValue ?? []
        session.store.set(.array(groups.reversed()), at: "/groups")
        for continuation in gate.continuations { continuation.resume() }
        gate.continuations = []
        #expect(await eventually { pings.filter { $0["after"] != nil }.count == 2 })
    }

    #if DEBUG
    /// 200 watched pointers on a row template × 1,000 rows: the index holds each pointer once
    /// (plus one entry per watcher), and a change of one pointer looks at each row's watcher once.
    @Test func theWatchIndexGrowsWithPointersPlusRowsNotTheirProduct() async {
        var watch: [String: JSONValue] = [:]
        for index in 0..<200 { watch["/w\(index)"] = ["action": "ping"] }
        let row: JSONValue = ["type": "Text", "props": ["content": "x"], "watch": .object(watch)]
        let session = FormSession(spec: RepeatSpecs.todos((0..<1_000).map { RepeatSpecs.item("i\($0)") }, rowChildren: ["row": row]))
        let plan = session.renderPlan
        #expect(plan.watchers(of: "/w7").count == 1_000)
        #expect(plan.watchIndexEntries <= 200 + 1_000, "\(plan.watchIndexEntries)")

        var pings = 0
        session.actions.register("ping") { _, _ in pings += 1 }
        session.store.set(true, at: "/w7")
        #expect(await eventually { pings == 1_000 })
        #expect(session.watcherDispatchSteps <= 1_000 + 200, "\(session.watcherDispatchSteps)")
    }
    #endif
}
