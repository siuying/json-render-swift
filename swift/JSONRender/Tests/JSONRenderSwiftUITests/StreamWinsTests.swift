import Foundation
import SwiftUI
import Testing
@testable import JSONRenderSwiftUI

/// Streamed state of a same-root spec and the arrays a `repeat` expands: live wins while the seed of
/// such an array is unchanged, stream wins (the whole array replaced, everything acting for its
/// items ended) once it changes. Everything else merges as it always has.
@Suite("State merge: stream wins for lists", .serialized)
@MainActor
struct StreamWinsTests {
    private typealias Item = RepeatSpecs

    // MARK: The rule, on documents

    @Test func anUnchangedListSeedKeepsTheLiveListExactly() {
        let live: JSONValue = ["todos": [["id": "b", "title": "edited"], ["id": "mine"]], "name": ""]
        let merged = StateMerge.merge(
            current: live, oldSeed: ["todos": [["id": "a"], ["id": "b"]], "name": ""],
            newSeed: ["todos": [["id": "a"], ["id": "b"]], "name": "", "plan": "free"], repeated: ["/todos"]
        )
        #expect(merged == ["todos": [["id": "b", "title": "edited"], ["id": "mine"]], "name": "", "plan": "free"])
    }

    @Test func aChangedListSeedReplacesTheLiveList() {
        let result = StateMerge.merge(
            current: ["todos": [["id": "b", "title": "edited"], ["id": "mine"]], "name": "typed"],
            oldSeed: ["todos": [["id": "a"], ["id": "b"]], "name": ""],
            newSeed: ["todos": [["id": "z"], ["id": "a"], ["id": "b"]], "name": ""],
            declarations: RepeatDeclarations(arrays: ["/todos"])
        )
        let merged = result.state, replaced = result.streamed
        #expect(merged == ["todos": [["id": "z"], ["id": "a"], ["id": "b"]], "name": "typed"])
        #expect(replaced == ["/todos"])
    }

    /// Only the outermost repeated array on a path decides: a change to one group's rows replaces
    /// every group.
    @Test func nestedListsGoWithTheirOutermostList() {
        let old: JSONValue = ["groups": [["id": "g1", "rows": [["id": "a"]]], ["id": "g2", "rows": [["id": "b"]]]]]
        let new = old.setting(.array([["id": "a"], ["id": "c"]]), at: "/groups/0/rows")
        let live = old.setting("edited", at: "/groups/1/rows/0/title")
        let result = StateMerge.merge(
            current: live, oldSeed: old, newSeed: new,
            declarations: RepeatDeclarations(arrays: ["/groups", "/groups/0/rows"])
        )
        let merged = result.state, replaced = result.streamed
        #expect(merged == new, "g2's edit goes too")
        #expect(replaced == ["/groups"])
    }

    @Test func aListAppearingDisappearingOrChangingTypeIsAChange() {
        let declarations = RepeatDeclarations(arrays: ["/form/todos"])
        func merge(_ live: JSONValue, _ old: JSONValue, _ new: JSONValue) -> (JSONValue, [String]) {
            let result = StateMerge.merge(current: live, oldSeed: old, newSeed: new, declarations: declarations)
            return (result.state, result.streamed)
        }
        let edited: JSONValue = ["form": ["todos": [["id": "a", "title": "mine"]], "name": "typed"]]
        #expect(merge(edited, ["form": ["todos": [["id": "a"]], "name": ""]], ["form": ["name": ""]])
            == (["form": ["name": "typed"]], ["/form/todos"]), "dropped by the stream")
        #expect(merge(edited, ["form": ["todos": [["id": "a"]], "name": ""]], ["form": ["todos": "none", "name": ""]])
            == (["form": ["todos": "none", "name": "typed"]], ["/form/todos"]), "another type")
        #expect(merge(["form": ["name": "typed"]], ["form": ["name": ""]], ["form": ["todos": [["id": "a"]], "name": ""]])
            == (["form": ["todos": [["id": "a"]], "name": "typed"]], ["/form/todos"]), "appearing")
        #expect(merge(edited, ["form": ["todos": [["id": "a"]], "name": ""]], ["other": 1])
            == (["form": ["name": "typed"], "other": 1], ["/form/todos"]), "its parent dropped")
        #expect(merge(["form": ["todos": [["id": "mine"]]]], ["form": ["name": ""]], ["form": ["name": "", "x": 1]])
            == (["form": ["todos": [["id": "mine"]], "name": "", "x": 1]], []), "absent from both seeds: the user's own list stays")
    }

    /// Arrays no repeat expands merge by index, as before lists existed, next to a list the stream wins.
    @Test func undeclaredArraysStillMergeByIndexBesideAStreamedList() {
        let merged = StateMerge.merge(
            current: ["tags": ["seeded", "mine"], "items": [["name": "typed"]], "todos": [["id": "a", "t": "mine"]]],
            oldSeed: ["tags": ["seeded"], "items": [["name": ""]], "todos": [["id": "a"]]],
            newSeed: ["tags": ["seeded", "streamed"], "items": [["name": "", "age": 0], ["name": "new"]], "todos": [["id": "a"], ["id": "b"]]],
            repeated: ["/todos"]
        )
        #expect(merged == [
            "tags": ["seeded", "mine", "streamed"], "items": [["name": "typed", "age": 0], ["name": "new"]], "todos": [["id": "a"], ["id": "b"]],
        ])
    }

    /// A repeated array inside an array no repeat expands (`/matrix/0/cells`): items of the outer
    /// array are paired by position only, which never proves they are the same, so once a list in
    /// it changed the stream wins the whole outer array.
    @Test func aChangedListInsideAnUndeclaredArrayStreamsTheWholeArray() {
        let declarations = RepeatDeclarations(arrays: ["/matrix/0/cells"])
        let newSeed: JSONValue = ["matrix": [["cells": [["id": "a"], ["id": "b"]], "label": ""], ["cells": [["id": "x"], ["id": "y"]]]]]
        let result = StateMerge.merge(
            current: ["matrix": [["cells": [["id": "a", "v": "mine"]], "label": "typed"], ["cells": [["id": "x", "v": "mine"]]]]],
            oldSeed: ["matrix": [["cells": [["id": "a"]], "label": ""], ["cells": [["id": "x"]]]]],
            newSeed: newSeed,
            declarations: declarations
        )
        #expect(result.state == newSeed)
        #expect(result.streamed == ["/matrix"])
    }

    /// An unchanged list inside an undeclared array keeps the live list where the live array has
    /// it, while the rest of the outer array merges by index.
    @Test func anUnchangedListInsideAnUndeclaredArrayStaysLive() {
        let result = StateMerge.merge(
            current: ["matrix": [["cells": [["id": "b"]], "label": "typed"]]],
            oldSeed: ["matrix": [["cells": [["id": "a"], ["id": "b"]], "label": ""]]],
            newSeed: ["matrix": [["cells": [["id": "a"], ["id": "b"]], "label": "", "note": "n"]]],
            declarations: RepeatDeclarations(arrays: ["/matrix/0/cells"])
        )
        #expect(result.state == ["matrix": [["cells": [["id": "b"]], "label": "typed", "note": "n"]]])
        #expect(result.streamed.isEmpty)
    }

    /// Declarations that could not be worked out: every array a seed has counts as changed.
    @Test func undeterminedDeclarationsLetTheStreamWinEveryArray() {
        let result = StateMerge.merge(
            current: ["todos": [["id": "a", "t": "mine"]], "tags": ["mine"], "own": ["x"], "name": "typed"],
            oldSeed: ["todos": [["id": "a"]], "tags": ["seeded"], "name": ""],
            newSeed: ["todos": [["id": "a"]], "tags": ["seeded"], "name": "", "plan": "free"],
            declarations: .incomplete
        )
        let merged = result.state, replaced = result.streamed
        #expect(merged == ["todos": [["id": "a"]], "tags": ["seeded"], "own": ["x"], "name": "typed", "plan": "free"])
        #expect(Set(replaced) == ["/todos", "/tags"])
    }

    /// A graph past the walk's budget: its declarations are undetermined, and a same-root update
    /// streams over every array instead of merging any of them by index.
    @Test func aGraphPastTheWalkBudgetFailsClosed() {
        var elements: [String: JSONValue] = ["list": ["type": "VStack", "repeat": ["statePath": "/todos"], "children": []]]
        let leaves = (0..<200).map { JSONValue.string("l\($0)") }
        for index in 0..<200 { elements["l\(index)"] = ["type": "Text"] }
        var children: [JSONValue] = ["list"]
        for index in 0..<1_001 {
            elements["e\(index)"] = ["type": "VStack", "children": .array(leaves)]
            children.append(.string("e\(index)"))
        }
        elements["root"] = ["type": "VStack", "children": .array(children)]
        let session = FormSession(spec: screenSpec(elements, state: ["todos": [], "tags": ["a"]]))
        #expect(!session.repeatDeclarations.isComplete)
        session.store.set(["mine"], at: "/tags")
        session.spec = screenSpec(elements, state: ["todos": [], "tags": ["a"], "name": "x"])
        #expect(session.store.peek(at: "/tags") == ["a"], "never merged by index")
    }

    // MARK: Sessions

    private func path(_ list: String, _ steps: [(String, ItemIdentity?)]) -> InstancePath {
        InstancePath(scope: .main, steps: [.init(key: "root")] + [.init(key: list)] + steps.map { .init(key: $0.0, item: $0.1) })
    }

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

    private static let title: JSONValue = ["type": "TextField", "props": ["label": "T", "value": ["$bindItem": "title"]]]
    private static let draft: JSONValue = ["type": "TextField", "props": ["label": "Draft"]]

    /// Review finding 1: groups keyed by `id`, rows nested both item-relative and through an
    /// absolute pointer to the first group's rows. A streamed reorder of the groups resets the
    /// groups: the edit is dropped, never moved onto another row, and a retained binding writes
    /// nothing afterwards.
    @Test func aStreamedMoveOfKeyedGroupsResetsTheirRows() throws {
        func spec(_ groups: JSONValue) -> Spec {
            screenSpec([
                "root": ["type": "VStack", "children": ["groups"]],
                "groups": ["type": "VStack", "repeat": ["statePath": "/groups", "key": "id"], "children": ["rows", "first"]],
                "rows": ["type": "VStack", "repeat": ["statePath": ["$item": "rows"], "key": "id"], "children": ["title"]],
                "first": ["type": "VStack", "repeat": ["statePath": "/groups/0/rows", "key": "id"], "children": ["title"]],
                "title": Self.title,
            ], state: ["groups": groups])
        }
        let g1: JSONValue = ["id": "g1", "rows": [["id": "a", "title": "1a"]]]
        let g2: JSONValue = ["id": "g2", "rows": [["id": "a", "title": "2a"]]]
        let session = FormSession(spec: spec([g1, g2]))
        let rowPath = path("groups", [("first", .key("g1", occurrence: 0)), ("title", .key("a", occurrence: 0))])
        let binding = try context(session, rowPath).binding("value", emitsChange: false)
        binding.wrappedValue = "edited"
        #expect(session.store.peek(at: "/groups/0/rows/0/title") == "edited")
        session.spec = spec([g2, g1])
        #expect(session.store.peek(at: "/groups") == [g2, g1], "the stream wins: no edit anywhere")
        binding.wrappedValue = "late"
        #expect(session.store.peek(at: "/groups") == [g2, g1], "the retained binding's lifetime ended")
    }

    /// Review finding 1: an unkeyed outer array; a streamed reorder never moves an edited row into
    /// another group.
    @Test func aStreamedMoveOfKeylessGroupsResetsTheirRows() throws {
        func spec(_ groups: JSONValue) -> Spec {
            screenSpec([
                "root": ["type": "VStack", "children": ["groups"]],
                "groups": ["type": "VStack", "repeat": ["statePath": "/groups"], "children": ["rows"]],
                "rows": ["type": "VStack", "repeat": ["statePath": ["$item": "rows"], "key": "id"], "children": ["title", "draft"]],
                "title": Self.title, "draft": Self.draft,
            ], state: ["groups": groups])
        }
        let g1: JSONValue = ["rows": [["id": "a", "title": "1a"]]]
        let g2: JSONValue = ["rows": [["id": "a", "title": "2a"]]]
        let session = FormSession(spec: spec([g1, g2]))
        let draftPath = InstancePath(scope: .main, steps: [
            .init(key: "root"), .init(key: "groups"), .init(key: "rows", item: .index(0)), .init(key: "draft", item: .key("a", occurrence: 0)),
        ])
        let draft = try context(session, draftPath).binding("value", emitsChange: false)
        draft.wrappedValue = "mine"
        try context(session, draftPath.replacingLast(with: "title")).binding("value", emitsChange: false).wrappedValue = "edited"
        session.spec = spec([g2, g1])
        #expect(session.store.peek(at: "/groups") == [g2, g1])
        #expect(session.localValues.value("value", at: draftPath) == nil, "the draft doesn't follow index 0 into g2")
        draft.wrappedValue = "late"
        #expect(session.localValues.value("value", at: draftPath) == nil)
    }

    /// Review finding 3: two repeats over one array, keyed by `id` and by `code`. A streamed change
    /// to the array ends both presentations' lifetimes: neither carries its draft or edit onto
    /// what the stream put there.
    @Test func twoRepeatsKeyedDifferentlyOverOneStreamedArrayBothReset() throws {
        func spec(_ items: JSONValue) -> Spec {
            screenSpec([
                "root": ["type": "VStack", "children": ["byID", "byCode"]],
                "byID": ["type": "VStack", "repeat": ["statePath": "/items", "key": "id"], "children": ["title", "draft"]],
                "byCode": ["type": "VStack", "repeat": ["statePath": "/items", "key": "code"], "children": ["title", "draft"]],
                "title": Self.title, "draft": Self.draft,
            ], state: ["items": items])
        }
        let a: JSONValue = ["id": "a", "code": "x", "title": "A"], b: JSONValue = ["id": "b", "code": "y", "title": "B"]
        let session = FormSession(spec: spec([a, b]))
        let byID = path("byID", [("draft", .key("a", occurrence: 0))])
        let byCode = path("byCode", [("draft", .key("x", occurrence: 0))])
        let idDraft = try context(session, byID).binding("value", emitsChange: false)
        idDraft.wrappedValue = "id draft"
        try context(session, byCode).binding("value", emitsChange: false).wrappedValue = "code draft"
        let title = try context(session, path("byID", [("title", .key("a", occurrence: 0))])).binding("value", emitsChange: false)
        title.wrappedValue = "edited"
        let streamed: JSONValue = [["id": "b", "code": "x", "title": "B"], ["id": "a", "code": "y", "title": "A"]]
        session.spec = spec(streamed)
        #expect(session.store.peek(at: "/items") == streamed)
        #expect(session.localValues.value("value", at: byID) == nil)
        #expect(session.localValues.value("value", at: byCode) == nil)
        idDraft.wrappedValue = "late"
        title.wrappedValue = "late"
        #expect(session.store.peek(at: "/items") == streamed)
        #expect(session.localValues.value("value", at: byID) == nil)
    }

    /// Review finding 4: a list cut off by the render limits, with a visible draft. A streamed change
    /// outside the list keeps the draft and the list as they are; a streamed change inside it
    /// resets the list (documented).
    @Test func aStreamedChangeOutsideATruncatedListKeepsItsDraft() throws {
        func spec(_ todos: [JSONValue], heading: String) -> Spec {
            Item.todos(todos, rowChildren: ["title": Self.title, "draft": Self.draft], extraState: ["heading": .string(heading)])
        }
        let todos = (0..<10).map { Item.item("i\($0)", "T\($0)") }
        let session = FormSession(spec: spec(todos, heading: "A"), renderLimits: RenderLimits(maxElements: 8))
        #expect(session.isRenderTruncated)
        let draftPath = InstancePath(scope: .main, steps: [.init(key: "root"), .init(key: "list"), .init(key: "draft", item: .key("i1", occurrence: 0))])
        try context(session, draftPath).binding("value", emitsChange: false).wrappedValue = "mine"
        session.store.set("edited", at: "/todos/1/title")
        let live = session.store.peek(at: "/todos")
        session.spec = spec(todos, heading: "B")
        #expect(session.localValues.value("value", at: draftPath) == "mine")
        #expect(session.store.peek(at: "/todos") == live)
        #expect(session.store.peek(at: "/heading") == "B")
        var changed = todos
        changed[9] = Item.item("i9", "streamed")
        session.spec = spec(changed, heading: "B")
        #expect(session.localValues.value("value", at: draftPath) == nil, "a streamed change inside the list resets it")
        #expect(session.store.peek(at: "/todos") == .array(changed))
    }

    /// An action chain waiting for its confirmation when the stream wins its list never writes.
    @Test func aPendingChainOfAStreamedOverRowWritesNothing() async throws {
        let mark: JSONValue = ["type": "Button", "props": ["label": "Mark"], "on": ["press": [
            "action": "setState", "params": ["statePath": ["$item": "title"], "value": "marked"], "confirm": ["title": "Sure?", "message": ""],
        ]]]
        let session = FormSession(spec: Item.todos([Item.item("a", "A")], rowChildren: ["mark": mark]))
        try context(session, path("list", [("mark", .key("a", occurrence: 0))])).emit("press")
        #expect(await eventually { session.confirmation != nil })
        session.spec = Item.todos([Item.item("a", "A"), Item.item("b", "B")], rowChildren: ["mark": mark])
        session.resolveConfirmation(true)
        for _ in 0..<30 { await Task.yield() }
        #expect(session.store.peek(at: "/todos") == [Item.item("a", "A"), Item.item("b", "B")])
    }
}

extension InstancePath {
    /// The path with its last step's key replaced (same item).
    fileprivate func replacingLast(with key: String) -> InstancePath {
        var steps = steps
        let last = steps.removeLast()
        return InstancePath(scope: scope, steps: steps + [.init(key: key, item: last.item)])
    }
}

/// Seeded random sequences of user edits and drafts, action inserts, removals and reorders,
/// streamed updates (to a list, to a group's rows, outside the lists, or none), and handles used
/// late. After every streamed update:
/// (a) a list whose seed the update left alone is exactly what it was before;
/// (b) a list whose seed it changed equals the streamed list, and no lifetime of an item in it is
///     still live;
/// and at every step (c) no effect of a handle created before its list was last streamed over
/// (binding write, draft, pressed or confirmed chain) is ever seen.
@Suite("State merge: stream wins, properties", .serialized)
@MainActor
struct StreamWinsPropertyTests {
    typealias Random = IdentityPropertyTests.Random
    static let lists = ["/todos", "/groups"]
    static let confirm: JSONValue = ["title": "Sure?", "message": ""]

    static func spec(_ state: JSONValue) -> Spec {
        let rowChildren: JSONValue = ["title", "draft", "mark"]
        return screenSpec([
            "root": ["type": "VStack", "children": ["list", "groups", "name"]],
            "list": ["type": "VStack", "repeat": ["statePath": "/todos", "key": "id"], "children": rowChildren],
            "groups": ["type": "VStack", "repeat": ["statePath": "/groups", "key": "id"], "children": ["rows"]],
            "rows": ["type": "VStack", "repeat": ["statePath": ["$item": "rows"], "key": "id"], "children": rowChildren],
            "title": ["type": "TextField", "props": ["label": "T", "value": ["$bindItem": "title"]]],
            "draft": ["type": "TextField", "props": ["label": "Draft"]],
            "mark": ["type": "Button", "props": ["label": "Mark"], "on": ["press": [
                "action": "setState", "params": ["statePath": ["$item": "title"], "value": ["$state": "/tag"]], "confirm": confirm,
            ]]],
            "name": ["type": "TextField", "props": ["label": "Name", "value": ["$bindState": "/form/name"]]],
        ], state: state)
    }

    /// A handle and the step it was made at, with the list its item is in.
    enum Handle {
        case binding(Binding<JSONValue?>)
        case draft(Binding<JSONValue?>, InstancePath)
        case button(ComponentContext)
    }

    @MainActor
    final class Harness {
        var random: Random
        var seed: JSONValue
        let session: FormSession
        var step = 0
        var nextID = 0
        var handles: [(handle: Handle, list: String, made: Int)] = []
        /// The step at which the stream last won each list.
        var streamedAt: [String: Int] = [:]
        /// Tags written by each handle: tag → (list, step the handle was made).
        var tags: [String: (list: String, made: Int)] = [:]
        var pending: (list: String, made: Int)?
        var violations: [String] = []

        init(seed: UInt64) {
            random = Random(state: seed)
            self.seed = ["todos": [], "groups": [], "form": ["name": "", "tags": ["x"]], "tag": ""]
            session = FormSession(spec: StreamWinsPropertyTests.spec(self.seed))
            self.seed = self.seed.setting(.array((0..<3).map { _ in newItem() }), at: "/todos")
            self.seed = self.seed.setting(.array((0..<2).map { _ in newGroup() }), at: "/groups")
            session.spec = StreamWinsPropertyTests.spec(self.seed)
        }

        func newItem() -> JSONValue {
            nextID += 1
            return ["id": .string("i\(nextID)"), "title": ""]
        }

        func newGroup() -> JSONValue {
            nextID += 1
            return ["id": .string("g\(nextID)"), "rows": .array((0..<random.int(0..<3)).map { _ in newItem() })]
        }

        private func list(of path: InstancePath) -> String {
            path.steps.contains { $0.key == "groups" } ? "/groups" : "/todos"
        }

        private func context(_ key: String) -> ComponentContext? {
            let plan = session.renderPlan
            guard let instance = random.pick(plan.instancesByKey[key] ?? []), let scope = plan.instances[instance].scope,
                  let element = session.spec?.elements[key] else { return nil }
            let repeatScope = scope.repeatScope(in: session.store)
            return ComponentContext(
                key: key, element: element, props: Props(Expressions.resolveProps(element.props, state: session.store, scope: repeatScope)),
                session: session, bindings: Expressions.bindings(in: element.props, scope: repeatScope), path: plan.path(to: instance),
                itemScope: scope
            )
        }

        private func tag(for list: String, made: Int) -> JSONValue {
            nextID += 1
            let tag = "h\(nextID)"
            tags[tag] = (list, made)
            return .string(tag)
        }

        private func settle() async {
            for _ in 0..<20 { await Task.yield() }
        }

        /// A random array of items: the todos, or the rows of a group.
        private func randomArray() -> String {
            let groups = session.store.peek(at: "/groups")?.arrayValue ?? []
            guard random.chance(50), !groups.isEmpty else { return "/todos" }
            return "/groups/\(random.int(0..<groups.count))/rows"
        }

        func run(steps: Int) async {
            for _ in 0..<steps {
                step += 1
                switch random.int(0..<12) {
                case 0, 1:
                    guard let context = context("title") else { break }
                    let list = list(of: context.path)
                    let binding = context.binding("value", emitsChange: false)
                    binding.wrappedValue = tag(for: list, made: step)
                    handles.append((.binding(binding), list, step))
                case 2:
                    guard let context = context("draft") else { break }
                    let list = list(of: context.path)
                    let binding = context.binding("value", emitsChange: false)
                    binding.wrappedValue = tag(for: list, made: step)
                    handles.append((.draft(binding, context.path), list, step))
                case 3:
                    guard let context = context("mark") else { break }
                    handles.append((.button(context), list(of: context.path), step))
                    await press(context, list: list(of: context.path), made: step)
                case 4, 5:
                    guard let entry = random.pick(handles) else { break }
                    switch entry.handle {
                    case .binding(let binding): binding.wrappedValue = tag(for: entry.list, made: entry.made)
                    case .draft(let binding, _): binding.wrappedValue = tag(for: entry.list, made: entry.made)
                    case .button(let context): await press(context, list: entry.list, made: entry.made)
                    }
                case 6:
                    guard pending != nil else { break }
                    self.pending = nil
                    session.resolveConfirmation(random.chance(70))
                case 7:
                    let array = randomArray()
                    var items = session.store.peek(at: array)?.arrayValue ?? []
                    switch random.int(0..<3) {
                    case 0: items.insert(newItem(), at: random.int(0..<(items.count + 1)))
                    case 1: if !items.isEmpty { items.remove(at: random.int(0..<items.count)) }
                    default: items.shuffle(using: &random)
                    }
                    session.store.set(.array(items), at: array)
                case 8:
                    let array = randomArray()
                    if random.chance(50) {
                        await session.perform("pushState", params: ["statePath": .string(array), "value": newItem()])
                    } else if let count = session.store.peek(at: array)?.arrayValue?.count, count > 0 {
                        await session.perform("removeState", params: ["statePath": .string(array), "index": .number(Double(random.int(0..<count)))])
                    }
                case 9:
                    session.store.set(.string("typed\(step)"), at: "/form/name")
                default:
                    stream()
                }
                await settle()
                check()
                if !violations.isEmpty { return }
            }
        }

        private func press(_ context: ComponentContext, list: String, made: Int) async {
            if session.confirmation != nil {
                session.resolveConfirmation(false)
                await settle()
            }
            session.store.set(tag(for: list, made: made), at: "/tag")
            context.emit("press")
            pending = nil
            for _ in 0..<20 {
                await Task.yield()
                if session.confirmation != nil { break }
            }
            if session.confirmation != nil { pending = (list, made) }
        }

        /// A streamed update: a list's seed changed (the todos, a group's rows, the groups), or
        /// state outside the lists, or nothing but a new spec value.
        private func stream() {
            let before = Dictionary(uniqueKeysWithValues: StreamWinsPropertyTests.lists.map { ($0, session.store.peek(at: $0)) })
            let lifetimes = session.localValues.all.map { ($0.id, $0.positions.map(\.array)) }
            let old = seed
            switch random.int(0..<5) {
            case 0:
                var items = seed.value(at: "/todos")?.arrayValue ?? []
                if random.chance(50) { items.insert(newItem(), at: random.int(0..<(items.count + 1))) } else { items.shuffle(using: &random) }
                seed = seed.setting(.array(items), at: "/todos")
            case 1:
                let groups = seed.value(at: "/groups")?.arrayValue ?? []
                if let index = groups.indices.randomElement(using: &random) {
                    var rows = groups[index]["rows"]?.arrayValue ?? []
                    rows.append(newItem())
                    seed = seed.setting(.array(rows), at: "/groups/\(index)/rows")
                }
            case 2:
                var groups = seed.value(at: "/groups")?.arrayValue ?? []
                if random.chance(50) { groups.append(newGroup()) } else { groups.shuffle(using: &random) }
                seed = seed.setting(.array(groups), at: "/groups")
            case 3:
                seed = seed.setting(.string("streamed\(step)"), at: "/form/heading")
            default:
                break
            }
            session.spec = StreamWinsPropertyTests.spec(seed)
            for list in StreamWinsPropertyTests.lists {
                let live = session.store.peek(at: list)
                if old.value(at: list) == seed.value(at: list) {
                    if live != before[list] ?? nil { violations.append("step \(step): \(list) changed though its seed did not") }
                } else {
                    streamedAt[list] = step
                    if live != seed.value(at: list) { violations.append("step \(step): \(list) is not the streamed list") }
                    for (id, arrays) in lifetimes where arrays.contains(where: { $0 == list || $0.hasPrefix(list + "/") })
                        && session.localValues.live(id) != nil {
                        violations.append("step \(step): lifetime \(id) in \(list) outlived the stream")
                    }
                }
            }
        }

        /// (c): no tag of a handle made before its list was last streamed over is in the state or
        /// in a draft.
        private func check() {
            func stale(_ value: JSONValue?) -> String? {
                guard let tag = value?.stringValue, let origin = tags[tag], let streamed = streamedAt[origin.list],
                      origin.made <= streamed else { return nil }
                return tag
            }
            for list in StreamWinsPropertyTests.lists {
                visit(session.store.peek(at: list)) { item in
                    if let tag = stale(item["title"]) { violations.append("step \(step): stale \(tag) landed in \(list)") }
                }
            }
            for lifetime in session.localValues.all {
                if let tag = stale(lifetime.value("value")) { violations.append("step \(step): stale draft \(tag) at \(lifetime.path)") }
            }
        }

        private func visit(_ value: JSONValue?, _ body: (JSONValue) -> Void) {
            switch value {
            case .array(let items)?: for item in items { visit(item, body) }
            case .object(let members)?:
                body(.object(members))
                for member in members.values { visit(member, body) }
            default: break
            }
        }
    }

    @Test(arguments: 0..<24)
    func listsAreLiveOrStreamedNeverMerged(_ seed: Int) async {
        let harness = Harness(seed: UInt64(seed) &* 0x9E37_79B9 &+ 5)
        await harness.run(steps: 150)
        if harness.pending != nil { harness.session.resolveConfirmation(false) }
        #expect(harness.violations.isEmpty, "seed \(seed): \(harness.violations.prefix(5))")
    }
}
