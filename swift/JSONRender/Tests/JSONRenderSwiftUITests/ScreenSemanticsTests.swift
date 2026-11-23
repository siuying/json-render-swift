import Foundation
import Testing
@testable import JSONRenderSwiftUI

/// Screen semantics (``FormSession/hasScreenSemantics``): without them (plain forms) the
/// navigation names are ordinary host actions and `submit` validates every visible field, as at
/// `fdc07f2`.
@Suite("Screen semantics")
@MainActor
struct ScreenSemanticsTests {
    // MARK: A legacy `scope` param of a plain form's submit

    static func plainScopeSpec() -> Spec {
        Spec(json: [
            "root": "screen",
            "elements": [
                "screen": ["type": "VStack", "children": ["outside", "form"]],
                "outside": ["type": "TextField", "props": ["label": "Outside", "value": ["$bindState": "/form/outside"], "checks": [["type": "required", "message": "Outside required"]]]],
                "form": ["type": "Form", "props": ["title": "Inner"], "children": ["inside", "submit"]],
                "inside": ["type": "TextField", "props": ["label": "Inside", "value": ["$bindState": "/form/inside"], "checks": [["type": "required", "message": "Inside required"]]]],
                "submit": ["type": "Button", "props": ["label": "Submit"], "on": ["press": ["action": "submit", "params": ["data": ["$state": "/form"], "scope": "form"]]]],
            ],
            "state": ["form": ["outside": "", "inside": "in"]],
        ])
    }

    /// A plain form's `submit` with a `scope` param (an ordinary param to a forms host) validates
    /// every visible field, and the handler gets the param unchanged.
    @Test func aPlainFormSubmitIgnoresScopeAndValidatesEveryField() async {
        let session = FormSession(spec: Self.plainScopeSpec())
        var received: [[String: JSONValue]] = []
        session.actions.register("submit") { params, _ in received.append(params) }
        await session.emit("press", from: "submit")
        #expect(received.isEmpty, "the empty required field beside the Form blocks the submit")
        #expect(session.validation.field("/form/outside").errors == ["Outside required"])
        session.store.set("out", at: "/form/outside")
        await session.emit("press", from: "submit")
        #expect(received == [["data": ["outside": "out", "inside": "in"], "scope": "form"]])
    }

    // MARK: Plain-form host actions named like navigation built-ins

    /// A forms host's actions named `push`, `pop`, `popToRoot`, `selectTab`, `present` and
    /// `dismiss` get the caller's params exactly, a spec's `$target` included.
    @Test func plainFormHostActionsNamedLikeNavigationGetTheirParamsUnchanged() async {
        let names = ["push", "pop", "popToRoot", "selectTab", "present", "dismiss"]
        var bindings: [JSONValue] = []
        for name in names {
            bindings.append(["action": .string(name), "params": ["route": "detail", "stack": "main", "$target": "spec", "n": 1]])
        }
        let session = FormSession(spec: Spec(json: [
            "root": "form",
            "elements": [
                "form": ["type": "Form", "children": ["go"]],
                "go": ["type": "Button", "props": ["label": "Go"], "on": ["press": .array(bindings)]],
            ],
        ]))
        var received: [String] = []
        for name in names {
            session.actions.register(name) { params, _ in received.append("\(name) \(PlainFormProbes.canon(.object(params)))") }
        }
        await session.emit("press", from: "go")
        #expect(received == names.map { #"\#($0) {$target:"spec",n:1,route:"detail",stack:"main"}"# })
    }

}
