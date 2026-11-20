import Foundation

/// Merges newly streamed `spec.state` into live state without clobbering user edits.
///
/// Policy, applied recursively:
/// - A value the user has not changed (still equal to what was last seeded) takes the
///   new seed wholesale.
/// - Objects merge key by key; keys only present in live state are kept.
/// - Arrays merge by index: positions that were seeded before merge recursively; seed
///   items beyond the previously seeded length (newly streamed appends) are appended
///   after the live items, so items the user added or removed are respected.
/// - Arrays the spec's `repeat` elements expand (``RepeatDeclarations``, worked out from the
///   element graph, never from what renders) merge by their key, at any depth: an item merges
///   with the seeded item of the same key wherever it moved, so an item streamed in front of one
///   the user edited doesn't take the edit, and the arrays inside an item merge by their own key
///   too. A repeated array without a usable key (no `repeat.key`, or repeats disagreeing on it)
///   has only ambiguous items (below). Items the seed adds appear at their seeded position; items the seed drops go unless
///   the user edited them; items the user added or removed stay that way. The new seed's order
///   applies unless the user reordered the items.
/// - Within a keyed array, an item whose identity is ambiguous (no usable key, or a key that
///   appears more than once in the live state, the old seed or the new seed) is never merged
///   with another item: the user's ambiguous items are kept when the seed left its ambiguous
///   items unchanged or only appended to them; otherwise the seed's ambiguous items replace
///   them (the user's edits to ambiguous items are dropped, never moved onto another item).
///   Unambiguous items merge by key either way.
/// - Any other edited value keeps the user's version.
///
/// Time is linear in the size of the three documents.
enum StateMerge {
    static func merge(
        current: JSONValue?, oldSeed: JSONValue?, newSeed: JSONValue, declarations: RepeatDeclarations = RepeatDeclarations()
    ) -> JSONValue {
        var work = 0
        return merge(current: current, oldSeed: oldSeed, newSeed: newSeed, declarations: declarations, work: &work)
    }

    /// The merge with the arrays at `keyedArrays` (pointers from the state root) repeated with their
    /// configs' keys.
    static func merge(
        current: JSONValue?, oldSeed: JSONValue?, newSeed: JSONValue, keyedArrays: [String: RepeatConfig]
    ) -> JSONValue {
        merge(current: current, oldSeed: oldSeed, newSeed: newSeed, declarations: RepeatDeclarations(keyedArrays: keyedArrays))
    }

    static func merge(
        current: JSONValue?, oldSeed: JSONValue?, newSeed: JSONValue, keyedArrays: [String: RepeatConfig], work: inout Int
    ) -> JSONValue {
        merge(
            current: current, oldSeed: oldSeed, newSeed: newSeed, declarations: RepeatDeclarations(keyedArrays: keyedArrays),
            work: &work
        )
    }

    /// The merge, counting the items and order slots it handled in `work` (test instrumentation).
    static func merge(
        current: JSONValue?, oldSeed: JSONValue?, newSeed: JSONValue, declarations: RepeatDeclarations, work: inout Int
    ) -> JSONValue {
        var replaced: [String: Set<String?>] = [:]
        return merge(current: current, oldSeed: oldSeed, newSeed: newSeed, declarations: declarations, work: &work, replaced: &replaced)
    }

    /// The merge, reporting in `replaced` the live items of repeated arrays it did not keep because
    /// their identity was ambiguous and the seed replaced them: by array pointer (in live state),
    /// their keys (`nil` for items without a usable key). Whatever acted for those items is done:
    /// another item may now have their key.
    static func merge(
        current: JSONValue?, oldSeed: JSONValue?, newSeed: JSONValue, declarations: RepeatDeclarations, work: inout Int,
        replaced: inout [String: Set<String?>]
    ) -> JSONValue {
        var merger = Merger(declarations: declarations)
        let merged = merger.merge(current: current, oldSeed: oldSeed, newSeed: newSeed, at: RepeatDeclarations.root, pointer: "")
        work += merger.work
        replaced.merge(merger.replaced) { $0.union($1) }
        return merged
    }

    private struct Merger {
        let declarations: RepeatDeclarations
        var work = 0
        var replaced: [String: Set<String?>] = [:]

        /// `nodes` are the value's locations among the declarations, `pointer` its location in the
        /// live state (items by their live index).
        mutating func merge(
            current: JSONValue?, oldSeed: JSONValue?, newSeed: JSONValue, at nodes: [Int], pointer: String
        ) -> JSONValue {
            guard let current, current != oldSeed else { return newSeed }
            switch (current, newSeed) {
            case let (.object(currentMembers), .object(seedMembers)):
                var result = currentMembers
                for (key, seedValue) in seedMembers {
                    result[key] = merge(
                        current: currentMembers[key], oldSeed: oldSeed?[key], newSeed: seedValue,
                        at: declarations.member(key, of: nodes), pointer: pointer + "/" + JSONPointer.escape(key)
                    )
                }
                return .object(result)
            case let (.array(currentItems), .array(seedItems)):
                if let keying = declarations.keying(at: nodes) {
                    let key: String? = if case .key(let key) = keying { key } else { nil }
                    return .array(mergeByKey(
                        current: currentItems, oldSeed: oldSeed?.arrayValue ?? [], newSeed: seedItems,
                        config: RepeatConfig(statePath: .null, key: key), at: nodes, pointer: pointer
                    ))
                }
                let seededCount = oldSeed?.arrayValue?.count ?? 0
                var result: [JSONValue] = []
                result.reserveCapacity(currentItems.count)
                for (index, item) in currentItems.enumerated() {
                    work += 1
                    result.append(index < seededCount && index < seedItems.count
                        ? merge(
                            current: item, oldSeed: oldSeed?[index], newSeed: seedItems[index],
                            at: declarations.item(index, of: nodes), pointer: pointer + "/\(index)"
                        )
                        : item)
                }
                if seedItems.count > seededCount {
                    result += seedItems[seededCount...]
                }
                return .array(result)
            default:
                return current
            }
        }

        /// One place in the merged order.
        private enum Slot {
            /// The item with an unambiguous key (merged, kept or added).
            case key(String)
            /// The user's ambiguous item at this index of the live array.
            case live(Int)
            /// The seed's ambiguous item at this index of the new seed.
            case seed(Int)
        }

        /// The items of one version of the array, split by whether their identity is unambiguous.
        private struct Version {
            /// Unambiguous keys in order, with the index of their item.
            var keys: [(key: String, index: Int)] = []
            var byKey: [String: JSONValue] = [:]
            /// Indices of items whose identity is ambiguous.
            var ambiguous: [Int] = []
        }

        private mutating func mergeByKey(
            current: [JSONValue], oldSeed: [JSONValue], newSeed: [JSONValue], config: RepeatConfig, at nodes: [Int],
            pointer: String
        ) -> [JSONValue] {
            // A key is ambiguous when any version lists it twice.
            var ambiguousKeys: Set<String> = []
            for items in [current, oldSeed, newSeed] {
                var seen: Set<String> = []
                for item in items {
                    work += 1
                    if let key = config.identityKey(of: item), !seen.insert(key).inserted { ambiguousKeys.insert(key) }
                }
            }
            func version(_ items: [JSONValue]) -> Version {
                var version = Version()
                for (index, item) in items.enumerated() {
                    if let key = config.identityKey(of: item), !ambiguousKeys.contains(key) {
                        version.keys.append((key, index))
                        version.byKey[key] = item
                    } else {
                        version.ambiguous.append(index)
                    }
                }
                return version
            }
            let live = version(current), old = version(oldSeed), new = version(newSeed)

            // Ambiguous items: the user's stand while the seed's are unchanged or only appended to;
            // otherwise the seed's replace them.
            let oldAmbiguous = old.ambiguous.map { oldSeed[$0] }
            let newAmbiguous = new.ambiguous.map { newSeed[$0] }
            work += oldAmbiguous.count + newAmbiguous.count
            let keepsLiveAmbiguous = newAmbiguous.count >= oldAmbiguous.count
                && zip(oldAmbiguous, newAmbiguous).allSatisfy { $0 == $1 }
            let seedAmbiguous = keepsLiveAmbiguous ? Array(new.ambiguous.dropFirst(oldAmbiguous.count)) : new.ambiguous
            let liveAmbiguous = keepsLiveAmbiguous ? live.ambiguous : []
            if !keepsLiveAmbiguous, !live.ambiguous.isEmpty {
                replaced[pointer, default: []].formUnion(live.ambiguous.map { config.identityKey(of: current[$0]) })
            }

            // Items the user kept (or added), merged with the new seed; seed-dropped items go unless edited.
            var kept: [String: JSONValue] = [:]
            for (key, index) in live.keys {
                work += 1
                let item = current[index]
                switch (old.byKey[key], new.byKey[key]) {
                case let (oldItem, newItem?):
                    kept[key] = merge(
                        current: item, oldSeed: oldItem, newSeed: newItem, at: declarations.item(index, of: nodes),
                        pointer: pointer + "/\(index)"
                    )
                case (let oldItem?, nil):
                    if item != oldItem { kept[key] = item }
                case (nil, nil):
                    kept[key] = item
                }
            }

            // The user reordered when the seeded items they kept are in a different order.
            let userOrder = live.keys.lazy.map(\.key).filter { old.byKey[$0] != nil }
            let seededOrder = old.keys.lazy.map(\.key).filter { live.byKey[$0] != nil }
            work += live.keys.count + old.keys.count
            // The seed's new items (unambiguous keys nobody had, and its ambiguous items taken),
            // with their index in the new seed, in seed order.
            var added: [(index: Int, slot: Slot)] = []
            var ambiguousIndex = 0
            for (key, index) in new.keys {
                while ambiguousIndex < seedAmbiguous.count, seedAmbiguous[ambiguousIndex] < index {
                    added.append((seedAmbiguous[ambiguousIndex], .seed(seedAmbiguous[ambiguousIndex])))
                    ambiguousIndex += 1
                }
                if old.byKey[key] == nil, live.byKey[key] == nil { added.append((index, .key(key))) }
            }
            added += seedAmbiguous[ambiguousIndex...].map { ($0, .seed($0)) }
            work += added.count
            // The user's items in live order, with their index in the live array.
            var mine: [(index: Int, slot: Slot)] = []
            ambiguousIndex = 0
            for (key, index) in live.keys {
                while ambiguousIndex < liveAmbiguous.count, liveAmbiguous[ambiguousIndex] < index {
                    mine.append((liveAmbiguous[ambiguousIndex], .live(liveAmbiguous[ambiguousIndex])))
                    ambiguousIndex += 1
                }
                if kept[key] != nil { mine.append((index, .key(key))) }
            }
            mine += liveAmbiguous[ambiguousIndex...].map { ($0, .live($0)) }
            work += mine.count

            var base: [Slot] = []
            var inserts: [(index: Int, slot: Slot)] = []
            var tail: [Slot] = []
            if userOrder.elementsEqual(seededOrder) {
                // The new seed's order (merged and added items), with the user's own items where
                // they put them, and the edited items the seed dropped at the end.
                var addedIndex = 0
                for (key, index) in new.keys {
                    while addedIndex < added.count, added[addedIndex].index < index {
                        base.append(added[addedIndex].slot)
                        addedIndex += 1
                    }
                    if addedIndex < added.count, added[addedIndex].index == index {
                        base.append(added[addedIndex].slot)
                        addedIndex += 1
                    } else if kept[key] != nil {
                        base.append(.key(key))
                    }
                }
                base += added[addedIndex...].map(\.slot)
                for (index, slot) in mine {
                    guard case .key(let key) = slot else {
                        inserts.append((index, slot))
                        continue
                    }
                    if new.byKey[key] != nil { continue }
                    if old.byKey[key] == nil { inserts.append((index, slot)) } else { tail.append(slot) }
                }
            } else {
                // The user's order, with the seed's new items at their seeded positions.
                base = mine.map(\.slot)
                inserts = added
            }

            // Interleave in one pass: each insert lands at its index, or at the end when the
            // order is shorter (as `insert(at: min(index, count))` in increasing index order).
            var order: [Slot] = []
            order.reserveCapacity(base.count + inserts.count + tail.count)
            var next = base.makeIterator()
            var pending = next.next()
            for (index, slot) in inserts {
                while order.count < index, let slot = pending {
                    work += 1
                    order.append(slot)
                    pending = next.next()
                }
                work += 1
                order.append(slot)
            }
            while let slot = pending {
                work += 1
                order.append(slot)
                pending = next.next()
            }
            order += tail
            work += tail.count
            return order.map { slot in
                switch slot {
                case .key(let key): kept[key] ?? new.byKey[key] ?? .null
                case .live(let index): current[index]
                case .seed(let index): newSeed[index]
                }
            }
        }
    }
}
