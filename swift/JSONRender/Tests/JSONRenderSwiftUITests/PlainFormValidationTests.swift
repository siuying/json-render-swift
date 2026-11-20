import Foundation
import Testing
@testable import JSONRenderSwiftUI

/// Plain forms (no `repeat`): a state change re-runs every visible field that shows a result, so
/// cross-field checks never go stale. Three regressions a dependency index once caused, and a
/// differential test against a reference that re-validates from scratch.
@Suite("Plain form validation")
@MainActor
struct PlainFormValidationTests {
    private static func field(_ path: String, checks: [JSONValue], visible: JSONValue? = nil, validateOn: String? = nil) -> JSONValue {
        var props: [String: JSONValue] = ["label": .string(path), "value": ["$bindState": .string(path)], "checks": .array(checks)]
        if let validateOn { props["validateOn"] = .string(validateOn) }
        var element: [String: JSONValue] = ["type": "TextField", "props": .object(props)]
        if let visible { element["visible"] = visible }
        return .object(element)
    }

    /// A scoped `resetForm` writes without validating; the next ordinary edit re-validates a
    /// `requiredIf` field that read the reset pointer.
    @Test func aScopedResetFormDoesNotLeaveARequiredIfResultStale() {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["name"]],
            "name": Self.field("/form/name", checks: [
                ["type": "requiredIf", "args": ["field": ["$state": "/form/needsName"]], "message": "Required"],
            ]),
        ], state: ["form": ["name": "", "needsName": false], "other": ""]))
        #expect(session.validateAll())
        session.store.set(true, at: "/form/needsName")
        #expect(session.validation.field("/form/name").errors == ["Required"])
        session.resetForm(statePath: "/form/needsName")
        session.store.set("x", at: "/other")
        #expect(session.validation.field("/form/name").errors.isEmpty)
    }

    /// A stream changes what a hidden validated field reads; it shows the current result once it is
    /// visible again. (`requiredIf` reads only its own pointer.)
    @Test func aStreamedChangeToAHiddenFieldsInputIsValidatedWhenItShows() {
        func spec(needed: Bool) -> Spec {
            screenSpec([
                "root": ["type": "VStack", "children": ["note"]],
                "note": Self.field("/note", checks: [
                    ["type": "requiredIf", "args": ["field": ["$state": "/needed"]], "message": "Required"],
                ], visible: ["$state": "/show"]),
            ], state: ["show": true, "needed": .bool(needed), "note": ""])
        }
        let session = FormSession(spec: spec(needed: false))
        #expect(session.validateAll())
        session.store.set(false, at: "/show")
        session.spec = spec(needed: true)
        #expect(session.store.peek(at: "/needed") == true)
        session.store.set(true, at: "/show")
        #expect(session.validation.field("/note").errors == ["Required"])
    }

    /// Two visible fields bound to one pointer share its result; hiding the second leaves the first
    /// re-validated on what its own checks read.
    @Test func fieldsSharingAPointerStayCurrentWhenOneIsHidden() {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["first", "second"]],
            "first": Self.field("/v", checks: [["type": "requiredIf", "args": ["field": ["$state": "/x"]], "message": "Needed for x"]]),
            "second": Self.field("/v", checks: [["type": "requiredIf", "args": ["field": ["$state": "/y"]], "message": "Needed for y"]],
                                 visible: ["$state": "/showSecond"]),
        ], state: ["v": "", "x": false, "y": false, "showSecond": true]))
        #expect(session.validateAll())
        session.store.set(false, at: "/showSecond")
        session.store.set(true, at: "/x")
        #expect(session.validation.field("/v").errors == ["Needed for x"])
        session.store.set(false, at: "/x")
        #expect(session.validation.field("/v").errors.isEmpty)
    }

    // MARK: Differential

    private typealias Random = IdentityPropertyTests.Random

    private static let pointers = ["/a", "/b", "/form/c", "/form/d"]
    private static let values: [JSONValue] = ["", "a", "ab", "b", "abc"]

    private static func randomCheck(_ random: inout Random) -> JSONValue {
        let other: JSONValue = ["$state": .string(random.pick(pointers)!)]
        switch random.int(0..<6) {
        case 0: return ["type": "required", "message": "required"]
        case 1: return ["type": "minLength", "args": ["min": 2], "message": "minLength"]
        case 2: return ["type": "matches", "args": ["other": other], "message": "matches"]
        case 3: return ["type": "requiredIf", "args": ["field": other], "message": "requiredIf"]
        case 4: return ["type": "lessThan", "args": ["other": other], "message": "lessThan"]
        default: return ["type": "requiredIf", "args": ["field": ["$state": "/s1"]], "message": "requiredIf s1"]
        }
    }

    private static func randomSpec(_ random: inout Random, state: JSONValue) -> Spec {
        var elements: [String: JSONValue] = [:]
        var children: [JSONValue] = []
        for index in 0..<random.int(3..<7) {
            let key = "f\(index)"
            let checks = (0..<random.int(1..<3)).map { _ in randomCheck(&random) }
            let visible: JSONValue? = random.pick([nil, ["$state": "/s0"], ["$state": "/s1"], ["$state": "/s0", "not": true]])!
            let validateOn = random.pick([nil, "change", "blur", "submit"])!
            elements[key] = field(random.pick(pointers)!, checks: checks, visible: visible, validateOn: validateOn)
            children.append(.string(key))
        }
        elements["root"] = ["type": "VStack", "children": .array(children)]
        return screenSpec(elements, state: state)
    }

    /// Seeded random plain forms (cross-field checks, every `validateOn`, visibility toggles,
    /// scoped and unscoped `resetForm`, shared pointers, streamed same-root updates). After every
    /// step the validated set follows the contract's rules, and every validated pointer with a
    /// visible field holds the result its last visible field computes from scratch now, except
    /// right after `resetForm` (which writes without validating: the other results are unchanged).
    @Test(arguments: 0..<200)
    func resultsEqualAFromScratchReference(_ seed: Int) {
        var random = Random(state: UInt64(seed) &* 0x9E37_79B9 &+ 17)
        var state: JSONValue = ["s0": .bool(random.chance(50)), "s1": .bool(random.chance(50)), "form": [:]]
        for pointer in Self.pointers { state = state.setting(random.pick(Self.values)!, at: pointer) }
        let spec = Self.randomSpec(&random, state: state)
        let session = FormSession(spec: spec)
        var validated: Set<String> = []
        var log: [String] = []

        func visible() -> [FormField] { session.visibleFields }
        func fresh(_ field: FormField) -> [String] {
            let state = session.store.peek(at: "") ?? [:]
            return Validation.run(field.config, value: state.value(at: field.path), state: state, valuePointer: field.path).errors
        }
        func errors() -> [String: [String]] {
            Dictionary(uniqueKeysWithValues: Self.pointers.map { ($0, session.validation.field($0).errors) })
        }
        /// Validated pointers with a visible field hold the last visible field's fresh result.
        func expectCurrent(_ step: Int) {
            var last: [String: FormField] = [:]
            for field in visible() { last[field.path] = field }
            for (pointer, field) in last where validated.contains(pointer) {
                #expect(session.validation.field(pointer).errors == fresh(field), "seed \(seed) step \(step) \(pointer)\n\(log.joined(separator: "\n"))\n\(visible().map { "\($0.key) \($0.path) \($0.validateOn) \(fresh($0))" })\n\(spec.json)")
            }
        }

        for step in 0..<40 {
            let before = errors()
            let fieldsBefore = visible()
            switch random.int(0..<9) {
            case 0, 1, 2:
                let pointer = random.pick(Self.pointers)!, value = random.pick(Self.values)!
                log.append("set \(pointer) = \(value)")
                let old = session.store.peek(at: pointer)
                session.store.set(value, at: pointer)
                guard old != value else {
                    // Nothing changed, nothing is notified or re-run.
                    #expect(errors() == before, "seed \(seed) step \(step)")
                    continue
                }
                for field in visible() where field.path == pointer && field.validateOn == .change { validated.insert(pointer) }
                expectCurrent(step)
            case 3:
                let flag = random.pick(["/s0", "/s1"])!
                let value = JSONValue.bool(random.chance(50))
                log.append("set \(flag) = \(value)")
                let changed = session.store.peek(at: flag) != value
                session.store.set(value, at: flag)
                if changed { expectCurrent(step) } else { #expect(errors() == before, "seed \(seed) step \(step)") }
            case 4:
                guard let field = random.pick(fieldsBefore) else { continue }
                log.append("blur \(field.key)")
                session.fieldDidBlur(field)
                if field.validateOn == .blur {
                    validated.insert(field.path)
                    #expect(session.validation.field(field.path).errors == fresh(field), "seed \(seed) step \(step)")
                }
                for pointer in Self.pointers where pointer != field.path {
                    #expect(session.validation.field(pointer).errors == before[pointer], "seed \(seed) step \(step)")
                }
            case 5:
                log.append("validateAll")
                session.validateAll()
                for field in fieldsBefore { validated.insert(field.path) }
                expectCurrent(step)
            case 6:
                let scope = random.pick(Self.pointers + ["/form"])!
                log.append("resetForm \(scope)")
                session.resetForm(statePath: scope)
                let prefix = JSONPointer.segments(scope)
                validated = validated.filter { !JSONPointer.segments($0).starts(with: prefix) }
                for pointer in Self.pointers {
                    let expected = validated.contains(pointer) ? before[pointer] : []
                    #expect(session.validation.field(pointer).errors == expected, "seed \(seed) step \(step) \(pointer)")
                }
            case 7:
                log.append("resetForm")
                session.resetForm()
                validated = []
                for pointer in Self.pointers { #expect(session.validation.field(pointer).errors.isEmpty) }
            default:
                // A streamed same-root update: a new seed for one pointer.
                let pointer = random.pick(Self.pointers)!, value = random.pick(Self.values)!
                log.append("stream \(pointer) = \(value)")
                let seed = session.initialState.setting(value, at: pointer)
                let unchanged = seed == session.initialState
                session.spec = Spec(json: spec.json.setting(seed, at: "/state"))
                // A spec with the same document is the same spec: nothing re-runs.
                if unchanged { #expect(errors() == before, "seed \(seed) step \(step)") } else { expectCurrent(step) }
            }
            for pointer in Self.pointers {
                #expect(session.validation.isValidated(.pointer(pointer)) == validated.contains(pointer),
                        "seed \(seed) step \(step) \(pointer)\n\(log.joined(separator: "\n"))")
            }
        }
    }
}
