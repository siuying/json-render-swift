import Foundation
import JSONRenderSwiftUI

/// Scripted plain-form scenarios using only public API, so the same code runs against any build.
/// Each returns a trace of observable values; the compatibility tests compare it with a trace
/// recorded from the build before repeats existed (`fdc07f2`).
@MainActor
enum PlainFormProbes {
    static func canon(_ value: JSONValue?) -> String {
        guard let value else { return "undefined" }
        switch value {
        case .null: return "null"
        case .bool(let b): return b ? "true" : "false"
        case .number(let n): return n == n.rounded() && abs(n) < 1e15 ? String(Int(n)) : String(n)
        case .string(let s): return "\"\(s)\""
        case .array(let items): return "[" + items.map { canon($0) }.joined(separator: ",") + "]"
        case .object(let members): return "{" + members.keys.sorted().map { "\($0):\(canon(members[$0]))" }.joined(separator: ",") + "}"
        }
    }

    static func settle(_ condition: () -> Bool = { false }) async {
        for _ in 0..<200 {
            if condition() { return }
            await Task.yield()
        }
    }

    static let pointers = ["/form/name", "/form/email", "/form/age", "/form/nick", "/form/phone"]

    static func field(_ pointer: String, checks: [JSONValue], validateOn: String? = nil, visible: JSONValue? = nil) -> JSONValue {
        var props: [String: JSONValue] = ["label": .string(pointer), "value": ["$bindState": .string(pointer)], "checks": .array(checks)]
        if let validateOn { props["validateOn"] = .string(validateOn) }
        var element: [String: JSONValue] = ["type": "TextField", "props": .object(props)]
        if let visible { element["visible"] = visible }
        return .object(element)
    }

    static func document(root: String = "form", state: JSONValue) -> JSONValue {
        let elements: [String: JSONValue] = [
            root: ["type": "Form", "props": ["title": "Probe"], "children": ["name", "email", "age", "nick", "needs", "phone", "echo", "submit", "confirm"]],
            "name": field("/form/name", checks: [["type": "required", "message": "Name required"]], validateOn: "change"),
            "email": field("/form/email", checks: [["type": "email", "message": "Bad email"]], validateOn: "blur"),
            "age": field("/form/age", checks: [["type": "numeric", "message": "Age numeric"]]),
            "nick": field("/form/nick", checks: [["type": "required", "message": "Nick required"]], visible: ["$state": "/form/showNick"]),
            "needs": ["type": "Toggle", "props": ["label": "Phone?", "isOn": ["$bindState": "/form/needsPhone"]]],
            "phone": field("/form/phone", checks: [["type": "requiredIf", "args": ["field": ["$state": "/form/needsPhone"]], "message": "Phone required"]]),
            "echo": ["type": "Text", "props": ["content": "echo"], "watch": [
                "/form/name": [["action": "setState", "params": ["statePath": "/log/name", "value": ["$state": "/form/name"]]], ["action": "note"]],
            ]],
            "submit": ["type": "Button", "props": ["label": "Submit"], "on": ["press": [
                "action": "submit", "params": ["data": ["$state": "/form"]],
                "onSuccess": ["set": ["/status": "sent"]], "onError": ["set": ["/status": "$error.message"]],
            ]]],
            "confirm": ["type": "Button", "props": ["label": "Confirm"], "on": ["press": [
                ["action": "setState", "params": ["statePath": "/confirmed", "value": ["$state": "/form/name"]],
                 "confirm": ["title": "Sure?", "message": "Really ${/form/name}"]],
                ["action": "note"],
            ]]],
        ]
        return ["root": .string(root), "elements": .object(elements), "state": state]
    }

    static let seed: JSONValue = ["form": ["name": "", "email": "", "age": "", "nick": "", "showNick": true, "needsPhone": false, "phone": ""]]

    static func errors(_ session: FormSession) -> String {
        pointers.map { "\($0)=\(session.validation.field($0).errors)|t=\(session.validation.field($0).touched)|v=\(session.validation.field($0).validated)" }
            .joined(separator: " ")
    }

    /// Change, blur, submit, scoped reset, hidden fields, same-root streaming with local edits, an
    /// equal spec decoded again.
    static func validationTrace() async throws -> [String] {
        var trace: [String] = []
        let session = FormSession(spec: Spec(json: document(state: seed)))
        var submitted: [String] = []
        session.actions.register("submit") { params, _ in
            submitted.append(canon(params["data"]))
            if params["data"]?["age"] == "13" { throw NSError(domain: "probe", code: 1, userInfo: [NSLocalizedDescriptionKey: "too young"]) }
        }
        session.actions.register("note") { _, _ in }
        func log(_ label: String) {
            trace.append("\(label): \(errors(session)) state=\(canon(session.store.peek(at: ""))) fields=\(session.visibleFields.map(\.key))")
        }
        log("initial")
        session.store.set("a", at: "/form/name")
        log("name a")
        session.store.set("", at: "/form/name")
        log("name cleared")
        session.store.set("bad", at: "/form/email")
        log("email typed")
        if let email = session.visibleFields.first(where: { $0.key == "email" }) { session.fieldDidBlur(email) }
        log("email blurred")
        await session.emit("press", from: "submit")
        log("submit invalid")
        trace.append("submitted \(submitted)")
        session.store.update([("/form/name", "Ann"), ("/form/email", "ann@example.com"), ("/form/age", "x"), ("/form/nick", "n")])
        log("fixed some")
        session.store.set("13", at: "/form/age")
        log("age 13")
        await session.emit("press", from: "submit")
        log("submit throws")
        session.store.set("30", at: "/form/age")
        await session.emit("press", from: "submit")
        log("submit ok")
        trace.append("submitted \(submitted)")
        session.store.set(true, at: "/form/needsPhone")
        log("needs phone")
        session.resetForm(statePath: "/form/needsPhone")
        log("scoped reset")
        // The same document built again, while the reset left a result pending.
        session.spec = Spec(json: document(state: seed))
        log("equal spec after scoped reset")
        session.store.set(false, at: "/form/showNick")
        session.store.set("", at: "/form/nick")
        log("nick hidden")
        trace.append("validateAll \(session.validateAll())")
        log("after validateAll")
        // Same root, new seed, with local edits.
        var streamed = seed
        streamed = streamed.setting("seeded", at: "/form/phone").setting("Zed", at: "/form/name").setting(1, at: "/extra")
        session.spec = Spec(json: document(state: streamed))
        log("streamed")
        // The same document decoded again.
        let text = String(decoding: try JSONEncoder().encode(document(state: streamed)), as: UTF8.self)
        session.spec = try Spec(jsonString: text)
        log("equal spec")
        session.resetForm()
        log("full reset")
        return trace
    }

    /// A `Form` beside other fields in one screen: a submit inside the `Form` validates every
    /// visible field of the spec, the ones beside the `Form` included (a `Form` is no validation
    /// boundary), from a button and from the host.
    static func formBesideFieldsTrace() async throws -> [String] {
        var trace: [String] = []
        let elements: [String: JSONValue] = [
            "screen": ["type": "VStack", "children": ["outside", "form"]],
            "outside": field("/form/outside", checks: [["type": "required", "message": "Outside required"]]),
            "form": ["type": "Form", "props": ["title": "Inner"], "children": ["inside", "submit"]],
            "inside": field("/form/inside", checks: [["type": "required", "message": "Inside required"]]),
            "submit": ["type": "Button", "props": ["label": "Submit"], "on": ["press": [
                "action": "submit", "params": ["data": ["$state": "/form"]], "onSuccess": ["set": ["/status": "sent"]],
            ]]],
        ]
        let session = FormSession(spec: Spec(json: ["root": "screen", "elements": .object(elements), "state": ["form": ["outside": "", "inside": ""]]]))
        var submitted: [String] = []
        session.actions.register("submit") { params, _ in submitted.append(canon(params["data"])) }
        func log(_ label: String) {
            let errors = ["/form/outside", "/form/inside"].map {
                "\($0)=\(session.validation.field($0).errors)|t=\(session.validation.field($0).touched)|v=\(session.validation.field($0).validated)"
            }.joined(separator: " ")
            trace.append("\(label): \(errors) state=\(canon(session.store.peek(at: ""))) submitted=\(submitted)")
        }
        await session.emit("press", from: "submit")
        log("both empty")
        session.store.set("in", at: "/form/inside")
        await session.emit("press", from: "submit")
        log("inside filled")
        await session.perform("submit", params: ["data": ["$state": "/form"]])
        log("host submit")
        session.store.set("out", at: "/form/outside")
        await session.emit("press", from: "submit")
        log("both filled")
        return trace
    }

    /// A plain form whose host passes `scope` to `submit` as an ordinary param: every visible field
    /// is validated, the field beside the named `Form` included, and the handler gets the params
    /// unchanged, from a button and from the host.
    static func legacySubmitScopeTrace() async throws -> [String] {
        var trace: [String] = []
        let elements: [String: JSONValue] = [
            "screen": ["type": "VStack", "children": ["outside", "form", "hidden"]],
            "outside": field("/form/outside", checks: [["type": "required", "message": "Outside required"]]),
            "form": ["type": "Form", "props": ["title": "Inner"], "children": ["inside", "submit"]],
            "inside": field("/form/inside", checks: [["type": "required", "message": "Inside required"]]),
            "hidden": field("/form/hidden", checks: [["type": "required", "message": "Hidden required"]], visible: false),
            "submit": ["type": "Button", "props": ["label": "Submit"], "on": ["press": [
                "action": "submit", "params": ["data": ["$state": "/form"], "scope": "form", "$target": "spec"],
                "onSuccess": ["set": ["/status": "sent"]], "onError": ["set": ["/status": "$error.message"]],
            ]]],
        ]
        let session = FormSession(spec: Spec(json: ["root": "screen", "elements": .object(elements), "state": ["form": ["outside": "", "inside": "", "hidden": ""]]]))
        var received: [String] = []
        session.actions.register("submit") { params, _ in received.append(canon(.object(params))) }
        func log(_ label: String) {
            let errors = ["/form/outside", "/form/inside", "/form/hidden"].map {
                "\($0)=\(session.validation.field($0).errors)|t=\(session.validation.field($0).touched)|v=\(session.validation.field($0).validated)"
            }.joined(separator: " ")
            trace.append("\(label): \(errors) state=\(canon(session.store.peek(at: ""))) received=\(received)")
        }
        await session.emit("press", from: "submit")
        log("both empty")
        session.store.set("in", at: "/form/inside")
        await session.emit("press", from: "submit")
        log("inside filled")
        await session.perform("submit", params: ["data": ["$state": "/form"], "scope": "inside"])
        log("host scoped submit")
        session.store.set("out", at: "/form/outside")
        await session.emit("press", from: "submit")
        log("both filled")
        await session.perform("submit", params: ["scope": "nowhere", "data": 1])
        log("host submit")
        return trace
    }

    /// A plain form's host actions named `push`, `pop`, `popToRoot`, `selectTab`, `present` and
    /// `dismiss`: handled ones get their params exactly (a spec's `$target` and target-like params
    /// included), unhandled ones are ignored and the chain goes on, a throwing one runs `onError`.
    static func navigationNamedHostActionsTrace() async throws -> [String] {
        var trace: [String] = []
        let elements: [String: JSONValue] = [
            "form": ["type": "Form", "props": ["title": "Host actions"], "children": ["name", "go", "bare"]],
            "name": field("/form/name", checks: [["type": "required", "message": "Name required"]]),
            "go": ["type": "Button", "props": ["label": "Go"], "on": ["press": [
                ["action": "push", "params": ["route": "detail", "stack": "main", "id": 7, "$target": "spec", "params": ["name": ["$state": "/form/name"]]]],
                ["action": "pop", "params": ["count": 2, "stack": ["$state": "/form/name"]]],
                ["action": "popToRoot"],
                ["action": "selectTab", "params": ["tab": "settings", "tabView": "tabs"]],
                ["action": "present", "params": ["sheet": "editor", "item": ["id": "x"]]],
                ["action": "dismiss", "params": ["sheet": "editor"], "onError": ["set": ["/error": "$error.message"]]],
                ["action": "setState", "params": ["statePath": "/after", "value": true]],
            ]]],
            "bare": ["type": "Button", "props": ["label": "Bare"], "on": ["press": [
                ["action": "pop"],
                ["action": "present", "params": ["sheet": "nowhere"]],
                ["action": "setState", "params": ["statePath": "/bare", "value": true]],
            ]]],
        ]
        let session = FormSession(spec: Spec(json: ["root": "form", "elements": .object(elements), "state": ["form": ["name": "Ann"]]]))
        var calls: [String] = []
        for name in ["push", "pop", "selectTab", "dismiss"] {
            session.actions.register(name) { params, _ in
                calls.append("\(name) \(canon(.object(params)))")
                if name == "dismiss" { throw NSError(domain: "probe", code: 1, userInfo: [NSLocalizedDescriptionKey: "vetoed"]) }
            }
        }
        func log(_ label: String) {
            trace.append("\(label): \(errors(session)) state=\(canon(session.store.peek(at: ""))) calls=\(calls) running=\(session.runningActions.sorted())")
        }
        await session.emit("press", from: "go")
        log("handled")
        calls = []
        session.actions.unregister("pop")
        await session.emit("press", from: "bare")
        log("unhandled")
        calls = []
        await session.perform("push", params: ["route": "x", "$target": "host"])
        await session.perform("present", params: ["sheet": "s"])
        log("host perform")
        trace.append("validateAll \(session.validateAll())")
        return trace
    }

    /// Custom components named like the screen catalog's `Tab` and `Sheet` in a plain form are
    /// ordinary elements: a `Tab` outside the render plan dispatches its events, and a `Sheet`
    /// (with an `isPresented` that is `false`) has its fields validated by pointer, its watchers
    /// fire and its buttons dispatch.
    static func navigationNamedElementsTrace() async throws -> [String] {
        var trace: [String] = []
        var note = field("/form/note", checks: [["type": "required", "message": "Note required"]], validateOn: "change").objectValue ?? [:]
        note["watch"] = ["/form/note": [["action": "setState", "params": ["statePath": "/log/note", "value": ["$state": "/form/note"]]]]]
        let elements: [String: JSONValue] = [
            "form": ["type": "Form", "props": ["title": "Custom"], "children": ["name", "sheet", "submit"]],
            "name": field("/form/name", checks: [["type": "required", "message": "Name required"]]),
            "sheet": ["type": "Sheet", "props": ["title": "Details", "isPresented": ["$bindState": "/open"]], "children": ["note", "save"],
                      "on": ["press": [["action": "sheetPressed", "params": ["open": ["$state": "/open"]]]]]],
            "note": .object(note),
            "save": ["type": "Button", "props": ["label": "Save"], "on": ["press": [
                ["action": "saved", "params": ["note": ["$state": "/form/note"]]],
                ["action": "setState", "params": ["statePath": "/savedFrom", "value": "sheet"]],
            ]]],
            "submit": ["type": "Button", "props": ["label": "Submit"], "on": ["press": ["action": "submit", "params": ["data": ["$state": "/form"]]]]],
            "tab": ["type": "Tab", "props": ["title": "Elsewhere", "value": "t"], "on": ["press": [
                ["action": "tabPressed", "params": ["name": ["$state": "/form/name"]]],
                ["action": "setState", "params": ["statePath": "/tabbed", "value": true]],
            ]]],
        ]
        let session = FormSession(spec: Spec(json: ["root": "form", "elements": .object(elements), "state": ["open": false, "form": ["name": "Ann", "note": ""]]]))
        var calls: [String] = []
        for name in ["tabPressed", "sheetPressed", "saved", "submit"] {
            session.actions.register(name) { params, _ in calls.append("\(name) \(canon(.object(params)))") }
        }
        func log(_ label: String) {
            let records = ["/form/name", "/form/note"].map {
                "\($0)=\(session.validation.field($0).errors)|t=\(session.validation.field($0).touched)|v=\(session.validation.field($0).validated)"
            }
            trace.append("\(label): \(records.joined(separator: " ")) state=\(canon(session.store.peek(at: ""))) fields=\(session.visibleFields.map(\.key)) calls=\(calls)")
        }
        log("initial")
        await session.emit("press", from: "tab")
        log("tab pressed")
        await session.emit("press", from: "save")
        log("save pressed")
        await session.emit("press", from: "sheet")
        log("sheet pressed")
        session.store.set("hi", at: "/form/note")
        await settle { session.store.peek(at: "/log/note") == "hi" }
        log("note typed")
        session.store.set("", at: "/form/note")
        await settle { session.store.peek(at: "/log/note") == "" }
        log("note cleared")
        await session.emit("press", from: "submit")
        log("submit")
        session.store.set("done", at: "/form/note")
        await settle { session.store.peek(at: "/log/note") == "done" }
        await session.emit("press", from: "submit")
        log("submit valid")
        trace.append("validateAll \(session.validateAll())")
        return trace
    }

    /// Watchers, confirmation with follow-ups, state observation, a field retained across a new root.
    static func actionTrace() async throws -> [String] {
        var trace: [String] = []
        let session = FormSession(spec: Spec(json: document(state: seed)))
        var notes = 0
        session.actions.register("note") { _, _ in notes += 1 }
        var observed: [String] = []
        session.store.addObserver { change in observed.append(change.pointers.joined(separator: ",")) }
        func log(_ label: String) {
            trace.append("\(label): \(errors(session)) state=\(canon(session.store.peek(at: ""))) notes=\(notes) observed=\(observed)")
        }
        session.store.set("Bo", at: "/form/name")
        await settle { notes >= 1 }
        log("watched")
        session.store.set("Bo", at: "/form/name")
        await settle()
        log("same value")
        let confirm = Task { await session.emit("press", from: "confirm") }
        await settle { session.confirmation != nil }
        trace.append("confirmation \(session.confirmation?.title ?? "-") / \(session.confirmation?.message ?? "-")")
        session.resolveConfirmation(true)
        await confirm.value
        await settle()
        log("confirmed")
        let cancelled = Task { await session.emit("press", from: "confirm") }
        await settle { session.confirmation != nil }
        session.store.set("Cy", at: "/form/name")
        session.resolveConfirmation(false)
        await cancelled.value
        await settle()
        log("cancelled")
        await session.perform("setState", params: ["statePath": "/form/age", "value": "42"])
        log("perform")
        let retained = session.visibleFields
        session.spec = Spec(json: document(root: "other", state: seed))
        log("new root")
        for field in retained where field.key == "name" || field.key == "age" {
            trace.append("retained \(field.key) valid=\(session.validate(field).valid)")
            session.fieldDidBlur(field)
        }
        log("retained used")
        session.store.set("x", at: "/form/age")
        log("after retained")
        return trace
    }

    /// A finite workflow of one watcher: its async host handler advances a counter one step per
    /// run, to 20 (each step's write is made while the watcher's chain runs).
    static func asyncWatcherTrace() async throws -> [String] {
        var trace: [String] = []
        let elements: [String: JSONValue] = [
            "form": ["type": "Form", "props": ["title": "Steps"], "children": ["counter", "w"]],
            "counter": ["type": "LabeledContent", "props": ["label": "Counter", "value": ["$template": "${/counter}"]]],
            "w": ["type": "Text", "props": ["content": "w"], "watch": ["/counter": ["action": "step", "params": ["at": ["$state": "/counter"]]]]],
        ]
        let session = FormSession(spec: Spec(json: ["root": "form", "elements": .object(elements), "state": ["counter": 0]]))
        var runs: [String] = []
        session.actions.register("step") { params, session in
            runs.append(canon(params["at"]))
            try await Task.sleep(for: .milliseconds(1))
            let count = session.store.peek(at: "/counter")?.doubleValue ?? 0
            if count < 20 { session.store.set(.number(count + 1), at: "/counter") }
        }
        var observed: [String] = []
        session.store.addObserver { change in observed.append(canon(change.newState.value(at: "/counter"))) }
        func log(_ label: String) {
            trace.append("\(label): state=\(canon(session.store.peek(at: ""))) runs=\(runs) observed=\(observed) running=\(session.runningActions.sorted())")
        }
        log("initial")
        session.store.set(1, at: "/counter")
        for _ in 0..<1_000 {
            if runs.count >= 20 && session.runningActions.isEmpty { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        // Long enough for a run past the end to show.
        try await Task.sleep(for: .milliseconds(100))
        log("settled")
        return trace
    }
}
