import Foundation

/// Merges newly streamed `spec.state` into live state without clobbering user edits, except in
/// lists that the stream changes.
///
/// Arrays a `repeat` expands (``RepeatDeclarations``: worked out from the element graph, never
/// from what renders; only the outermost such array on a path counts, the arrays inside its items
/// go with it) are never merged item by item:
/// - **Live wins** when the array's seed is unchanged (equal in the old and the new seed, both
///   absent included): the live array stays exactly as it is, with the user's edits and whatever
///   actions inserted, removed or reordered.
/// - **Stream wins** when the seed changed in any way (any value at any depth, the array appearing,
///   disappearing or changing type): the live array is replaced by the streamed one (removed when
///   the seed dropped it), and its pointer is reported in `replaced`, so everything that acted for
///   its items ends with them (``FormSession``).
///
/// When the declarations are not worked out (``RepeatDeclarations/isComplete`` is `false`), every
/// array counts as repeated, and every array either seed has counts as changed: stream wins.
///
/// Everything else merges as it always has, recursively:
/// - A value the user has not changed (still equal to what was last seeded) takes the new seed
///   wholesale.
/// - Objects merge key by key; keys only present in live state are kept.
/// - Arrays no repeat expands merge by index: positions that were seeded before merge recursively;
///   seed items beyond the previously seeded length (newly streamed appends) are appended after the
///   live items, so items the user added or removed are respected.
/// - Any other edited value keeps the user's version.
///
/// Time is linear in the size of the three documents.
enum StateMerge {
    static func merge(
        current: JSONValue?, oldSeed: JSONValue?, newSeed: JSONValue, declarations: RepeatDeclarations = RepeatDeclarations()
    ) -> JSONValue {
        var replaced: [String] = []
        return merge(current: current, oldSeed: oldSeed, newSeed: newSeed, declarations: declarations, replaced: &replaced)
    }

    /// The merge with the arrays at `repeated` (pointers from the state root) expanded by a repeat.
    static func merge(current: JSONValue?, oldSeed: JSONValue?, newSeed: JSONValue, repeated: [String]) -> JSONValue {
        merge(current: current, oldSeed: oldSeed, newSeed: newSeed, declarations: RepeatDeclarations(arrays: repeated))
    }

    /// The merge, listing in `replaced` the live pointers of the repeated arrays the stream won
    /// (outermost only, in no particular order).
    static func merge(
        current: JSONValue?, oldSeed: JSONValue?, newSeed: JSONValue, declarations: RepeatDeclarations,
        replaced: inout [String]
    ) -> JSONValue {
        var merger = Merger(declarations: declarations)
        let merged = merger.merge(current: current, oldSeed: oldSeed, newSeed: newSeed, at: RepeatDeclarations.root, pointer: "")
        replaced += merger.replaced
        return merged ?? .object([:])
    }

    private struct Merger {
        let declarations: RepeatDeclarations
        var replaced: [String] = []

        /// Whether the value at `nodes` is a repeated array (any of its versions, when the
        /// declarations are not worked out).
        private func isRepeated(_ nodes: [Int], _ values: JSONValue?...) -> Bool {
            guard declarations.isComplete else {
                return values.contains { if case .array? = $0 { true } else { false } }
            }
            return declarations.isRepeated(nodes)
        }

        /// Whether a repeated array may sit at or below `nodes`.
        private func mayHoldRepeated(_ nodes: [Int]) -> Bool {
            !declarations.isComplete || !nodes.isEmpty
        }

        /// `nodes` are the value's locations among the declarations, `pointer` its location in the
        /// live state. `newSeed` is `nil` where the new seed dropped a value the old one had.
        mutating func merge(
            current: JSONValue?, oldSeed: JSONValue?, newSeed: JSONValue?, at nodes: [Int], pointer: String
        ) -> JSONValue? {
            if isRepeated(nodes, current, oldSeed, newSeed) {
                // Not worked out: any array a seed has may have been streamed over.
                let changed = declarations.isComplete ? oldSeed != newSeed : (oldSeed != nil || newSeed != nil)
                guard changed else { return current }
                replaced.append(pointer)
                return newSeed
            }
            guard let newSeed else { return dropped(current: current, oldSeed: oldSeed, at: nodes, pointer: pointer) }
            guard let current, current != oldSeed else {
                // The user didn't change it: the new seed, ending what acted in the repeated arrays
                // it changed.
                if mayHoldRepeated(nodes) { reportChanges(old: oldSeed, new: newSeed, at: nodes, pointer: pointer) }
                return newSeed
            }
            switch (current, newSeed) {
            case let (.object(currentMembers), .object(seedMembers)):
                var result = currentMembers
                for (key, seedValue) in seedMembers {
                    result[key] = merge(
                        current: currentMembers[key], oldSeed: oldSeed?[key], newSeed: seedValue,
                        at: declarations.member(key, of: nodes), pointer: pointer + "/" + JSONPointer.escape(key)
                    )
                }
                if mayHoldRepeated(nodes), case .object(let oldMembers)? = oldSeed {
                    for (key, oldValue) in oldMembers where seedMembers[key] == nil {
                        result[key] = merge(
                            current: currentMembers[key], oldSeed: oldValue, newSeed: nil,
                            at: declarations.member(key, of: nodes), pointer: pointer + "/" + JSONPointer.escape(key)
                        )
                    }
                }
                return .object(result)
            case let (.array(currentItems), .array(seedItems)):
                let seededCount = oldSeed?.arrayValue?.count ?? 0
                var result: [JSONValue] = []
                result.reserveCapacity(currentItems.count)
                for (index, item) in currentItems.enumerated() {
                    guard index < seededCount else {
                        result.append(item)
                        continue
                    }
                    let merged = merge(
                        current: item, oldSeed: oldSeed?[index], newSeed: index < seedItems.count ? seedItems[index] : nil,
                        at: declarations.item(index, of: nodes), pointer: pointer + "/\(index)"
                    )
                    result.append(merged ?? .null)
                }
                if seedItems.count > seededCount {
                    result += seedItems[seededCount...]
                }
                return .array(result)
            default:
                // Another type than the seed's: kept, except the repeated arrays the old seed had in
                // it, which the new seed no longer has there.
                return dropped(current: current, oldSeed: oldSeed, at: nodes, pointer: pointer)
            }
        }

        /// The live value where the new seed dropped what the old seed had: kept, except the
        /// repeated arrays in it the old seed had, which go (stream wins).
        private mutating func dropped(current: JSONValue?, oldSeed: JSONValue?, at nodes: [Int], pointer: String) -> JSONValue? {
            guard mayHoldRepeated(nodes) else { return current }
            switch (current, oldSeed) {
            case let (.object(currentMembers)?, .object(oldMembers)?):
                var result = currentMembers
                for (key, oldValue) in oldMembers {
                    result[key] = merge(
                        current: currentMembers[key], oldSeed: oldValue, newSeed: nil,
                        at: declarations.member(key, of: nodes), pointer: pointer + "/" + JSONPointer.escape(key)
                    )
                }
                return .object(result)
            case let (.array(currentItems)?, .array(oldItems)?):
                var result = currentItems
                for index in 0..<min(currentItems.count, oldItems.count) {
                    result[index] = merge(
                        current: currentItems[index], oldSeed: oldItems[index], newSeed: nil,
                        at: declarations.item(index, of: nodes), pointer: pointer + "/\(index)"
                    ) ?? .null
                }
                return .array(result)
            default:
                return current
            }
        }

        /// Reports the outermost repeated arrays that differ between `old` and `new` below a value
        /// the merge takes from the new seed as it is (the live value at `pointer` equals `old`).
        private mutating func reportChanges(old: JSONValue?, new: JSONValue?, at nodes: [Int], pointer: String) {
            if isRepeated(nodes, old, new) {
                let changed = declarations.isComplete ? old != new : (old != nil || new != nil)
                if changed { replaced.append(pointer) }
                return
            }
            guard old != new, mayHoldRepeated(nodes) else { return }
            let oldMembers = old?.objectValue ?? [:], newMembers = new?.objectValue ?? [:]
            for key in Set(oldMembers.keys).union(newMembers.keys) {
                let child = declarations.member(key, of: nodes)
                guard mayHoldRepeated(child) else { continue }
                reportChanges(old: oldMembers[key], new: newMembers[key], at: child, pointer: pointer + "/" + JSONPointer.escape(key))
            }
            let oldItems = old?.arrayValue ?? [], newItems = new?.arrayValue ?? []
            for index in 0..<max(oldItems.count, newItems.count) {
                let child = declarations.item(index, of: nodes)
                guard mayHoldRepeated(child) else { continue }
                reportChanges(
                    old: index < oldItems.count ? oldItems[index] : nil, new: index < newItems.count ? newItems[index] : nil,
                    at: child, pointer: pointer + "/\(index)"
                )
            }
        }
    }
}
