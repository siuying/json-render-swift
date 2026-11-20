import Foundation
import SwiftUI
import Testing
@testable import JSONRenderSwiftUI

/// Which item an action chain from a repeat item acts on: resolved after every suspension
/// (confirmation, host handler, follow-up) against the originating item's identity; once that item
/// is gone, positional mutations are refused and other actions get its last data. Bindings,
/// validation callbacks and events of a retired instance do nothing.
@Suite("Repeat: action targets", .serialized)
@MainActor
struct ActionTargetTests {
    private typealias Item = RepeatSpecs
    final class Gate { var continuations: [CheckedContinuation<Void, Never>] = [] }

    private func titles(_ session: FormSession) -> [String] {
        (session.store.peek(at: "/todos")?.arrayValue ?? []).map { $0["title"]?.stringValue ?? "" }
    }

    private func path(_ item: ItemIdentity, _ key: String) -> InstancePath {
        InstancePath(scope: .main, steps: [.init(key: "root"), .init(key: "list"), .init(key: key, item: item)])
    }

    /// The context a row's view renders with (its lifetime captured now).
    private func context(_ session: FormSession, _ item: ItemIdentity, _ key: String) throws -> ComponentContext {
        let plan = session.renderPlan
        let instance = try #require(plan.instance(at: path(item, key)))
        return ComponentContext(
            key: key, element: try #require(session.spec?.elements[key]), props: Props([:]), session: session,
            bindings: [:], path: path(item, key), itemScope: plan.instances[instance].scope
        )
    }

    private func context(_ session: FormSession, _ id: String, _ key: String) throws -> ComponentContext {
        try context(session, .key(id, occurrence: 0), key)
    }

    private let abc = [RepeatSpecs.item("a", "A"), RepeatSpecs.item("b", "B"), RepeatSpecs.item("c", "C")]
    private let removeWithConfirm: JSONValue = [
        "action": "removeState", "params": ["statePath": "/todos", "index": ["$index": true]],
        "confirm": ["title": "Delete?", "message": ""],
    ]

    private func button(_ press: JSONValue) -> JSONValue {
        ["type": "Button", "props": ["label": "Go"], "on": ["press": press]]
    }

    // MARK: Confirmation

    @Test func aConfirmedRemovalActsOnTheOriginatingRowAfterAReorder() async throws {
        let session = FormSession(spec: Item.todos(abc, rowChildren: ["button": button(removeWithConfirm)]))
        try context(session, "b", "button").emit("press")
        #expect(await eventually { session.confirmation != nil })
        session.store.set(.array([abc[1], abc[0], abc[2]]), at: "/todos")
        session.resolveConfirmation(true)
        #expect(await eventually { titles(session).count == 2 })
        #expect(titles(session) == ["A", "C"], "b was removed, not the row now at b's old index")
    }

    @Test func aConfirmedRemovalWhoseRowIsGoneRemovesNothing() async throws {
        let press: JSONValue = [removeWithConfirm, ["action": "after"]]
        let session = FormSession(spec: Item.todos(abc, rowChildren: ["button": button(press)]))
        var after = 0
        session.actions.register("after") { _, _ in after += 1 }
        try context(session, "b", "button").emit("press")
        #expect(await eventually { session.confirmation != nil })
        session.store.set(.array([abc[0], abc[2]]), at: "/todos")
        session.resolveConfirmation(true)
        for _ in 0..<30 { await Task.yield() }
        #expect(titles(session) == ["A", "C"], "c, now at b's old index, is kept")
        #expect(after == 0, "the refused removal stops the chain")
    }

    // MARK: Host handlers and follow-ups

    /// The follow-up that mutates carries its own confirmation, and the item moves both while the
    /// handler runs and while that confirmation is open: it removes the originating row.
    @Test func followUpsResolveAfterTheHandlerReturns() async throws {
        let gate = Gate()
        let session = FormSession(spec: Item.todos(abc, rowChildren: ["button": button([
            "action": "wait",
            "onSuccess": [
                "action": "removeState", "params": ["statePath": "/todos", "index": ["$index": true]],
                "confirm": ["title": "Delete?", "message": ""],
            ],
        ])]))
        session.actions.register("wait") { _, _ in await withCheckedContinuation { gate.continuations.append($0) } }
        try context(session, "b", "button").emit("press")
        #expect(await eventually { gate.continuations.count == 1 })
        session.store.set(.array([abc[2], abc[0], abc[1]]), at: "/todos")
        gate.continuations.removeFirst().resume()
        #expect(await eventually { session.confirmation != nil })
        session.store.set(.array([abc[1], abc[2], abc[0]]), at: "/todos")
        session.resolveConfirmation(true)
        #expect(await eventually { titles(session).count == 2 })
        #expect(titles(session) == ["C", "A"])
    }

    /// `[removeState, save]` with the removal confirmed after the item moved: the removal acts on
    /// the item where it is then, and `save` gets the removed item's data and that index, not the
    /// data of the item that took its index; an item pointer (top-level `$item`) no longer resolves.
    @Test func actionsAfterTheItemIsGoneGetItsLastData() async throws {
        let session = FormSession(spec: Item.todos(abc, rowChildren: ["button": button([
            removeWithConfirm,
            ["action": "save", "params": ["row": ["id": ["$item": "id"], "title": ["$item": "title"]], "pointer": ["$item": "title"],
                                          "index": ["$index": true]]],
        ])]))
        var saved: [JSONValue] = []
        session.actions.register("save") { params, _ in saved.append(.object(params)) }
        try context(session, "b", "button").emit("press")
        #expect(await eventually { session.confirmation != nil })
        session.store.set(.array([abc[1], abc[2], abc[0]]), at: "/todos")
        session.resolveConfirmation(true)
        #expect(await eventually { saved.count == 1 })
        #expect(titles(session) == ["C", "A"])
        #expect(saved.first == ["row": ["id": "b", "title": "B"], "index": 0])
    }

    @Test func positionalMutationsAfterTheItemIsGoneAreRefused() async throws {
        let session = FormSession(spec: Item.todos(abc, rowChildren: ["button": button([
            ["action": "removeState", "params": ["statePath": "/todos", "index": ["$index": true]]],
            ["action": "setState", "params": ["statePath": ["$item": "title"], "value": "late"]],
            ["action": "after"],
        ])]))
        var after = 0
        session.actions.register("after") { _, _ in after += 1 }
        try context(session, "b", "button").emit("press")
        for _ in 0..<30 { await Task.yield() }
        #expect(titles(session) == ["A", "C"], "c was not renamed")
        #expect(after == 0)
    }

    // MARK: Items without a unique key

    /// A keyless item is identified by its position; a chain from it also requires the item's
    /// value to be unchanged since it last resolved it, so an insert in front during the
    /// confirmation doesn't redirect it to the item that slid into its position.
    @Test func aKeylessRowsChainDetachesWhenAnotherItemTakesItsPosition() async throws {
        let session = FormSession(spec: Item.todos(abc, key: nil, rowChildren: ["button": button([
            ["action": "setState", "params": ["statePath": ["$item": "done"], "value": true]],
            removeWithConfirm,
        ])]))
        try context(session, .index(1), "button").emit("press")
        #expect(await eventually { session.confirmation != nil })
        #expect(session.store.peek(at: "/todos/1/done") == true, "its own write doesn't detach it")
        let current = session.store.peek(at: "/todos")?.arrayValue ?? []
        session.store.set(.array([Item.item("z", "Z")] + current), at: "/todos")
        session.resolveConfirmation(true)
        for _ in 0..<30 { await Task.yield() }
        #expect(titles(session) == ["Z", "A", "B", "C"], "nothing was removed")

        // Undisturbed, the same chain removes its own row.
        session.store.set(.array(abc), at: "/todos")
        try context(session, .index(1), "button").emit("press")
        #expect(await eventually { session.confirmation != nil })
        session.resolveConfirmation(true)
        #expect(await eventually { titles(session) == ["A", "C"] })
    }

    // MARK: Watchers and container chains

    @Test func aWatchersConfirmedRemovalActsOnItsOwnItem() async {
        let watcher: JSONValue = ["type": "Text", "watch": ["/trigger": .object(removeWithConfirm.objectValue!)],
                                  "visible": ["$item": "watching"]]
        var items = abc
        items[1] = items[1].setting(true, at: "/watching")
        let session = FormSession(spec: Item.todos(items, rowChildren: ["watcher": watcher]))
        session.store.set(true, at: "/trigger")
        #expect(await eventually { session.confirmation != nil })
        session.store.set(.array([items[1], items[0], items[2]]), at: "/todos")
        session.resolveConfirmation(true)
        #expect(await eventually { titles(session).count == 2 })
        #expect(titles(session) == ["A", "C"])
    }

    /// `endReached` of a lazy stack inside each group writes its own group's flag, wherever the
    /// group has moved; the chain stops when its group goes.
    @Test func containerChainsActOnTheirOwnItem() async throws {
        let gate = Gate()
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "repeat": ["statePath": "/groups", "key": "id"], "children": ["feed"]],
            "feed": ["type": "LazyVStack", "on": ["endReached": [
                ["action": "wait"],
                ["action": "setState", "params": ["statePath": ["$item": "loaded"], "value": true]],
            ]], "children": ["label"]],
            "label": ["type": "Text", "props": ["content": ["$item": "id"]]],
        ], state: ["groups": [["id": "g1"], ["id": "g2"], ["id": "g3"]]]))
        session.actions.register("wait") { _, _ in await withCheckedContinuation { gate.continuations.append($0) } }
        let feed = { (id: String) in
            session.lifetime(at: InstancePath(scope: .main, steps: [.init(key: "root"), .init(key: "feed", item: .key(id, occurrence: 0))]))
        }
        let g2 = feed("g2"), g3 = feed("g3")
        session.runContainerEvent("endReached", key: "feed", container: g2)
        session.runContainerEvent("endReached", key: "feed", container: g3)
        #expect(await eventually { gate.continuations.count == 2 })
        session.store.set([["id": "g2"], ["id": "g1"]], at: "/groups")
        for continuation in gate.continuations { continuation.resume() }
        for _ in 0..<30 { await Task.yield() }
        #expect(session.store.peek(at: "/groups") == [["id": "g2", "loaded": true], ["id": "g1"]],
                "g2's flag, at g2's new index; g3's chain stopped with g3")
    }

    // MARK: Retired instances

    @Test func aRetainedItemBindingDoesNotWriteIntoANewItemWithTheSameKey() throws {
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
        let bindingOfB = try #require(captured.bindings["root/list/title[b]"])
        session.store.set(.array([Item.item("a", "A")]), at: "/todos")
        session.store.set(.array([Item.item("a", "A"), Item.item("b", "new B")]), at: "/todos")
        bindingOfB.wrappedValue = "late"
        #expect(titles(session) == ["A", "new B"])
        host.layout()
        try #require(captured.bindings["root/list/title[b]"]).wrappedValue = "typed"
        #expect(titles(session) == ["A", "typed"], "the new row's own binding writes")
    }

    /// A write a retired instance drops dispatches no `change` and validates nothing.
    @Test func aDroppedWriteNeitherDispatchesNorValidates() async throws {
        let note: JSONValue = [
            "type": "TextField", "props": ["label": "Note", "checks": [["type": "required", "message": "Required"]],
                                           "value": ["$bindItem": "title"], "validateOn": "blur"],
            "on": ["change": ["action": "record"]],
        ]
        let unbound: JSONValue = ["type": "TextField", "props": ["label": "Draft"], "on": ["change": ["action": "record"]]]
        let session = FormSession(spec: Item.todos([Item.item("a", "A"), Item.item("b", "B")], rowChildren: ["note": note, "draft": unbound]))
        var recorded = 0
        session.actions.register("record") { _, _ in recorded += 1 }
        let noteOfB = try context(session, "b", "note")
        let draft = try context(session, "b", "draft").binding("value", finishesEditing: true)
        let title = noteOfB.binding("value", finishesEditing: true)
        session.store.set(.array([Item.item("a", "A")]), at: "/todos")
        session.store.set(.array([Item.item("a", "A"), Item.item("b", "")]), at: "/todos")
        draft.wrappedValue = "late"
        title.wrappedValue = "late"
        noteOfB.didFinishEditing()
        noteOfB.emit("change")
        for _ in 0..<30 { await Task.yield() }
        #expect(recorded == 0)
        #expect(titles(session) == ["A", ""])
        let newB = try #require(session.visibleFields.first { $0.instance == path(.key("b", occurrence: 0), "note") })
        #expect(!session.validation.field(for: newB).touched, "the new b was not blurred by the old b's field")
        #expect(session.localValues.value("value", at: path(.key("b", occurrence: 0), "draft")) == nil)
    }

    /// A path inside a repeat that is not planned gets an ended lifetime, so it can't be inherited.
    @Test func unplannedItemPathsGetEndedLifetimes() {
        let session = FormSession(spec: Item.todos([Item.item("a")]))
        let gone = session.lifetime(at: path(.key("zz", occurrence: 0), "title"))
        #expect(!gone.isLive)
        #expect(!gone.set("x", for: "value"))
        #expect(session.lifetime(at: path(.key("a", occurrence: 0), "title")).isLive)
    }
}

/// A chain whose item was retired by anything but its own step halts completely; one that retired
/// its own item goes on with the item's last data, to host actions and literal destinations only.
@Suite("Repeat: retired chains", .serialized)
@MainActor
struct RetiredChainTests {
    private typealias Item = RepeatSpecs

    private func context(_ session: FormSession, _ id: String, _ key: String) throws -> ComponentContext {
        let path = InstancePath(scope: .main, steps: [.init(key: "root"), .init(key: "list"), .init(key: key, item: .key(id, occurrence: 0))])
        let plan = session.renderPlan
        let instance = try #require(plan.instance(at: path))
        return ComponentContext(
            key: key, element: try #require(session.spec?.elements[key]), props: Props([:]), session: session,
            bindings: [:], path: path, itemScope: plan.instances[instance].scope
        )
    }

    private func button(_ press: JSONValue) -> JSONValue {
        ["type": "Button", "props": ["label": "Go"], "on": ["press": press]]
    }

    /// A rename confirmation is open; the row's slot is replaced from outside; the confirmed
    /// rename writes nothing, not even to its literal destination, and nothing after it runs.
    @Test func aConfirmedRenameAfterItsRowWasReplacedWritesNothing() async throws {
        let session = FormSession(spec: Item.todos([Item.item("a", "A"), Item.item("b", "B")], rowChildren: ["button": button([
            ["action": "setState", "params": ["statePath": "/todos/0/title", "value": "renamed"], "confirm": ["title": "Rename?", "message": ""]],
            ["action": "after"],
        ])]))
        var after = 0
        session.actions.register("after") { _, _ in after += 1 }
        try context(session, "a", "button").emit("press")
        #expect(await eventually { session.confirmation != nil })
        session.store.set(["id": "a", "title": "replacement"], at: "/todos/0")
        session.resolveConfirmation(true)
        for _ in 0..<30 { await Task.yield() }
        #expect(session.store.peek(at: "/todos/0/title") == "replacement")
        #expect(after == 0)
    }

    /// A host action removes the row while the chain waits: the follow-up `set` and later bindings
    /// don't run.
    @Test func aRowRemovedWhileItsHandlerRunsStopsTheChain() async throws {
        final class Gate { var continuation: CheckedContinuation<Void, Never>? }
        let gate = Gate()
        let session = FormSession(spec: Item.todos([Item.item("a", "A"), Item.item("b", "B")], rowChildren: ["button": button([
            ["action": "wait", "onSuccess": ["set": ["/done": true]]],
            ["action": "setState", "params": ["statePath": "/log", "value": "ran"]],
        ])]))
        session.actions.register("wait") { _, _ in await withCheckedContinuation { gate.continuation = $0 } }
        try context(session, "a", "button").emit("press")
        #expect(await eventually { gate.continuation != nil })
        session.store.set([Item.item("b", "B")], at: "/todos")
        gate.continuation?.resume()
        for _ in 0..<30 { await Task.yield() }
        #expect(session.store.peek(at: "/done") == nil)
        #expect(session.store.peek(at: "/log") == nil)
    }

    /// `[removeState, save, setState /lastRemoved]`: the chain removed its own row, so it goes on
    /// with the row's last data.
    @Test func aChainThatRemovedItsOwnRowGoesOnToLiteralDestinations() async throws {
        let session = FormSession(spec: Item.todos([Item.item("a", "A"), Item.item("b", "B")], rowChildren: ["button": button([
            ["action": "removeState", "params": ["statePath": "/todos", "index": ["$index": true]]],
            ["action": "save", "params": ["row": ["title": ["$item": "title"]]]],
            ["action": "setState", "params": ["statePath": "/lastRemoved", "value": ["id": ["$item": "id"]]]],
        ])]))
        var saved: [JSONValue] = []
        session.actions.register("save") { params, _ in saved.append(.object(params)) }
        try context(session, "b", "button").emit("press")
        #expect(await eventually { session.store.peek(at: "/lastRemoved") != nil })
        #expect(saved == [["row": ["title": "B"]]])
        #expect(session.store.peek(at: "/lastRemoved") == ["id": "b"])
    }
}
