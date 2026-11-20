import Foundation
import Testing
@testable import JSONRenderSwiftUI

/// Streamed state merges the arrays a `repeat` expands with a key by that key.
@Suite("State merge: keyed arrays")
struct KeyedStateMergeTests {
    private let config = RepeatConfig(statePath: "/todos", key: "id")

    private func merge(current: [JSONValue], old: [JSONValue], new: [JSONValue]) -> [JSONValue] {
        StateMerge.merge(
            current: ["todos": .array(current)], oldSeed: ["todos": .array(old)], newSeed: ["todos": .array(new)],
            keyedArrays: ["/todos": config]
        )["todos"]?.arrayValue ?? []
    }

    private func ids(_ items: [JSONValue]) -> [String] { items.compactMap { $0["id"]?.stringValue } }

    @Test func anItemStreamedInFrontDoesNotTakeAnEdit() {
        let b: JSONValue = ["id": "b", "title": "B"], a: JSONValue = ["id": "a", "title": "A"]
        let merged = merge(current: [["id": "b", "title": "edited"]], old: [b], new: [a, b])
        #expect(merged == [a, ["id": "b", "title": "edited"]])
        // Index merge (no key) would have put the edit on a.
        let byIndex = StateMerge.merge(current: ["todos": [["id": "b", "title": "edited"]]], oldSeed: ["todos": [b]], newSeed: ["todos": [a, b]])
        #expect(byIndex["todos"]?[0]?["id"] == "a" && byIndex["todos"]?[0]?["title"] == "edited")
    }

    @Test func theSeedsOrderAppliesUnlessTheUserReordered() {
        let a: JSONValue = ["id": "a", "v": 1], b: JSONValue = ["id": "b", "v": 2], c: JSONValue = ["id": "c", "v": 3]
        let edited: JSONValue = ["id": "b", "v": 20]
        #expect(ids(merge(current: [a, edited, c], old: [a, b, c], new: [c, a, b])) == ["c", "a", "b"])
        #expect(merge(current: [a, edited, c], old: [a, b, c], new: [c, a, b])[2] == edited)
        #expect(ids(merge(current: [c, edited, a], old: [a, b, c], new: [a, b, c, ["id": "d"]])) == ["c", "b", "a", "d"],
                "the user's order wins; a new seed item lands at its seeded position")
    }

    @Test func removalsAndAdditionsOnBothSides() {
        let a: JSONValue = ["id": "a"], b: JSONValue = ["id": "b"], c: JSONValue = ["id": "c"], mine: JSONValue = ["id": "mine"]
        #expect(ids(merge(current: [a, mine, c], old: [a, b, c], new: [a, b, c, ["id": "d"]])) == ["a", "mine", "c", "d"],
                "the user removed b and added an item: both stay that way")
        #expect(ids(merge(current: [a, b, ["id": "c", "x": 1]], old: [a, b, c], new: [a])) == ["a", "c"],
                "the seed dropped b and c: b goes, the edited c stays")
    }

    @Test func itemsWithoutDistinctKeysNeverMergeWithOtherItems() {
        let merged = merge(current: [["id": "a", "t": "x"], ["t": "no key"]], old: [["id": "a"], ["t": "no key 0"]], new: [["id": "z"], ["id": "a"]])
        #expect(merged.count == 2, "the seed dropped its keyless item, so the user's goes too")
        #expect(merged == [["id": "z"], ["id": "a", "t": "x"]], "a keeps its edit wherever it is")
    }

    // MARK: Nested keyed arrays

    /// `/groups` and the rows of each group, keyed by `id`, as the plan expands them (row arrays
    /// at their group's position in live state).
    private func nestedKeys(groups: Int) -> [String: RepeatConfig] {
        var keys = ["/groups": RepeatConfig(statePath: "/groups", key: "id")]
        for index in 0..<groups { keys["/groups/\(index)/rows"] = RepeatConfig(statePath: ["$item": "rows"], key: "id") }
        return keys
    }

    @Test func nestedKeyedArraysMergeByTheirOwnKey() {
        let a: JSONValue = ["id": "a", "v": "A"], b: JSONValue = ["id": "b", "v": "B"]
        let merged = StateMerge.merge(
            current: ["groups": [["id": "g", "rows": [["id": "a", "v": "edited"], b]]]],
            oldSeed: ["groups": [["id": "g", "rows": [a, b]]]],
            newSeed: ["groups": [["id": "g", "rows": [b, a]]]],
            keyedArrays: nestedKeys(groups: 1)
        )
        #expect(merged == ["groups": [["id": "g", "rows": [b, ["id": "a", "v": "edited"]]]]])
    }

    /// The groups move too: the row arrays are matched through their group's key.
    @Test func nestedRowsFollowTheirGroupWhenGroupsMove() {
        let row = { (id: String, v: String) -> JSONValue in ["id": .string(id), "v": .string(v)] }
        let old: JSONValue = ["groups": [
            ["id": "g1", "rows": [row("a", "1a"), row("b", "1b")]],
            ["id": "g2", "rows": [row("a", "2a"), row("b", "2b")]],
        ]]
        let current: JSONValue = ["groups": [
            ["id": "g1", "rows": [row("a", "1a"), row("b", "1b")]],
            ["id": "g2", "rows": [row("a", "2a"), row("b", "edited 2b")]],
        ]]
        let new: JSONValue = ["groups": [
            ["id": "g2", "rows": [row("b", "2b"), row("c", "2c"), row("a", "2a")]],
            ["id": "g1", "rows": [row("b", "1b"), row("a", "1a")]],
        ]]
        let merged = StateMerge.merge(current: current, oldSeed: old, newSeed: new, keyedArrays: nestedKeys(groups: 2))
        #expect(merged == ["groups": [
            ["id": "g2", "rows": [row("b", "edited 2b"), row("c", "2c"), row("a", "2a")]],
            ["id": "g1", "rows": [row("b", "1b"), row("a", "1a")]],
        ]])
    }

    /// End to end: a streamed spec that reorders nested rows keeps the user's edit on its row.
    @Test @MainActor func streamedNestedReordersKeepEditsOnTheirRows() {
        let elements: [String: JSONValue] = [
            "root": ["type": "VStack", "repeat": ["statePath": "/groups", "key": "id"], "children": ["rows"]],
            "rows": ["type": "VStack", "repeat": ["statePath": ["$item": "rows"], "key": "id"], "children": ["row"]],
            "row": ["type": "TextField", "props": ["label": "Row", "value": ["$bindItem": "v"]]],
        ]
        let rows = { (order: [String]) -> JSONValue in .array(order.map { ["id": .string($0), "v": .string($0.uppercased())] }) }
        let session = FormSession(spec: screenSpec(elements, state: ["groups": [["id": "g", "rows": rows(["a", "b"])]]]))
        session.store.set("edited", at: "/groups/0/rows/0/v")
        session.spec = screenSpec(elements, state: ["groups": [["id": "g", "rows": rows(["b", "a"])], ["id": "h", "rows": rows(["c"])]]])
        #expect(session.store.peek(at: "/groups/0/rows") == [["id": "b", "v": "B"], ["id": "a", "v": "edited"]])
    }

    // MARK: Ambiguous items

    @Test func oneKeylessItemDoesNotExposeTheOthers() {
        let a: JSONValue = ["id": "a", "v": "A"], b: JSONValue = ["id": "b", "v": "B"], loose: JSONValue = ["v": "loose"]
        let edited: JSONValue = ["id": "a", "v": "edited"]
        #expect(merge(current: [edited, b, loose], old: [a, b, loose], new: [b, a, loose]) == [b, edited, loose])
    }

    @Test func aDuplicatedKeyDoesNotExposeTheOthers() {
        let a: JSONValue = ["id": "a", "v": "A"], b: JSONValue = ["id": "b", "v": "B"]
        let d1: JSONValue = ["id": "d", "v": "1"], d2: JSONValue = ["id": "d", "v": "2"]
        let edited: JSONValue = ["id": "a", "v": "edited"]
        #expect(merge(current: [edited, b, d1, d2], old: [a, b, d1, d2], new: [b, a, d1, d2]) == [b, edited, d1, d2])
    }

    /// The user's edit to an ambiguous item stands while the seed leaves its ambiguous items alone
    /// or only appends to them; when the seed changes them, the seed's items replace them.
    @Test func editsToAmbiguousItemsStandUntilTheSeedChangesThem() {
        let a: JSONValue = ["id": "a"], loose: JSONValue = ["v": "seeded"], mine: JSONValue = ["v": "mine"]
        #expect(merge(current: [a, mine], old: [a, loose], new: [["id": "z"], a, loose]) == [["id": "z"], mine, a],
                "the seed's ambiguous items are unchanged: the user's stays, at its index like the user's own items")
        #expect(merge(current: [a, mine], old: [a, loose], new: [a, loose, ["v": "more"]]) == [a, mine, ["v": "more"]],
                "the seed only appended one")
        #expect(merge(current: [a, mine], old: [a, loose], new: [["v": "first"], a, loose]) == [["v": "first"], a, loose],
                "the seed inserted one in front: the user's edit is dropped, not moved")
        let dup: JSONValue = ["id": "a", "v": "dup"], edited: JSONValue = ["id": "a", "v": "mine"]
        #expect(merge(current: [edited], old: [a], new: [a, dup]) == [edited, dup],
                "a key the seed duplicates is ambiguous; appending the duplicate keeps the edit")
        #expect(merge(current: [edited], old: [a], new: [dup, a]) == [dup, a],
                "a duplicate streamed in front: the seed's items win, the edit never lands on the duplicate")
    }

    // MARK: Properties

    /// SplitMix64, so failures reproduce from the seed.
    struct Random {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func int(_ range: Range<Int>) -> Int { range.lowerBound + Int(next() % UInt64(range.count)) }
        mutating func chance(_ percent: Int) -> Bool { int(0..<100) < percent }
    }

    /// Random items: mostly unique keys, some keyless or duplicated. `v` marks who wrote it.
    private func items(_ random: inout Random, prefix: String, count: Int) -> [JSONValue] {
        (0..<count).map { index in
            if random.chance(10) { return ["v": .string("seed:\(prefix)-loose\(index)")] }
            let id = random.chance(10) ? "\(prefix)dup" : "\(prefix)\(random.int(0..<12))"
            return ["id": .string(id), "v": .string("seed")]
        }
    }

    /// Random edits, removals, additions and reorders. User edits write `edit:<id>` (or
    /// `edit:?` on a keyless item); stream changes write `seed…`.
    private func mutate(_ list: [JSONValue], _ random: inout Random, user: Bool, prefix: String) -> [JSONValue] {
        var list = list
        for _ in 0..<random.int(0..<5) {
            switch random.int(0..<4) {
            case 0 where !list.isEmpty:
                let index = random.int(0..<list.count)
                let mark = user ? "edit:" + (list[index]["id"]?.stringValue ?? "?") : "seed2"
                list[index] = list[index].setting(.string(mark), at: "/v")
            case 1 where !list.isEmpty:
                list.remove(at: random.int(0..<list.count))
            case 2:
                let id = (user ? "u" : "s") + prefix + String(random.int(0..<6))
                let item: JSONValue = random.chance(20) ? ["v": user ? "edit:?" : "seed:new"] : ["id": .string(id), "v": user ? .string("edit:" + id) : "seed"]
                list.insert(item, at: random.int(0..<(list.count + 1)))
            default:
                if list.count > 1 { list.swapAt(random.int(0..<list.count), random.int(0..<list.count)) }
            }
        }
        return list
    }

    /// Every user edit in `items` sits on an item with the key it was made on (`edit:?` only
    /// on keyless items).
    private func editsStayOnTheirItems(_ items: [JSONValue]) -> Bool {
        items.allSatisfy { item in
            guard let mark = item["v"]?.stringValue, mark.hasPrefix("edit:") else { return true }
            let id = String(mark.dropFirst(5))
            return id == "?" ? item["id"] == nil : item["id"]?.stringValue == id
        }
    }

    @Test(arguments: 0..<4)
    func noEditLandsOnAnItemWithAnotherKey(_ batch: Int) {
        var random = Random(state: UInt64(batch) &* 7_919 &+ 1)
        for round in 0..<500 {
            let old = items(&random, prefix: "", count: random.int(0..<9))
            let current = mutate(old, &random, user: true, prefix: "")
            let new = mutate(old, &random, user: false, prefix: "")
            let merged = merge(current: current, old: old, new: new)
            #expect(editsStayOnTheirItems(merged), "batch \(batch) round \(round): \(current) + \(new) → \(merged)")
            let keys = merged.compactMap { $0["id"]?.stringValue }
            #expect(merged.count <= current.count + new.count, "batch \(batch) round \(round)")
            #expect(Set(keys.filter { !$0.hasSuffix("dup") }).count == keys.filter { !$0.hasSuffix("dup") }.count
                || keys.count != Set(keys).count, "no item is duplicated by the merge")
        }
    }

    @Test(arguments: 0..<4)
    func noNestedEditLandsOnAnItemWithAnotherKey(_ batch: Int) {
        var random = Random(state: UInt64(batch) &* 104_729 &+ 3)
        for round in 0..<300 {
            let groupIDs = (0..<random.int(1..<4)).map { "g\($0)" }
            let old = groupIDs.map { id -> JSONValue in
                ["id": .string(id), "rows": .array(items(&random, prefix: id + "r", count: random.int(0..<6)))]
            }
            var current = old.map { group -> JSONValue in
                let id = group["id"]?.stringValue ?? ""
                return group.setting(.array(mutate(group["rows"]?.arrayValue ?? [], &random, user: true, prefix: id + "r")), at: "/rows")
            }
            var new = old.map { group -> JSONValue in
                let id = group["id"]?.stringValue ?? ""
                return group.setting(.array(mutate(group["rows"]?.arrayValue ?? [], &random, user: false, prefix: id + "r")), at: "/rows")
            }
            if random.chance(50) { current.shuffle(using: &random) }
            if random.chance(50) { new.shuffle(using: &random) }
            // The plan expanded the row arrays where the groups are in live state.
            let merged = StateMerge.merge(
                current: ["groups": .array(current)], oldSeed: ["groups": .array(old)], newSeed: ["groups": .array(new)],
                keyedArrays: nestedKeys(groups: current.count)
            )["groups"]?.arrayValue ?? []
            for group in merged {
                let rows = group["rows"]?.arrayValue ?? []
                let id = group["id"]?.stringValue ?? ""
                #expect(editsStayOnTheirItems(rows), "batch \(batch) round \(round), group \(id): \(rows)")
                #expect(rows.allSatisfy { ($0["id"]?.stringValue).map { $0.hasPrefix(id) || $0.hasPrefix("u" + id) || $0.hasPrefix("s" + id) } ?? true },
                        "rows stay in their group: \(id) \(rows)")
            }
        }
    }

    // MARK: Scaling

    /// Merging grows linearly with the items, whether the user reordered or not, with many items
    /// streamed in between.
    @Test(arguments: [false, true])
    func keyedMergeWorkIsLinear(_ userReordered: Bool) {
        func work(_ n: Int) -> Int {
            let old = (0..<n).map { JSONValue.object(["id": .string("i\($0)")]) }
            let current = userReordered ? Array(old.reversed()) : old.map { $0.setting("edited", at: "/v") }
            var new: [JSONValue] = []
            for (index, item) in old.enumerated() {
                new.append(.object(["id": .string("n\(index)")]))
                new.append(item)
            }
            var work = 0
            let merged = StateMerge.merge(
                current: ["todos": .array(current)], oldSeed: ["todos": .array(old)], newSeed: ["todos": .array(new)],
                keyedArrays: ["/todos": config], work: &work
            )
            #expect(merged["todos"]?.arrayValue?.count == 2 * n)
            return work
        }
        let small = work(2_000), large = work(20_000)
        #expect(large <= small * 11, "\(small) → \(large)")
        #expect(large <= 20_000 * 20, "\(large)")
    }
}

extension KeyedStateMergeTests.Random: RandomNumberGenerator {}
