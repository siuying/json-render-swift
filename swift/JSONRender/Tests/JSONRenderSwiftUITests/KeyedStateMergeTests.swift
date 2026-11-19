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

    @Test func itemsWithoutDistinctKeysMergeByIndex() {
        let merged = merge(current: [["id": "a", "t": "x"], ["t": "no key"]], old: [["id": "a"], ["t": "no key 0"]], new: [["id": "z"], ["id": "a"]])
        #expect(merged.count == 2, "falls back to the index merge")
    }
}
