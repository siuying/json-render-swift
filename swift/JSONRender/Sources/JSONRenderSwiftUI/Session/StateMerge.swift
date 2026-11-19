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
/// - Arrays a `repeat` expands with a `key` (``keyedArrays``) merge by that key instead, when
///   every item of the three versions has a distinct key: an item merges with the seeded item
///   of the same key wherever it moved, so an item streamed in front of one the user edited
///   doesn't take the edit. Items the seed adds appear at their seeded position; items the
///   seed drops go unless the user edited them; items the user added or removed stay that way.
///   The new seed's order applies unless the user reordered the items.
/// - Any other edited value keeps the user's version.
enum StateMerge {
    static func merge(
        current: JSONValue?, oldSeed: JSONValue?, newSeed: JSONValue, keyedArrays: [String: RepeatConfig] = [:]
    ) -> JSONValue {
        merge(current: current, oldSeed: oldSeed, newSeed: newSeed, at: "", keyedArrays: keyedArrays)
    }

    private static func merge(
        current: JSONValue?, oldSeed: JSONValue?, newSeed: JSONValue, at pointer: String, keyedArrays: [String: RepeatConfig]
    ) -> JSONValue {
        guard let current, current != oldSeed else { return newSeed }
        switch (current, newSeed) {
        case let (.object(currentMembers), .object(seedMembers)):
            var result = currentMembers
            for (key, seedValue) in seedMembers {
                result[key] = merge(
                    current: currentMembers[key], oldSeed: oldSeed?[key], newSeed: seedValue,
                    at: pointer + "/" + JSONPointer.escape(key), keyedArrays: keyedArrays
                )
            }
            return .object(result)
        case let (.array(currentItems), .array(seedItems)):
            if let config = keyedArrays[pointer],
               let merged = mergeByKey(current: currentItems, oldSeed: oldSeed?.arrayValue ?? [], newSeed: seedItems, config: config) {
                return .array(merged)
            }
            let seededCount = oldSeed?.arrayValue?.count ?? 0
            var result = currentItems.enumerated().map { index, item in
                index < seededCount && index < seedItems.count
                    ? merge(current: item, oldSeed: oldSeed?[index], newSeed: seedItems[index], at: pointer + "/\(index)", keyedArrays: [:])
                    : item
            }
            if seedItems.count > seededCount {
                result += seedItems[seededCount...]
            }
            return .array(result)
        default:
            return current
        }
    }

    /// The keyed merge of an array; `nil` when some item has no key or a duplicate one.
    private static func mergeByKey(
        current: [JSONValue], oldSeed: [JSONValue], newSeed: [JSONValue], config: RepeatConfig
    ) -> [JSONValue]? {
        func keyed(_ items: [JSONValue]) -> (keys: [String], byKey: [String: JSONValue])? {
            var keys: [String] = []
            var byKey: [String: JSONValue] = [:]
            for item in items {
                guard let key = config.identityKey(of: item), byKey[key] == nil else { return nil }
                keys.append(key)
                byKey[key] = item
            }
            return (keys, byKey)
        }
        guard let live = keyed(current), let old = keyed(oldSeed), let new = keyed(newSeed) else { return nil }
        let liveKeys = Set(live.keys), oldKeys = Set(old.keys), newKeys = Set(new.keys)

        // Items the user kept (or added), merged with the new seed; seed-dropped items go unless edited.
        var kept: [String: JSONValue] = [:]
        for key in live.keys {
            let item = live.byKey[key]!
            switch (old.byKey[key], new.byKey[key]) {
            case let (oldItem, newItem?):
                kept[key] = merge(current: item, oldSeed: oldItem, newSeed: newItem, at: "", keyedArrays: [:])
            case (let oldItem?, nil):
                if item != oldItem { kept[key] = item }
            case (nil, nil):
                kept[key] = item
            }
        }
        // Items the seed added (never seen by the user, so never removed by them).
        let added = new.keys.filter { !oldKeys.contains($0) && !liveKeys.contains($0) }
        let addedKeys = Set(added)

        // The user reordered when the seeded items they kept are in a different order.
        let userOrder = live.keys.filter(oldKeys.contains)
        let seededOrder = old.keys.filter(liveKeys.contains)
        var order: [String]
        if userOrder == seededOrder {
            // The new seed's order, with the user's own items where they put them.
            order = new.keys.filter { kept[$0] != nil || addedKeys.contains($0) }
            var placed = Set(order)
            for (index, key) in live.keys.enumerated() where !oldKeys.contains(key) && !newKeys.contains(key) {
                order.insert(key, at: min(index, order.count))
                placed.insert(key)
            }
            for key in live.keys where kept[key] != nil && !placed.contains(key) {
                order.append(key)
            }
        } else {
            // The user's order, with the seed's new items at their seeded positions.
            order = live.keys.filter { kept[$0] != nil }
            for key in added {
                order.insert(key, at: min(new.keys.firstIndex(of: key) ?? order.count, order.count))
            }
        }
        return order.map { kept[$0] ?? new.byKey[$0]! }
    }
}
