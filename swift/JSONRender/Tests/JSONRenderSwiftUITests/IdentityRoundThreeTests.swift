import Foundation
import SwiftUI
import Testing
@testable import JSONRenderSwiftUI

/// The wrong-item cases the third M2 review reproduced (besides the streamed-merge ones, which
/// `StreamWinsTests` covers).
@Suite("Identity: third review regressions", .serialized)
@MainActor
struct IdentityRoundThreeTests {
    private func context(_ session: FormSession, _ path: InstancePath) throws -> ComponentContext {
        let plan = session.renderPlan
        let instance = try #require(plan.instance(at: path))
        let key = try #require(path.steps.last?.key)
        let element = try #require(session.spec?.elements[key])
        let scope = plan.instances[instance].scope
        let repeatScope = scope?.repeatScope(in: session.store)
        return ComponentContext(
            key: key, element: element, props: Props(Expressions.resolveProps(element.props, state: session.store, scope: repeatScope)),
            session: session, bindings: Expressions.bindings(in: element.props, scope: repeatScope), path: path, itemScope: scope
        )
    }

    private func settle() async {
        for _ in 0..<30 { await Task.yield() }
    }

    private static let title: JSONValue = ["type": "TextField", "props": ["label": "T", "value": ["$bindItem": "title"]]]
    private static let draft: JSONValue = ["type": "TextField", "props": ["label": "Draft"]]

    private func rows(key: String?, children: [String: JSONValue], state: JSONValue) -> Spec {
        var config: [String: JSONValue] = ["statePath": "/rows"]
        if let key { config["key"] = .string(key) }
        var elements = children
        elements["root"] = ["type": "VStack", "children": ["list"]]
        elements["list"] = ["type": "VStack", "repeat": .object(config), "children": .array(children.keys.sorted().map(JSONValue.string))]
        return screenSpec(elements, state: state)
    }

    private func row(_ item: ItemIdentity, _ key: String) -> InstancePath {
        InstancePath(scope: .main, steps: [.init(key: "root"), .init(key: "list"), .init(key: key, item: item)])
    }

    // MARK: A. Item slots

    /// Clearing a keyless row's slot and filling it with a new object: the old row's binding,
    /// draft and lifetime are gone, so the new row's title is never overwritten.
    @Test func clearingAndRefillingAKeylessSlotRetiresTheOldRow() throws {
        let session = FormSession(spec: rows(key: nil, children: ["title": Self.title, "draft": Self.draft], state: ["rows": [["title": "old"]]]))
        let binding = try context(session, row(.index(0), "title")).binding("value", emitsChange: false)
        try context(session, row(.index(0), "draft")).binding("value", emitsChange: false).wrappedValue = "old draft"
        session.store.set(nil, at: "/rows/0")
        session.store.set(["title": "new"], at: "/rows/0")
        binding.wrappedValue = "late"
        #expect(session.store.peek(at: "/rows/0/title") == "new")
        #expect(session.localValues.value("value", at: row(.index(0), "draft")) == nil)
    }

    /// One write replacing a keyed row's slot, even with the same key, ends the row's lifetimes:
    /// whatever wrote it from outside the row put another item there as far as the session can tell.
    @Test func replacingAKeyedSlotFromOutsideRetiresTheRow() throws {
        let session = FormSession(spec: rows(key: "id", children: ["title": Self.title, "draft": Self.draft],
                                             state: ["rows": [["id": "a", "title": "old"]]]))
        let binding = try context(session, row(.key("a", occurrence: 0), "title")).binding("value", emitsChange: false)
        try context(session, row(.key("a", occurrence: 0), "draft")).binding("value", emitsChange: false).wrappedValue = "draft"
        session.store.set(["id": "a", "title": "replaced"], at: "/rows/0")
        binding.wrappedValue = "late"
        #expect(session.store.peek(at: "/rows/0/title") == "replaced")
        #expect(session.localValues.value("value", at: row(.key("a", occurrence: 0), "draft")) == nil)
    }

    /// A row editing its own item in place (a string list bound with `{ "$bindItem": "" }`, or an
    /// action writing `{ "$item": "" }`) keeps its lifetime: the binding keeps writing and the
    /// row's draft stays.
    @Test func aRowWritingItsOwnSlotKeepsItsLifetime() async throws {
        let tag: JSONValue = ["type": "TextField", "props": ["label": "Tag", "value": ["$bindItem": ""]]]
        let upper: JSONValue = ["type": "Button", "props": ["label": "Up"], "on": ["press": [
            "action": "setState", "params": ["statePath": ["$item": ""], "value": "UPPER"],
        ]]]
        let session = FormSession(spec: rows(key: nil, children: ["tag": tag, "draft": Self.draft, "up": upper], state: ["rows": ["a", "b"]]))
        let draftPath = row(.index(1), "draft")
        try context(session, draftPath).binding("value", emitsChange: false).wrappedValue = "kept"
        let binding = try context(session, row(.index(1), "tag")).binding("value", emitsChange: false)
        binding.wrappedValue = "b1"
        binding.wrappedValue = "b12"
        #expect(session.store.peek(at: "/rows") == ["a", "b12"])
        #expect(session.localValues.value("value", at: draftPath) == "kept")
        try context(session, row(.index(1), "up")).emit("press")
        #expect(await eventually { session.store.peek(at: "/rows/1") == "UPPER" })
        #expect(session.localValues.value("value", at: draftPath) == "kept")
        binding.wrappedValue = "again"
        #expect(session.store.peek(at: "/rows") == ["a", "again"])
        // Another row's write to this slot is a replacement.
        try context(session, row(.index(0), "tag")).binding("value", emitsChange: false).wrappedValue = "a!"
        session.store.set("other", at: "/rows/1")
        #expect(session.localValues.value("value", at: draftPath) == nil)
    }

    // MARK: G. Keyless rows of a moved keyed parent

    /// Groups keyed by `id` with keyless rows: reordering the groups by action keeps the rows'
    /// drafts, since each group's rows are compared where that group is now; changing a group's
    /// rows still ends the drafts there.
    @Test func keylessRowsFollowTheirKeyedGroupWhenGroupsMove() throws {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["groups"]],
            "groups": ["type": "VStack", "repeat": ["statePath": "/groups", "key": "id"], "children": ["rows"]],
            "rows": ["type": "VStack", "repeat": ["statePath": ["$item": "rows"]], "children": ["draft"]],
            "draft": Self.draft,
        ], state: ["groups": [["id": "g1", "rows": ["a", "b"]], ["id": "g2", "rows": ["c"]], ["id": "g3", "rows": ["d"]]]]))
        func draft(_ group: String, _ index: Int) -> InstancePath {
            InstancePath(scope: .main, steps: [
                .init(key: "root"), .init(key: "groups"), .init(key: "rows", item: .key(group, occurrence: 0)), .init(key: "draft", item: .index(index)),
            ])
        }
        try context(session, draft("g1", 1)).binding("value", emitsChange: false).wrappedValue = "g1 b"
        try context(session, draft("g2", 0)).binding("value", emitsChange: false).wrappedValue = "g2 c"
        session.store.set([["id": "g3", "rows": ["d"]], ["id": "g2", "rows": ["c"]], ["id": "g1", "rows": ["a", "b"]]], at: "/groups")
        #expect(session.localValues.value("value", at: draft("g1", 1)) == "g1 b")
        #expect(session.localValues.value("value", at: draft("g2", 0)) == "g2 c")
        session.store.set([["id": "g3", "rows": ["d"]], ["id": "g2", "rows": ["c"]], ["id": "g1", "rows": ["z", "a", "b"]]], at: "/groups")
        #expect(session.localValues.value("value", at: draft("g1", 1)) == nil, "g1's keyless rows moved")
        #expect(session.localValues.value("value", at: draft("g2", 0)) == "g2 c")
    }

    // MARK: C. Watchers with equivalent placements

    final class Gate { var continuations: [CheckedContinuation<Void, Never>] = [] }

    /// Under g1, g1's row renders twice: through `/groups/0/rows` (first, while g1 is at index 0)
    /// and through `{ "$item": "rows" }`. Its watcher starts from the first placement and suspends;
    /// reordering the groups moves that placement onto g2's rows, but g1's row still renders under
    /// g1 through the other placement, so its chain finishes, for g1's row.
    @Test func aWatcherSurvivesOneOfItsEquivalentPlacementsMoving() async {
        let gate = Gate()
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["groups"]],
            "groups": ["type": "VStack", "repeat": ["statePath": "/groups", "key": "id"], "children": ["first", "rows"]],
            "first": ["type": "VStack", "repeat": ["statePath": "/groups/0/rows", "key": "id"], "children": ["watcher"]],
            "rows": ["type": "VStack", "repeat": ["statePath": ["$item": "rows"], "key": "id"], "children": ["watcher"]],
            "watcher": ["type": "Text", "watch": ["/trigger": [
                ["action": "wait"],
                ["action": "setState", "params": ["statePath": ["$item": "seen"], "value": true]],
            ]]],
        ], state: ["groups": [["id": "g1", "rows": [["id": "r", "title": "g1 r"]]], ["id": "g2", "rows": [["id": "q", "title": "g2 q"]]]]]))
        // g1's row under g1 (two placements), g1's row under g2 (`first` there), g2's row.
        #expect(session.renderPlan.watchers(of: "/trigger").count == 3)
        session.actions.register("wait") { _, _ in await withCheckedContinuation { gate.continuations.append($0) } }
        session.store.set(true, at: "/trigger")
        #expect(await eventually { gate.continuations.count == 3 })
        let groups = session.store.peek(at: "/groups")?.arrayValue ?? []
        session.store.set(.array(groups.reversed()), at: "/groups")
        for continuation in gate.continuations { continuation.resume() }
        gate.continuations = []
        #expect(await eventually { session.store.peek(at: "/groups/1/rows/0/seen") == true }, "g1's row (now at index 1) is marked")
        await settle()
        #expect(session.store.peek(at: "/groups/0/rows/0/seen") == true, "g2's own watcher marks g2's row")
        #expect(session.store.peek(at: "/groups/0/rows/0/id") == "q")
    }

    // MARK: D. endReached

    private func feed(key: String?, items: JSONValue) -> Spec {
        var config: [String: JSONValue] = ["statePath": "/items"]
        if let key { config["key"] = .string(key) }
        return screenSpec([
            "root": ["type": "ScrollView", "children": ["list"]],
            "list": ["type": "LazyVStack", "on": ["endReached": ["action": "loadMore"]], "repeat": .object(config), "children": ["row"]],
            "row": ["type": "Text", "props": ["content": ["$item": "title"]]],
        ], state: ["items": items])
    }

    private func feedRow(_ item: ItemIdentity) -> InstancePath {
        InstancePath(scope: .main, steps: [.init(key: "root"), .init(key: "list"), .init(key: "row", item: item)])
    }

    /// A row that is no longer the end (a stale view's callback), or whose lifetime ended, runs
    /// nothing; the current end does.
    @Test func endReachedRunsOnlyForTheCurrentEndRow() async {
        let session = FormSession(spec: feed(key: "id", items: [["id": "a", "title": "A"], ["id": "b", "title": "B"]]))
        var loads = 0
        session.actions.register("loadMore") { _, _ in loads += 1 }
        let container = session.lifetime(at: ["root", "list"])
        let b = session.lifetime(at: feedRow(.key("b", occurrence: 0)))
        session.store.set([["id": "a", "title": "A"], ["id": "b", "title": "B"], ["id": "c", "title": "C"]], at: "/items")
        session.containerEndReached(key: "list", container: container, row: b)
        await settle()
        #expect(loads == 0, "b is not the end any more")
        let c = session.lifetime(at: feedRow(.key("c", occurrence: 0)))
        session.store.set([["id": "a", "title": "A"], ["id": "b", "title": "B"]], at: "/items")
        session.containerEndReached(key: "list", container: container, row: c)
        await settle()
        #expect(loads == 0, "c was removed")
        session.containerEndReached(key: "list", container: container, row: session.lifetime(at: feedRow(.key("b", occurrence: 0))))
        #expect(await eventually { loads == 1 })
    }

    /// Two lifetimes of the end row at the same path and count (a keyless last row replaced by
    /// another item) are two ends.
    @Test func anotherLifetimeAtTheSameEndReArmsEndReached() async {
        let session = FormSession(spec: feed(key: nil, items: [["title": "X"], ["title": "Y"]]))
        var loads = 0
        session.actions.register("loadMore") { _, _ in loads += 1 }
        let container = session.lifetime(at: ["root", "list"])
        session.containerEndReached(key: "list", container: container, row: session.lifetime(at: feedRow(.index(1))))
        #expect(await eventually { loads == 1 })
        session.containerEndReached(key: "list", container: container, row: session.lifetime(at: feedRow(.index(1))))
        await settle()
        #expect(loads == 1, "the same end runs once")
        session.store.set([["title": "X"], ["title": "Z"]], at: "/items")
        session.containerEndReached(key: "list", container: container, row: session.lifetime(at: feedRow(.index(1))))
        #expect(await eventually { loads == 2 }, "Z is another end than Y")
    }

    /// Hosted: the visible end row of a `LazyVStack` gets another lifetime at the same path (a
    /// keyless last item replaced from outside): the trigger re-arms for the new end.
    @Test func aNewLifetimeAtTheVisibleEndRunsEndReachedAgain() async {
        let session = FormSession(spec: feed(key: nil, items: [["title": "X"], ["title": "Y"]]))
        var loads = 0
        session.actions.register("loadMore") { _, _ in loads += 1 }
        let host = ScreenHosting.host(session)
        defer { host.close() }
        await settle()
        host.layout()
        #expect(await eventually { loads == 1 })
        let first = session.lifetime(at: feedRow(.index(1)))
        session.store.set(["title": "Z"], at: "/items/1")
        #expect(!first.isLive, "the slot write retired the end row")
        host.layout()
        await settle()
        host.layout()
        #expect(await eventually { loads == 2 }, "the new end row runs endReached")
    }

    // MARK: F. FormField equality

    /// A field the host builds for a plain form's element equals (and hashes like) the session's;
    /// repeated fields are still told apart by the lifetime they were issued for.
    @Test func hostBuiltPlainFieldsEqualTheSessionsFields() throws {
        let element: JSONValue = ["type": "TextField", "props": [
            "label": "Email", "value": ["$bindState": "/email"], "checks": [["type": "required", "message": "Required"]],
        ]]
        let spec = screenSpec(["root": ["type": "Form", "children": ["email"]], "email": element])
        let session = FormSession(spec: spec)
        let issued = try #require(session.visibleFields.first)
        let emailElement = try #require(spec.elements["email"])
        let built = try #require(FormField(key: "email", element: emailElement))
        #expect(built == issued)
        #expect(Set([issued]).contains(built))

        let rows = FormSession(spec: rows(key: "id", children: ["title": [
            "type": "TextField", "props": ["label": "T", "value": ["$bindItem": "title"], "checks": [["type": "required", "message": "R"]]],
        ]], state: ["rows": [["id": "a", "title": ""]]]))
        let old = try #require(rows.visibleFields.first)
        rows.store.set([], at: "/rows")
        rows.store.set([["id": "a", "title": ""]], at: "/rows")
        let new = try #require(rows.visibleFields.first)
        #expect(old != new, "another lifetime of the same row is another field")
        #expect(new == rows.visibleFields.first)
    }
}
