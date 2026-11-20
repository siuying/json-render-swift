import Foundation
import Testing
@testable import JSONRenderSwiftUI

/// The list rule is the final authority over a merged state: three ways the ordinary merge once got
/// past it, and a property test over seeded random (old seed, new seed, live) triples.
@Suite("State merge: the list rule decides")
@MainActor
struct ListRuleTests {
    private typealias Random = IdentityPropertyTests.Random

    // MARK: Regressions

    /// The user deleted `/form`; the stream changes only its status. The unchanged list stays
    /// deleted (the rest of `/form` comes back, as it always has).
    @Test func anUnchangedListTheUserDeletedIsNotResurrected() {
        let result = StateMerge.merge(
            current: ["other": 1],
            oldSeed: ["form": ["todos": [["id": "a"]], "status": "draft"], "other": 1],
            newSeed: ["form": ["todos": [["id": "a"]], "status": "sent"], "other": 1],
            declarations: RepeatDeclarations(arrays: ["/form/todos"])
        )
        #expect(result.state == ["form": ["status": "sent"], "other": 1])
        #expect(result.streamed.isEmpty)
    }

    /// The list's enclosing container changes from an array to an object while the live array has
    /// edits: the incoming list wins.
    @Test func aContainerChangingTypeKeepsTheIncomingList() {
        let newSeed: JSONValue = ["groups": ["0": ["rows": [["id": "b"]]]]]
        let result = StateMerge.merge(
            current: ["groups": [["rows": [["id": "a"]], "title": "edited"]]],
            oldSeed: ["groups": [["rows": [["id": "a"]]]]],
            newSeed: newSeed,
            declarations: RepeatDeclarations(arrays: ["/groups/0/rows"])
        )
        #expect(result.state == newSeed)
        #expect(result.streamed == ["/groups"])
    }

    /// A list appears in the stream at an index the user appended an item at, under an undeclared
    /// array: the ordinary merge would append the streamed item elsewhere; the stream wins the
    /// array instead.
    @Test func aListAppearingAtALocallyAppendedSlotTakesTheStream() {
        let newSeed: JSONValue = ["matrix": [["label": "m0"], ["cells": [["id": "s"]]]]]
        let result = StateMerge.merge(
            current: ["matrix": [["label": "m0"], ["cells": [["id": "mine"]]]]],
            oldSeed: ["matrix": [["label": "m0"]]],
            newSeed: newSeed,
            declarations: RepeatDeclarations(arrays: ["/matrix/1/cells"])
        )
        #expect(result.state == newSeed)
        #expect(result.streamed == ["/matrix"])
    }

    /// An unchanged list inside an undeclared array the user shortened while the stream appended
    /// to it: the merged array no longer lines up with live state, so the list can't be put back
    /// where live state has it, and the stream wins the array.
    @Test func anUnchangedListInAMisalignedArrayTakesTheStream() {
        let old: JSONValue = ["arr": [["id": "a"], ["id": "b", "cells": [1]], ["id": "c"]]]
        let new: JSONValue = ["arr": [["id": "a"], ["id": "b", "cells": [1]], ["id": "c"], ["id": "d"]]]
        let live: JSONValue = ["arr": [["id": "a"], ["id": "c"]]]
        let result = StateMerge.merge(current: live, oldSeed: old, newSeed: new, declarations: RepeatDeclarations(arrays: ["/arr/1/cells"]))
        #expect(result.state == new)
        #expect(result.streamed == ["/arr"])
        let reference = ReferenceListRule.merge(live: live, old: old, new: new, declared: [["arr", "1", "cells"]])
        #expect(reference.state == new && reference.streamed == [["arr"]])
    }

    /// The session ends the lifetimes of a list's rows the stream won through its undeclared
    /// parent array.
    @Test func rowsOfAListTheStreamWonThroughItsParentEnd() throws {
        func spec(_ state: JSONValue) -> Spec {
            screenSpec([
                "root": ["type": "VStack", "children": ["cells"]],
                "cells": ["type": "VStack", "repeat": ["statePath": "/matrix/0/cells", "key": "id"], "children": ["cell"]],
                "cell": ["type": "TextField", "props": ["label": "C", "value": ["$bindItem": "v"]]],
            ], state: state)
        }
        let session = FormSession(spec: spec(["matrix": [["cells": [["id": "a"]]]]]))
        let row = InstancePath(scope: .main, steps: [.init(key: "root"), .init(key: "cells"), .init(key: "cell", item: .key("a", occurrence: 0))])
        let lifetime = session.lifetime(at: row)
        #expect(lifetime.isLive)
        session.store.set(["label": "mine"], at: "/matrix/1")
        session.spec = spec(["matrix": [["cells": [["id": "a"], ["id": "b"]]]]])
        #expect(!lifetime.isLive)
        #expect(session.store.peek(at: "/matrix") == [["cells": [["id": "a"], ["id": "b"]]]])
    }

    // MARK: Property

    private static let keys = ["a", "b", "0", "1"]
    private static let scalars: [JSONValue] = ["x", "y", 1, true, .null]

    private static func randomValue(_ random: inout Random, depth: Int) -> JSONValue {
        if depth == 0 || random.chance(25) { return random.pick(scalars)! }
        if random.chance(50) {
            var members: [String: JSONValue] = [:]
            for _ in 0..<random.int(1..<4) { members[random.pick(keys)!] = randomValue(&random, depth: depth - 1) }
            return .object(members)
        }
        return .array((0..<random.int(0..<4)).map { _ in randomValue(&random, depth: depth - 1) })
    }

    /// Every location in `value` (its root aside), as tokens.
    private static func locations(_ value: JSONValue, at tokens: [String] = []) -> [[String]] {
        var result: [[String]] = tokens.isEmpty ? [] : [tokens]
        switch value {
        case .object(let members): for (key, member) in members { result += locations(member, at: tokens + [key]) }
        case .array(let items): for (index, item) in items.enumerated() { result += locations(item, at: tokens + [String(index)]) }
        default: break
        }
        return result
    }

    /// A random edit: a value replaced, removed, appended to or turned into another container type.
    private static func mutate(_ value: JSONValue, _ random: inout Random) -> JSONValue {
        var value = value
        for _ in 0..<random.int(1..<4) {
            guard let tokens = random.pick(locations(value)) else { break }
            let pointer = JSONPointer.pointer(tokens)
            switch random.int(0..<5) {
            case 0: value = value.setting(random.pick(scalars)!, at: pointer)
            case 1: value = value.setting(randomValue(&random, depth: 2), at: pointer)
            case 2:
                if case .array(let items)? = value.value(at: JSONPointer.pointer(tokens.dropLast())) {
                    value = value.setting(.array(items.enumerated().filter { $0.offset != Int(tokens.last!) }.map(\.element)),
                                          at: JSONPointer.pointer(tokens.dropLast()))
                } else {
                    value = value.setting(nil, at: pointer)
                }
            case 3:
                if case .array(let items)? = value.value(at: pointer) {
                    value = value.setting(.array(items + [randomValue(&random, depth: 2)]), at: pointer)
                }
            default:
                switch value.value(at: pointer) {
                case .array(let items)?:
                    value = value.setting(.object(Dictionary(uniqueKeysWithValues: items.enumerated().map { (String($0.offset), $0.element) })), at: pointer)
                case .object(let members)?:
                    value = value.setting(.array(Array(members.values)), at: pointer)
                default: break
                }
            }
        }
        return value
    }

    private static func isUnder(_ tokens: [String], _ prefix: [String]) -> Bool {
        tokens.count >= prefix.count && Array(tokens.prefix(prefix.count)) == prefix
    }

    /// Seeded random triples, with container deletions, type changes and local appends. For every
    /// outermost declared list: the stream won it (directly or through an undeclared array around
    /// it) and the result there is the new seed's, or its seed is unchanged and the result there
    /// is the live value. Where the stream won, the result is the new seed's. Everywhere else the
    /// result is the ordinary merge's.
    @Test(arguments: 0..<1_000)
    func theListRuleDecidesEveryDeclaredLocation(_ seed: Int) {
        var random = Random(state: UInt64(seed) &* 0x5851_F42D &+ 3)
        var old: JSONValue = .object([:])
        for key in Self.keys where random.chance(70) { old = old.setting(Self.randomValue(&random, depth: 3), at: "/" + key) }
        let new = random.chance(15) ? old : Self.mutate(old, &random)
        let live = random.chance(15) ? old : Self.mutate(old, &random)
        let candidates = Self.locations(old) + Self.locations(new) + Self.locations(live) + [["a", "0", "b"], ["1", "a"]]
        let declared = (0..<random.int(1..<4)).map { _ in random.pick(candidates)! }
        let incomplete = random.chance(10)
        let declarations = incomplete ? RepeatDeclarations.incomplete : RepeatDeclarations(arrays: declared.map(JSONPointer.pointer))

        let result = StateMerge.merge(current: live, oldSeed: old, newSeed: new, declarations: declarations)
        let ordinary = old == new ? live : StateMerge.merge(current: live, oldSeed: old, newSeed: new)
        let reference = ReferenceListRule.merge(live: live, old: old, new: new, declared: incomplete ? nil : declared)
        // A declared location is a list where a merge input holds an array there; a list inside
        // another list goes with it.
        let isArray = { (tokens: [String]) in [live, old, new].contains { $0.value(at: JSONPointer.pointer(tokens))?.arrayValue != nil } }
        let arrays = declared.filter(isArray)
        let lists: [[String]] = incomplete
            ? StateMerge.outermostArrays(in: old) + StateMerge.outermostArrays(in: new)
            : arrays.filter { list in !arrays.contains { $0.count < list.count && Self.isUnder(list, $0) } }
        // Where the stream must win, from the reference, never from the result under test.
        let streamed = reference.streamed
        let context = "seed \(seed)\nold \(old)\nnew \(new)\nlive \(live)\nlists \(lists)\nresult \(result.state)\nstreamed \(streamed)"
        func value(_ doc: JSONValue, _ tokens: [String]) -> JSONValue? { doc.value(at: JSONPointer.pointer(tokens)) }
        #expect(Set(result.streamed.map { JSONPointer.segments($0) }) == Set(streamed), "claims differ from the reference\n\(context)")
        #expect(result.state == reference.state, "state differs from the reference \(reference.state)\n\(context)")

        for claim in streamed {
            #expect(value(result.state, claim) == value(new, claim), "\(context)")
            let isList = lists.contains(claim)
            let encloses = lists.contains { $0.count > claim.count && Self.isUnder($0, claim) }
            let isArray = [live, old, new].contains { value($0, claim)?.arrayValue != nil }
            #expect(isList || (encloses && isArray), "\(claim) is neither a list nor an array around one\n\(context)")
        }
        for list in lists {
            let changed = incomplete || value(old, list) != value(new, list)
            if streamed.contains(where: { Self.isUnder(list, $0) }) {
                #expect(value(result.state, list) == value(new, list), "\(list)\n\(context)")
            } else {
                #expect(!changed, "changed \(list) not streamed\n\(context)")
                #expect(value(result.state, list) == value(live, list), "\(list) is not live\n\(context)")
            }
        }
        let decided = lists + streamed
        for tokens in Set(Self.locations(ordinary) + Self.locations(result.state)) {
            guard !decided.contains(where: { Self.isUnder(tokens, $0) || Self.isUnder($0, tokens) }) else { continue }
            #expect(value(result.state, tokens) == value(ordinary, tokens), "\(tokens) differs from the ordinary merge\n\(context)")
        }
    }
}

/// The list rule as the contract states it, list by list and pointer by pointer (quadratic, for
/// small documents): the reference the merge property test compares the trie walk with.
private enum ReferenceListRule {
    /// `declared`: the declared locations (`nil`: not worked out, every outermost array either
    /// seed has is a changed list).
    static func merge(live: JSONValue, old: JSONValue, new: JSONValue, declared: [[String]]?) -> (state: JSONValue, streamed: [[String]]) {
        var result = old == new ? live : StateMerge.merge(current: live, oldSeed: old, newSeed: new)
        let documents = [live, old, new]
        func value(_ doc: JSONValue, _ tokens: [String]) -> JSONValue? { doc.value(at: JSONPointer.pointer(tokens)) }
        func isUnder(_ tokens: [String], _ prefix: [String]) -> Bool { tokens.count > prefix.count && Array(tokens.prefix(prefix.count)) == prefix }
        let lists: [(tokens: [String], changed: Bool)]
        if let declared {
            let arrays = declared.filter { tokens in !tokens.isEmpty && documents.contains { value($0, tokens)?.arrayValue != nil } }
            lists = Set(arrays.filter { list in !arrays.contains { isUnder(list, $0) } }).map { ($0, value(old, $0) != value(new, $0)) }
        } else {
            lists = Set(StateMerge.outermostArrays(in: old) + StateMerge.outermostArrays(in: new)).map { ($0, true) }
        }
        /// The outermost location strictly above `tokens` (the root aside) where an input holds an array.
        func anchor(_ tokens: [String]) -> [String]? {
            (1..<max(1, tokens.count)).map { Array(tokens.prefix($0)) }.first { prefix in documents.contains { value($0, prefix)?.arrayValue != nil } }
        }
        /// Every array above `tokens` in the result has live's length, or live has nothing there.
        func aligned(_ tokens: [String]) -> Bool {
            (1..<max(1, tokens.count)).allSatisfy { depth in
                let prefix = Array(tokens.prefix(depth))
                guard let items = value(result, prefix)?.arrayValue else { return true }
                switch value(live, prefix) {
                case nil: return true
                case .array(let liveItems)?: return liveItems.count == items.count
                default: return false
                }
            }
        }
        var claims: [[String]] = []
        var kept: [[String]] = []
        for list in lists {
            if list.changed {
                claims.append(anchor(list.tokens) ?? list.tokens)
            } else if value(result, list.tokens) != value(live, list.tokens) {
                if anchor(list.tokens) != nil, !aligned(list.tokens) { claims.append(anchor(list.tokens)!) } else { kept.append(list.tokens) }
            }
        }
        for tokens in kept {
            var node: JSONValue? = result
            if place(value(live, tokens), at: tokens[...], in: &node), let node { result = node } else { claims.append(anchor(tokens) ?? tokens) }
        }
        let outermost = Array(Set(claims.filter { claim in !claims.contains { isUnder(claim, $0) } }))
        for tokens in outermost {
            var node: JSONValue? = result
            if place(value(new, tokens), at: tokens[...], in: &node), let node { result = node }
        }
        return (result, outermost)
    }

    /// Writes `value` (`nil` removes it) at `tokens` below `node`: entering objects (creating them
    /// below a scalar or nothing) and existing array items at a canonical index; `false` when it
    /// can't be put exactly there (removing an array item would move the others).
    static func place(_ value: JSONValue?, at tokens: ArraySlice<String>, in node: inout JSONValue?) -> Bool {
        guard let token = tokens.first else {
            node = value
            return true
        }
        let rest = tokens.dropFirst()
        switch node {
        case .array(var items)?:
            guard let index = Int(token), String(index) == token, items.indices.contains(index) else { return value == nil }
            guard !rest.isEmpty || value != nil else { return false }
            var child: JSONValue? = items[index]
            guard place(value, at: rest, in: &child), let child else { return false }
            items[index] = child
            node = .array(items)
            return true
        case .object(var members)?:
            var child = members[token]
            guard place(value, at: rest, in: &child) else { return false }
            members[token] = child
            node = .object(members)
            return true
        default:
            guard value != nil else { return true }
            var child: JSONValue?
            guard place(value, at: rest, in: &child), let child else { return false }
            node = .object([token: child])
            return true
        }
    }
}
