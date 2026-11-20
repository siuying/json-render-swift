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
