import Foundation
import Testing
@testable import JSONRenderSwiftUI

/// The indexes that find what a write can affect, against full scans: the store's observed slots
/// (every slot equals a fresh read after every write), and ``PointerIndex`` (never misses a pointer
/// ``PointerPath/relation(to:)`` relates to a write, which is what lifetimes and repeat sources
/// filter its results with).
@Suite("Pointer indexes against full scans")
@MainActor
struct PointerIndexTests {
    private typealias Random = IdentityPropertyTests.Random
    private static let tokens = ["a", "b", "0", "1", "2", "01", "1foo", " 1", "-", "-1", "12"]

    private static func randomPointer(_ random: inout Random, maxDepth: Int = 4) -> String {
        JSONPointer.pointer((0..<random.int(1..<(maxDepth + 1))).map { _ in random.pick(tokens)! })
    }

    /// Writing `/items/2` past the end of `/items` pads `/items/1` with `null`: an observed
    /// `/items/1` reads it.
    @Test func paddingAnArrayRefreshesItsObservedSlots() {
        let store = StateStore(initialState: ["items": ["a"]])
        #expect(store.value(at: "/items/1") == nil)
        store.set("c", at: "/items/2")
        #expect(store.peek(at: "/items/1") == .null)
        #expect(store.value(at: "/items/1") == .null)
    }

    /// A refused write (too far past the end, or at the root) changes nothing and notifies nothing.
    @Test func aRefusedWriteNotifiesNothing() {
        let store = StateStore(initialState: ["items": ["a"]])
        var changes = 0
        store.addObserver { _ in changes += 1 }
        store.set("x", at: "/items/10002")
        store.set("x", at: "")
        store.update([("/items/99999", "x"), ("/items/-1", "y")])
        #expect(changes == 0)
        #expect(store.peek(at: "") == ["items": ["a"]])
        store.update([("/items/99999", "x"), ("/items/1", "b")])
        #expect(changes == 1)
        #expect(store.peek(at: "/items") == ["a", "b"])
    }

    /// Seeded random documents, observed pointers and batches of writes (aliases, appends,
    /// padding, removals, container type changes): after every batch every observed slot equals a
    /// fresh read, a change is notified exactly when the document changed, and its pointers are
    /// the writes that were applied.
    @Test(arguments: 0..<300)
    func observedSlotsEqualAFullScan(_ seed: Int) {
        var random = Random(state: UInt64(seed) &* 0xD1B5_4A32 &+ 9)
        let store = StateStore(initialState: ["items": ["a", ["b": 1]], "a": ["0": "x", "1": ["y"]]])
        var observed: Set<String> = []
        var notified: [StateStore.Change] = []
        store.addObserver { notified.append($0) }
        for _ in 0..<60 {
            for _ in 0..<random.int(0..<4) {
                let pointer = random.chance(30) ? "/items/" + random.pick(Self.tokens)! : Self.randomPointer(&random)
                observed.insert(pointer)
                _ = store.value(at: pointer)
            }
            let before = store.peek(at: "") ?? [:]
            var writes: [(pointer: String, value: JSONValue?)] = []
            for _ in 0..<random.int(1..<4) {
                let pointer = random.chance(30) ? "/items/" + random.pick(Self.tokens)! : Self.randomPointer(&random)
                let value: JSONValue? = random.pick([nil, "v", 1, [], ["k": "w"], ["x"], .null])!
                writes.append((pointer, value))
            }
            notified = []
            store.update(writes)
            let after = store.peek(at: "") ?? [:]
            // The writes one after another; one of the value already there, or that leaves the
            // document as it was (refused), is not applied.
            var expected = before
            var applied: [String] = []
            for write in writes where expected.value(at: write.pointer) != write.value {
                let next = expected.setting(write.value, at: write.pointer)
                guard next != expected else { continue }
                expected = next
                applied.append(write.pointer)
            }
            #expect(after == expected, "seed \(seed)")
            #expect(notified.count == (applied.isEmpty ? 0 : 1), "seed \(seed) \(writes.map(\.pointer))")
            for change in notified {
                #expect(change.oldState == before && change.newState == after && change.pointers == applied, "seed \(seed)")
            }
            for pointer in observed {
                #expect(store.value(at: pointer) == store.peek(at: pointer), "seed \(seed): \(pointer) after \(writes.map(\.pointer))")
            }
        }
    }

    /// Seeded random filed pointers and writes: every pointer the relation ties to a write is
    /// among the index's results.
    @Test(arguments: 0..<300)
    func theIndexNeverMissesARelatedPointer(_ seed: Int) {
        var random = Random(state: UInt64(seed) &* 0x2545_F491 &+ 1)
        var index = PointerIndex<String>()
        var filed: [String] = []
        for _ in 0..<random.int(1..<30) {
            let pointer = Self.randomPointer(&random)
            filed.append(pointer)
            index.insert(pointer, at: pointer)
        }
        for _ in 0..<20 {
            let write = random.chance(10) ? "" : Self.randomPointer(&random)
            let found = index.related(to: [write])
            for pointer in filed where PointerPath(write).relation(to: PointerPath(pointer)) != .unrelated {
                #expect(found.contains(pointer), "seed \(seed): write \(write) misses \(pointer)")
            }
        }
    }
}
