import Foundation
import Testing
@testable import JSONRenderSwiftUI

/// Fixes from the fifth review of the identity and streaming rules: plain forms behave as they
/// did before repeats existed, the session reconciles identity before any host observer runs, and
/// retired chains act no more.
@Suite("Round five review fixes")
@MainActor
struct RoundFiveTests {
    private static let requiredIfSpec: JSONValue = [
        "root": "form",
        "elements": [
            "form": ["type": "Form", "children": ["name"]],
            "name": ["type": "TextField", "props": [
                "label": "Name", "value": ["$bindState": "/form/name"],
                "checks": [["type": "requiredIf", "args": ["field": ["$state": "/form/needsName"]], "message": "Required"]],
            ]],
        ],
        "state": ["form": ["name": "", "needsName": false]],
    ]

    // MARK: A1

    /// A separately decoded spec with the same document is the same spec: assigning it changes
    /// nothing, so a result a scoped reset left pending stays pending (as it always has).
    @Test func reassigningAnEqualSpecChangesNothing() throws {
        let session = FormSession(spec: Spec(json: Self.requiredIfSpec))
        #expect(session.validateAll())
        session.store.set(true, at: "/form/needsName")
        #expect(session.validation.field("/form/name").errors == ["Required"])
        session.resetForm(statePath: "/form/needsName")
        #expect(session.validation.field("/form/name").errors == ["Required"])

        let text = String(decoding: try JSONEncoder().encode(Self.requiredIfSpec), as: UTF8.self)
        session.spec = try Spec(jsonString: text)
        session.spec = Spec(json: Self.requiredIfSpec)
        #expect(session.validation.field("/form/name").errors == ["Required"])
        #expect(session.store.peek(at: "/form/needsName") == false)
    }

    /// Equal documents are recognised by digest first; documents that differ anywhere are not
    /// equal, however they hash.
    @Test func specsCompareByContent() {
        let a = Spec(json: Self.requiredIfSpec)
        let b = Spec(json: Self.requiredIfSpec)
        let c = Spec(json: Self.requiredIfSpec.setting("x", at: "/state/form/name"))
        #expect(a == b && !a.isIdentical(to: b))
        #expect(a != c)
    }
}

extension RoundFiveTests {
    // MARK: A2

    /// A plain field kept from ``FormSession/visibleFields`` across a new root still validates and
    /// marks its pointer (its view's own callbacks are guarded by the view's lifetime instead).
    @Test func aRetainedPlainFieldWorksAfterANewRoot() throws {
        func spec(root: String) -> Spec {
            let name: JSONValue = ["type": "TextField", "props": [
                "label": "Name", "value": ["$bindState": "/name"], "validateOn": "blur",
                "checks": [["type": "required", "message": "Required"]],
            ]]
            return Spec(json: [
                "root": .string(root),
                "elements": .object([root: ["type": "Form", "children": ["name"]], "name": name]),
                "state": ["name": ""],
            ])
        }
        let session = FormSession(spec: spec(root: "first"))
        let field = try #require(session.visibleFields.first)
        session.spec = spec(root: "second")
        #expect(!session.validate(field).valid)
        #expect(session.validation.field("/name").errors == ["Required"])
        session.resetForm()
        session.fieldDidBlur(field)
        #expect(session.validation.field("/name").touched)
        #expect(session.validation.field("/name").errors == ["Required"])
    }

    /// A repeated field stays fail-closed: once its row is gone it validates nothing.
    @Test func aRetainedRepeatedFieldStaysDeadAfterItsRowGoes() throws {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "repeat": ["statePath": "/rows", "key": "id"], "children": ["v"]],
            "v": ["type": "TextField", "props": [
                "label": "V", "value": ["$bindItem": "v"], "checks": [["type": "required", "message": "Required"]],
            ]],
        ], state: ["rows": [["id": "a", "v": ""]]]))
        let field = try #require(session.visibleFields.first)
        session.store.set([], at: "/rows")
        #expect(session.validate(field).valid)
        session.fieldDidBlur(field)
        #expect(session.validation.keysWithState.isEmpty)
    }
}

extension RoundFiveTests {
    // MARK: A3

    private static func rowPath(_ id: String, _ key: String) -> InstancePath {
        InstancePath(scope: .main, steps: [.init(key: "root"), .init(key: "list"), .init(key: key, item: .key(id, occurrence: 0))])
    }

    /// The context a row's view renders with (its lifetime captured now).
    static func rowContext(_ session: FormSession, _ id: String, _ key: String) throws -> ComponentContext {
        let plan = session.renderPlan
        let path = rowPath(id, key)
        let instance = try #require(plan.instance(at: path))
        let element = try #require(session.spec?.elements[key])
        let scope = try #require(plan.instances[instance].scope)
        return ComponentContext(
            key: key, element: element, props: Props([:]), session: session,
            bindings: Expressions.bindings(in: element.props, scope: scope.repeatScope(in: session.store)), path: path,
            itemScope: scope
        )
    }

    /// A host observer writing through a row's retained `$bindItem` binding when the rows are
    /// reordered edits that row, wherever the observers run: the session has re-planned before any
    /// of them. (Observer order once depended on a dictionary, so this checks many sessions.)
    @Test func anObserverWritingThroughARetainedBindingEditsItsOwnRow() throws {
        for _ in 0..<64 {
            let session = FormSession(spec: RepeatSpecs.todos([RepeatSpecs.item("a", "A"), RepeatSpecs.item("b", "B")]))
            let binding = try Self.rowContext(session, "a", "title").binding("value")
            var wrote = false
            session.store.addObserver { change in
                guard !wrote, change.pointers == ["/todos"] else { return }
                wrote = true
                binding.wrappedValue = "edited"
            }
            session.store.set([RepeatSpecs.item("b", "B"), RepeatSpecs.item("a", "A")], at: "/todos")
            #expect(session.store.peek(at: "/todos") == [RepeatSpecs.item("b", "B"), RepeatSpecs.item("a", "edited")])
        }
    }

    /// A chain whose own step only sets a flag, while a host observer reacting to that flag removes
    /// the chain's row: the removal is not the chain's own step, so the chain halts.
    @Test func aRemovalByAnObserverDuringAChainStepHaltsTheChain() async throws {
        let press: JSONValue = [["action": "setState", "params": ["statePath": "/flag", "value": true]], ["action": "save"]]
        let session = FormSession(spec: RepeatSpecs.todos(
            [RepeatSpecs.item("a", "A"), RepeatSpecs.item("b", "B")],
            rowChildren: ["button": ["type": "Button", "props": ["label": "Go"], "on": ["press": press]]],
            extraState: ["flag": false]
        ))
        var saves = 0
        session.actions.register("save") { _, _ in saves += 1 }
        session.store.addObserver { change in
            guard change.pointers == ["/flag"] else { return }
            session.store.set([RepeatSpecs.item("b", "B")], at: "/todos")
        }
        try Self.rowContext(session, "a", "button").emit("press")
        #expect(await eventually { session.store.peek(at: "/flag") == true })
        for _ in 0..<30 { await Task.yield() }
        #expect(saves == 0, "the host retired the row, not the chain")
    }

    /// The chain's own removal still lets later steps run (the self-removal exception).
    @Test func aChainsOwnRemovalStillRunsLaterSteps() async throws {
        let press: JSONValue = [["action": "removeState", "params": ["statePath": "/todos", "index": ["$index": true]]], ["action": "save"]]
        let session = FormSession(spec: RepeatSpecs.todos(
            [RepeatSpecs.item("a", "A"), RepeatSpecs.item("b", "B")],
            rowChildren: ["button": ["type": "Button", "props": ["label": "Go"], "on": ["press": press]]]
        ))
        var saves = 0
        session.actions.register("save") { _, _ in saves += 1 }
        session.store.addObserver { _ in }
        try Self.rowContext(session, "a", "button").emit("press")
        #expect(await eventually { saves == 1 })
        #expect(session.store.peek(at: "/todos") == [RepeatSpecs.item("b", "B")])
    }
}

extension RoundFiveTests {
    // MARK: A4

    /// 64,000 sibling lists, half changed by the stream, half edited locally: the list rule visits
    /// each declaration a bounded number of times.
    @Test func manySiblingListsMergeInLinearSteps() {
        let count = 64_000
        var old: [String: JSONValue] = [:], new: [String: JSONValue] = [:], live: [String: JSONValue] = [:]
        for index in 0..<count {
            let key = "l\(index)"
            old[key] = [1]
            new[key] = index % 2 == 0 ? [2] : [1]
            live[key] = index % 2 == 0 ? [1] : [1, 3]
        }
        let declarations = RepeatDeclarations(arrays: (0..<count).map { "/l\($0)" })
        var result: StateMerge.Result?
        let elapsed = ContinuousClock().measure {
            result = StateMerge.merge(current: .object(live), oldSeed: .object(old), newSeed: .object(new), declarations: declarations)
        }
        guard let result else { return }
        #expect(result.steps <= 3 * count, "steps \(result.steps)")
        #expect(result.streamed.count == count / 2)
        #expect(result.state.value(at: "/l0") == [2] && result.state.value(at: "/l1") == [1, 3])
        #expect(elapsed < .seconds(5), "\(elapsed)")
    }

    /// A list declared under the longest pointer the declarations accept: a status-only update
    /// walks it once.
    @Test func aDeepListMergesInLinearSteps() {
        let tokens = (0..<RepeatDeclarations.maxPointerTokens).map { "t\($0)" }
        let pointer = JSONPointer.pointer(tokens)
        let old = JSONValue.object(["status": "a"]).setting([1], at: pointer)
        let new = old.setting("b", at: "/status")
        let live = old.setting([1, 2], at: pointer)
        let result = StateMerge.merge(current: live, oldSeed: old, newSeed: new, declarations: RepeatDeclarations(arrays: [pointer]))
        #expect(result.steps <= 3 * tokens.count, "steps \(result.steps)")
        #expect(result.streamed.isEmpty)
        #expect(result.state == live.setting("b", at: "/status"))
    }

    /// Many lists under one long shared prefix: the prefix is walked once, not once per list.
    @Test func listsUnderALongPrefixShareItsWalk() {
        let prefix = JSONPointer.pointer((0..<60).map { "p\($0)" })
        let count = 20_000
        var old: JSONValue = [:], new: JSONValue = [:]
        var lists: [String] = []
        var members: [String: JSONValue] = [:]
        for index in 0..<count { members["l\(index)"] = [1] }
        old = old.setting(.object(members), at: prefix)
        members["l0"] = [2]
        new = new.setting(.object(members), at: prefix)
        for index in 0..<count { lists.append(prefix + "/l\(index)") }
        let result = StateMerge.merge(current: old, oldSeed: old, newSeed: new, declarations: RepeatDeclarations(arrays: lists))
        #expect(result.steps <= 3 * (count + 60), "steps \(result.steps)")
        #expect(result.streamed == [prefix + "/l0"])
    }

    /// A `statePath` longer than ``RepeatDeclarations/maxPointerTokens`` is not worked out: the
    /// declarations fall back to streaming every array (fail closed), and the session stays fast.
    @Test func anOverlongRepeatPointerFallsBackToStreamingEveryArray() {
        let pointer = JSONPointer.pointer((0..<4_000).map { "t\($0)" })
        func spec(status: String) -> Spec {
            screenSpec([
                "root": ["type": "VStack", "children": ["list"]],
                "list": ["type": "VStack", "repeat": ["statePath": .string(pointer)], "children": ["row"]],
                "row": ["type": "Text", "props": ["content": "row"]],
            ], state: ["status": .string(status), "other": [1]])
        }
        let session = FormSession(spec: spec(status: "a"))
        #expect(!session.repeatDeclarations.isComplete)
        session.store.set([1, 2], at: "/other")
        let elapsed = ContinuousClock().measure { session.spec = spec(status: "b") }
        #expect(session.store.peek(at: "/status") == "b")
        #expect(session.store.peek(at: "/other") == [1], "every array is streamed over")
        #expect(elapsed < .seconds(5), "\(elapsed)")
    }
}

extension RoundFiveTests {
    // MARK: A5

    /// A repeat over `/panel`, an object in every input, doesn't make `/panel` a list: the list
    /// inside it decides, and edits elsewhere in `/panel` are kept.
    @Test func aDeclarationOverAnObjectLeavesTheListsInsideItToThemselves() {
        let old: JSONValue = ["panel": ["title": "T", "status": "draft", "rows": [["id": "a"]]]]
        let new = old.setting("sent", at: "/panel/status")
        let live = old.setting("Mine", at: "/panel/title").setting([["id": "a"], ["id": "b"]], at: "/panel/rows")
        let result = StateMerge.merge(
            current: live, oldSeed: old, newSeed: new, declarations: RepeatDeclarations(arrays: ["/panel", "/panel/rows"])
        )
        #expect(result.state == live.setting("sent", at: "/panel/status"))
        #expect(result.streamed.isEmpty)

        let changedRows = new.setting([["id": "c"]], at: "/panel/rows")
        let streamed = StateMerge.merge(
            current: live, oldSeed: old, newSeed: changedRows, declarations: RepeatDeclarations(arrays: ["/panel", "/panel/rows"])
        )
        #expect(streamed.streamed == ["/panel/rows"])
        #expect(streamed.state == live.setting("sent", at: "/panel/status").setting([["id": "c"]], at: "/panel/rows"))
    }

    /// The same through a session: the spec repeats over `/panel` (rendering nothing) and over
    /// `/panel/rows`.
    @Test func aSessionKeepsEditsInAnObjectARepeatPointsAt() {
        func spec(status: String) -> Spec {
            screenSpec([
                "root": ["type": "VStack", "children": ["panel", "rows", "title"]],
                "panel": ["type": "VStack", "repeat": ["statePath": "/panel"], "children": ["cell"]],
                "rows": ["type": "VStack", "repeat": ["statePath": "/panel/rows", "key": "id"], "children": ["cell"]],
                "cell": ["type": "Text", "props": ["content": "cell"]],
                "title": ["type": "TextField", "props": ["label": "Title", "value": ["$bindState": "/panel/title"]]],
            ], state: ["panel": ["title": "T", "status": .string(status), "rows": [["id": "a"]]]])
        }
        let session = FormSession(spec: spec(status: "draft"))
        session.store.set("Mine", at: "/panel/title")
        session.spec = spec(status: "sent")
        #expect(session.store.peek(at: "/panel") == ["title": "Mine", "status": "sent", "rows": [["id": "a"]]])
    }
}

extension RoundFiveTests {
    // MARK: A6

    final class Gate {
        var continuation: CheckedContinuation<Void, Never>?
        func open() { continuation?.resume(); continuation = nil }
    }

    /// Row `a`'s chain waits in a host action while `a` is removed and row `b`'s chain asks for a
    /// confirmation. `a`'s next binding would ask too: it asks nothing, and `b`'s request stays.
    @Test func aRetiredChainPresentsNoConfirmation() async throws {
        let ask: JSONValue = ["action": "setState", "params": ["statePath": "/done", "value": true], "confirm": ["title": "Sure?", "message": ""]]
        let aPress: JSONValue = [["action": "wait"], ask]
        let bPress: JSONValue = [["action": "setState", "params": ["statePath": "/b", "value": true], "confirm": ["title": "B?", "message": ""]]]
        let session = FormSession(spec: RepeatSpecs.todos(
            [RepeatSpecs.item("a", "A"), RepeatSpecs.item("b", "B")],
            rowChildren: [
                "goA": ["type": "Button", "props": ["label": "A"], "on": ["press": aPress]],
                "goB": ["type": "Button", "props": ["label": "B"], "on": ["press": bPress]],
            ]
        ))
        let gate = Gate()
        session.actions.register("wait") { _, _ in await withCheckedContinuation { gate.continuation = $0 } }
        try Self.rowContext(session, "a", "goA").emit("press")
        #expect(await eventually { gate.continuation != nil })
        try Self.rowContext(session, "b", "goB").emit("press")
        #expect(await eventually { session.confirmation?.title == "B?" })
        session.store.set([RepeatSpecs.item("b", "B")], at: "/todos")
        gate.open()
        for _ in 0..<50 { await Task.yield() }
        #expect(session.confirmation?.title == "B?", "b's confirmation is still pending")
        session.resolveConfirmation(true)
        #expect(await eventually { session.store.peek(at: "/b") == true })
        #expect(session.store.peek(at: "/done") == nil)
    }
}

extension RoundFiveTests {
    // MARK: A7

    /// After removing its own row, a chain's `setState` to a computed destination that resolves
    /// to the row's former slot (now another row's) halts; a literal destination still runs.
    @Test func aSelfRetiredChainWritesOnlyToLiteralDestinations() async throws {
        let computed: JSONValue = [
            ["action": "removeState", "params": ["statePath": "/todos", "index": ["$index": true]]],
            ["action": "setState", "params": ["statePath": ["$state": "/selectedField"], "value": "overwritten"]],
            ["action": "save"],
        ]
        let literal: JSONValue = [
            ["action": "removeState", "params": ["statePath": "/todos", "index": ["$index": true]]],
            ["action": "setState", "params": ["statePath": "/last", "value": ["title": ["$item": "title"]]]],
        ]
        let session = FormSession(spec: RepeatSpecs.todos(
            [RepeatSpecs.item("a", "A"), RepeatSpecs.item("b", "B")],
            rowChildren: [
                "computed": ["type": "Button", "props": ["label": "C"], "on": ["press": computed]],
                "literal": ["type": "Button", "props": ["label": "L"], "on": ["press": literal]],
            ],
            extraState: ["selectedField": "/todos/0/title"]
        ))
        var saves = 0
        session.actions.register("save") { _, _ in saves += 1 }
        try Self.rowContext(session, "a", "computed").emit("press")
        #expect(await eventually { session.store.peek(at: "/todos")?.arrayValue?.count == 1 })
        for _ in 0..<30 { await Task.yield() }
        #expect(session.store.peek(at: "/todos") == [RepeatSpecs.item("b", "B")], "b is not overwritten")
        #expect(saves == 0)

        try Self.rowContext(session, "b", "literal").emit("press")
        #expect(await eventually { session.store.peek(at: "/last") == ["title": "B"] })
    }
}

extension RoundFiveTests {
    // MARK: A8

    private static let removeOwnRow: JSONValue = ["action": "removeState", "params": ["statePath": "/todos", "index": ["$index": true]]]
    private static let saveTitle: JSONValue = ["action": "save", "params": ["title": ["text": ["$item": "title"]]]]

    /// A repeated watcher running `[removeState, save]` removes its own row and still saves it.
    @Test func aRepeatedWatcherThatRemovesItsOwnRowGoesOn() async {
        let session = FormSession(spec: RepeatSpecs.todos(
            [RepeatSpecs.item("a", "A")],
            rowChildren: ["w": ["type": "Text", "props": ["content": "w"], "watch": ["/trigger": [Self.removeOwnRow, Self.saveTitle]]]],
            extraState: ["trigger": 0]
        ))
        var saved: [JSONValue] = []
        session.actions.register("save") { params, _ in saved.append(params["title"] ?? .null) }
        session.store.set(1, at: "/trigger")
        #expect(await eventually { saved.count == 1 })
        #expect(saved == [["text": "A"]])
        #expect(session.store.peek(at: "/todos") == [])
    }

    /// The same watcher whose row something else removes while it waits stops.
    @Test func aRepeatedWatcherWhoseRowIsRemovedElsewhereStops() async {
        let gate = Gate()
        let session = FormSession(spec: RepeatSpecs.todos(
            [RepeatSpecs.item("a", "A")],
            rowChildren: ["w": ["type": "Text", "props": ["content": "w"], "watch": ["/trigger": [["action": "wait"], Self.saveTitle]]]],
            extraState: ["trigger": 0]
        ))
        var saves = 0
        session.actions.register("wait") { _, _ in await withCheckedContinuation { gate.continuation = $0 } }
        session.actions.register("save") { _, _ in saves += 1 }
        session.store.set(1, at: "/trigger")
        #expect(await eventually { gate.continuation != nil })
        session.store.set([], at: "/todos")
        gate.open()
        for _ in 0..<50 { await Task.yield() }
        #expect(saves == 0)
    }

    /// A container chain (`endReached` of a row's own collection) whose own step removes the row
    /// goes on too.
    @Test func aContainerChainThatRemovesItsOwnRowGoesOn() async throws {
        let session = FormSession(spec: RepeatSpecs.todos(
            [RepeatSpecs.item("a", "A")],
            rowChildren: ["inner": ["type": "LazyVStack", "on": ["endReached": [Self.removeOwnRow, Self.saveTitle]]]]
        ))
        var saved: [JSONValue] = []
        session.actions.register("save") { params, _ in saved.append(params["title"] ?? .null) }
        let container = session.lifetime(at: Self.rowPath("a", "inner"))
        #expect(container.isLive)
        session.runContainerEvent("endReached", key: "inner", container: container)
        #expect(await eventually { saved.count == 1 })
        #expect(saved == [["text": "A"]])
    }
}
