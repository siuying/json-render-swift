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
