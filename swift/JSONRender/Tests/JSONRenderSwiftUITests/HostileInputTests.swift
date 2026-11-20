import Foundation
import Testing
@testable import JSONRenderSwiftUI

/// Spec- and state-derived text that names indices (pointer tokens, repeat sources) never traps,
/// however large, small or malformed, and reads what core's `getByPath` reads.
@Suite("Hostile indices")
@MainActor
struct HostileInputTests {
    nonisolated static let tokens = [
        "-9223372036854775808", "9223372036854775807", "9223372036854775808", "18446744073709551616",
        "18446744073709551617", "-18446744073709551617", "99999999999999999999999999999", "-0", "+1", " 1", "1e3",
        "0x10", "NaN", "Infinity", "-1", "-", "",
    ]

    @Test func parseIntSaturatesInsteadOfWrappingOrTrapping() {
        #expect(JS.parseInt("-9223372036854775808") == -Int.max)
        #expect(JS.parseInt("9223372036854775807") == Int.max)
        #expect(JS.parseInt("9223372036854775808") == Int.max)
        #expect(JS.parseInt("18446744073709551617") == Int.max, "never wraps around to 1")
        #expect(JS.parseInt("-18446744073709551617") == -Int.max)
        #expect(JS.parseInt("-0") == 0)
        #expect(JS.parseInt("+12x") == 12)
    }

    @Test(arguments: tokens)
    func pointersWithHostileTokensReadAndWriteSafely(_ token: String) {
        let state: JSONValue = ["items": ["a", "b"], "map": ["x": 1]]
        let escaped = JSONPointer.escape(token)
        // Only indices 0 and 1 exist; huge and negative ones read nothing, as in core.
        let read = state.value(at: "/items/" + escaped)
        let expected: JSONValue? = switch JS.parseInt(token) {
        case 0?: "a"
        case 1?: "b"
        default: nil
        }
        #expect(read == expected, "\(token)")
        _ = state.setting("v", at: "/items/" + escaped)
        _ = state.setting("v", at: "/items/" + escaped + "/deeper")
        _ = JSONPointer.canonical("/items/" + escaped + "/x", in: state)
        _ = JSONPointer.location(of: "/items/" + escaped, in: state)
        _ = PointerPath("/items/" + escaped + "/x").relation(to: PointerPath("/items"))
    }

    /// Writing far past an array's end would pad it with millions of nulls: refused instead.
    @Test func writesFarPastAnArraysEndAreRefused() {
        let state: JSONValue = ["items": ["a"]]
        #expect(state.setting("v", at: "/items/3") == ["items": ["a", .null, .null, "v"]], "small gaps pad, as in core")
        #expect(state.setting("v", at: "/items/4294967294") == state)
        #expect(state.setting("v", at: "/items/100000000/x") == state)
        #expect(state.setting("v", at: "/items/-1") == state)
    }

    /// Review finding B: a childless element declaring a repeat over `/groups/<Int.min>/rows` made
    /// a same-root update trap while working out which arrays are repeated.
    @Test(arguments: tokens)
    func anInactiveRepeatDeclarationWithAHostileIndexMergesSafely(_ token: String) {
        func spec(_ state: JSONValue) -> Spec {
            screenSpec([
                "root": ["type": "VStack", "children": ["rows"]],
                "rows": ["type": "VStack", "repeat": ["statePath": .string("/groups/" + JSONPointer.escape(token) + "/rows")]],
            ], state: state)
        }
        let session = FormSession(spec: spec(["groups": [["rows": ["a"]], ["rows": ["b"]]]]))
        session.store.set("mine", at: "/groups/0/label")
        session.spec = spec(["groups": [["rows": ["a", "c"]], ["rows": ["b"]]], "more": true])
        #expect(session.store.peek(at: "/more") == true)
        #expect(session.store.peek(at: "/groups/0/label") == "mine")
    }
}
