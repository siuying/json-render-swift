import Foundation
import Testing
import JSONRenderSwiftUI

/// Seeded random plain forms whose chains use the screen catalog's navigation names (`push`,
/// `pop`, `popToRoot`, `selectTab`, `present`, `dismiss`) as host actions and pass `scope`- and
/// `$target`-like params, with custom elements named like its navigation components (containers
/// around the fields, and an element outside the render plan with a chain), run through the public
/// API, against a reference of the `fdc07f2` semantics: every name but the state built-ins and
/// `submit` is a host action whose handler gets its resolved params exactly (an unhandled one is
/// ignored and the chain goes on), `submit` validates every visible field (halting on a failure)
/// whatever its params, and every element's events dispatch, planned or not. The host-handler
/// calls and every field's validation record must match after each step.
@Suite("Plain forms: differential against the fdc07f2 semantics")
@MainActor
struct PlainFormDifferentialTests {
    /// A small deterministic generator (SplitMix64).
    struct Generator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func int(_ bound: Int) -> Int { Int(next() % UInt64(bound)) }
        mutating func bool() -> Bool { int(2) == 0 }
        mutating func pick<T>(_ items: [T]) -> T { items[int(items.count)] }
    }

    static let hostNames = ["push", "pop", "popToRoot", "selectTab", "present", "dismiss", "custom"]
    /// Custom element types named like the screen catalog's navigation components: ordinary
    /// containers and buttons in a plain form.
    static let navigationTypes = ["Sheet", "Tab", "TabView", "NavigationStack", "NavigationDestination", "NavigationSplitView", "ToolbarItem"]
    static let paramKeys = ["scope", "$target", "stack", "tab", "tabView", "sheet", "route", "count", "id", "item", "params"]
    static let values = ["", "x", "yz"]

    struct Field {
        let key: String
        let pointer: String
        let flag: String?
        let validateOn: String
    }

    struct Record: Equatable, CustomStringConvertible {
        var errors: [String] = []
        var touched = false
        var validated = false
        var description: String { "\(errors)|t=\(touched)|v=\(validated)" }
    }

    /// The `fdc07f2` semantics of one generated form.
    @MainActor
    struct Reference {
        var state: JSONValue
        let fields: [Field]
        let handled: Set<String>
        var records: [String: Record] = [:]
        var calls: [String] = []

        func isVisible(_ field: Field) -> Bool {
            guard let flag = field.flag else { return true }
            return state.value(at: flag) == .bool(true)
        }

        func isPresent(_ value: JSONValue?) -> Bool {
            switch value {
            case nil, .null?: false
            case .string(let string)?: !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            default: true
            }
        }

        mutating func validate(_ field: Field) -> Bool {
            let valid = isPresent(state.value(at: field.pointer))
            records[field.pointer] = Record(errors: valid ? [] : ["\(field.key) required"], touched: true, validated: true)
            return valid
        }

        /// A state change: visible fields that show a result, and `change` fields whose value
        /// changed, are validated again.
        mutating func write(_ value: JSONValue, at pointer: String) {
            let old = state
            state = state.setting(value, at: pointer)
            for field in fields where isVisible(field) {
                let changed = old.value(at: field.pointer) != state.value(at: field.pointer)
                if records[field.pointer]?.validated == true || (field.validateOn == "change" && changed) {
                    _ = validate(field)
                }
            }
        }

        func resolve(_ params: [String: JSONValue]) -> [String: JSONValue] {
            var resolved: [String: JSONValue] = [:]
            for (key, value) in params {
                if let pointer = value["$state"]?.stringValue {
                    resolved[key] = state.value(at: pointer)
                } else {
                    resolved[key] = value
                }
            }
            return resolved
        }

        /// Runs a chain until it ends or halts.
        mutating func run(_ bindings: [JSONValue]) {
            for binding in bindings {
                let action = binding["action"]?.stringValue ?? ""
                let params = resolve(binding["params"]?.objectValue ?? [:])
                switch action {
                case "setState":
                    write(params["value"] ?? .null, at: params["statePath"]?.stringValue ?? "")
                case "submit":
                    var valid = true
                    for field in fields where isVisible(field) {
                        if !validate(field) { valid = false }
                    }
                    guard valid else { return }
                    if handled.contains("submit") { calls.append("submit \(PlainFormProbes.canon(.object(params)))") }
                default:
                    if handled.contains(action) { calls.append("\(action) \(PlainFormProbes.canon(.object(params)))") }
                }
            }
        }
    }

    /// A random param value: a literal, a target-like name, or a `$state` read.
    static func value(_ random: inout Generator, fields: [Field]) -> JSONValue {
        switch random.int(5) {
        case 0: .string(random.pick(["form", "inner", "root", "main", "tabs", "editor", "detail", "nowhere"]))
        case 1: .number(Double(random.int(4)))
        case 2: ["$state": .string(random.pick(fields).pointer)]
        case 3: ["$state": "/form"]
        default: .string(random.pick(fields).key)
        }
    }

    static func binding(_ random: inout Generator, fields: [Field]) -> JSONValue {
        var params: [String: JSONValue] = [:]
        switch random.int(5) {
        case 0:
            params["statePath"] = .string(random.pick(fields).pointer)
            params["value"] = .string(random.pick(values))
            return ["action": "setState", "params": .object(params)]
        case 1:
            params["data"] = ["$state": "/form"]
            for _ in 0..<random.int(3) { params[random.pick(paramKeys)] = value(&random, fields: fields) }
            return ["action": "submit", "params": .object(params)]
        default:
            for _ in 0..<random.int(4) { params[random.pick(paramKeys)] = value(&random, fields: fields) }
            return ["action": .string(random.pick(hostNames)), "params": .object(params)]
        }
    }

    /// One generated form: fields (some behind a flag), buttons with chains, a `Form` nested in a
    /// `VStack` beside some fields; the `Form`'s content inside one or two containers of a type
    /// named like a navigation component, and an element of such a type with a chain that no
    /// parent lists (outside the render plan).
    static func form(seed: UInt64) -> (spec: Spec, fields: [Field], buttons: [String: [JSONValue]], handled: Set<String>, random: Generator) {
        var random = Generator(state: seed)
        var fields: [Field] = []
        var elements: [String: JSONValue] = [:]
        var form: [String: JSONValue] = [:]
        var flags: [String: JSONValue] = [:]
        for index in 0..<(2 + random.int(4)) {
            let key = "f\(index)"
            let flag: String? = random.int(3) == 0 ? "/flags/\(key)" : nil
            let validateOn = random.pick(["submit", "change"])
            fields.append(Field(key: key, pointer: "/form/\(key)", flag: flag, validateOn: validateOn))
            var element: [String: JSONValue] = ["type": "TextField", "props": [
                "label": .string(key), "value": ["$bindState": .string("/form/\(key)")], "validateOn": .string(validateOn),
                "checks": [["type": "required", "message": .string("\(key) required")]],
            ]]
            if let flag {
                element["visible"] = ["$state": .string(flag)]
                flags[key] = .bool(random.bool())
            }
            elements[key] = .object(element)
            form[key] = .string(random.pick(values))
        }
        var buttons: [String: [JSONValue]] = [:]
        for index in 0..<(1 + random.int(3)) {
            let chain = (0..<(1 + random.int(4))).map { _ in binding(&random, fields: fields) }
            buttons["b\(index)"] = chain
            elements["b\(index)"] = ["type": "Button", "props": ["label": .string("b\(index)")], "on": ["press": .array(chain)]]
        }
        let keys = fields.map(\.key) + buttons.keys.sorted()
        let split = random.int(keys.count + 1)
        elements["inner"] = ["type": "Form", "props": ["title": "Inner"], "children": .array(keys[split...].map { .string($0) })]
        elements["root"] = ["type": "VStack", "children": .array(keys[..<split].map { .string($0) } + ["inner"])]
        let handled = Set((hostNames + ["submit"]).filter { _ in random.int(4) != 0 })
        // Navigation-named containers around the `Form`'s content, with the props their screen
        // components read (a sheet nothing presents, an empty path).
        var content = elements["inner"]?["children"] ?? []
        for level in 0..<(1 + random.int(2)) {
            let key = "nav\(level)"
            elements[key] = ["type": .string(random.pick(navigationTypes)), "props": [
                "isPresented": false, "path": ["$bindState": "/nav/path"], "route": "r", "value": .string(key), "title": .string(key),
            ], "children": content]
            content = [.string(key)]
        }
        elements["inner"] = ["type": "Form", "props": ["title": "Inner"], "children": content]
        let offPlan = (0..<(1 + random.int(3))).map { _ in binding(&random, fields: fields) }
        buttons["off"] = offPlan
        elements["off"] = ["type": .string(random.pick(navigationTypes)), "props": ["title": "Off"], "on": ["press": .array(offPlan)]]
        let spec = Spec(json: ["root": "root", "elements": .object(elements), "state": ["form": .object(form), "flags": .object(flags), "nav": ["path": []]]])
        return (spec, fields, buttons, handled, random)
    }

    @Test(arguments: 0..<200)
    func plainFormsMatchTheReference(seed: Int) async {
        var (spec, fields, buttons, handled, random) = Self.form(seed: UInt64(seed))
        let session = FormSession(spec: spec)
        var calls: [String] = []
        for name in handled {
            session.actions.register(name) { params, _ in calls.append("\(name) \(PlainFormProbes.canon(.object(params)))") }
        }
        var reference = Reference(state: spec.state ?? [:], fields: fields, handled: handled)
        for step in 0..<12 {
            switch random.int(4) {
            case 0:
                let field = random.pick(fields)
                let value = JSONValue.string(random.pick(Self.values))
                session.store.set(value, at: field.pointer)
                reference.write(value, at: field.pointer)
            case 1 where fields.contains { $0.flag != nil }:
                let flag = random.pick(fields.compactMap(\.flag))
                let value = JSONValue.bool(random.bool())
                session.store.set(value, at: flag)
                reference.write(value, at: flag)
            case 2:
                let binding = Self.binding(&random, fields: fields)
                await session.perform(binding["action"]?.stringValue ?? "", params: binding["params"]?.objectValue ?? [:])
                reference.run([binding])
            default:
                let button = random.pick(buttons.keys.sorted())
                await session.emit("press", from: button)
                reference.run(buttons[button] ?? [])
            }
            #expect(calls == reference.calls, "seed \(seed) step \(step)")
            for field in fields {
                let record = session.validation.field(field.pointer)
                let actual = Record(errors: record.errors, touched: record.touched, validated: record.validated)
                #expect(actual == reference.records[field.pointer] ?? Record(), "seed \(seed) step \(step) \(field.pointer)")
            }
            #expect(session.store.peek(at: "") == reference.state, "seed \(seed) step \(step)")
        }
    }
}
