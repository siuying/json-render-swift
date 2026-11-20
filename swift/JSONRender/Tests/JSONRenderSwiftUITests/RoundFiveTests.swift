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
