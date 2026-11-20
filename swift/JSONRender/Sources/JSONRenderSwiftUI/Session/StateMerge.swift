import Foundation

/// Merges newly streamed `spec.state` into live state without clobbering user edits, except in
/// lists that the stream changes.
///
/// Two steps. First the ordinary merge (``merge(current:oldSeed:newSeed:)``), recursively:
/// - A value the user has not changed (still equal to what was last seeded) takes the new seed
///   wholesale.
/// - Objects merge key by key; keys only present in live state are kept.
/// - Arrays merge by index: positions that were seeded before merge recursively; seed items beyond
///   the previously seeded length (newly streamed appends) are appended after the live items, so
///   items the user added or removed are respected.
/// - Any other edited value keeps the user's version.
///
/// Then the list rule has the last word, at every outermost array a `repeat` expands
/// (``RepeatDeclarations``; the arrays inside its items go with it), comparing the old seed with
/// the new seed there:
/// - **Unchanged** (equal, both absent included): the result there is exactly the live value,
///   absent included (a list the user deleted is never brought back).
/// - **Changed** in any way (any value at any depth, appearing, disappearing, another type, its
///   container gone or of another type): the result there is exactly the new seed's value, with
///   containers created or removed as the new seed has them, and the location is reported in
///   ``Result/streamed`` so everything that acted for its items ends.
///
/// Arrays no repeat expands pair their items by position, which never proves that an item is the
/// same one (the user may have removed one and added another). So when a list inside such an array
/// changed, or an unchanged list there can't be put back where the live state has it, the stream
/// wins the whole outermost such array: the result there is the new seed's, reported in
/// ``Result/streamed``.
///
/// When the declarations are not worked out (``RepeatDeclarations/isComplete`` is `false`), every
/// outermost array either seed has counts as a changed list, even when the seeds are equal.
///
/// Time is linear in the size of the three documents.
enum StateMerge {
    struct Result {
        var state: JSONValue
        /// Where the stream won (pointers from the state root, outermost only, in no particular
        /// order): a changed list, or the outermost undeclared array around one.
        var streamed: [String]
    }

    /// The ordinary merge (no lists).
    static func merge(current: JSONValue?, oldSeed: JSONValue?, newSeed: JSONValue) -> JSONValue {
        guard let current, current != oldSeed else { return newSeed }
        switch (current, newSeed) {
        case let (.object(currentMembers), .object(seedMembers)):
            var result = currentMembers
            for (key, seedValue) in seedMembers {
                result[key] = merge(current: currentMembers[key], oldSeed: oldSeed?[key], newSeed: seedValue)
            }
            return .object(result)
        case let (.array(currentItems), .array(seedItems)):
            let seededCount = oldSeed?.arrayValue?.count ?? 0
            var result = currentItems.enumerated().map { index, item in
                index < seededCount && index < seedItems.count
                    ? merge(current: item, oldSeed: oldSeed?[index], newSeed: seedItems[index])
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

    /// The merge with the arrays at `repeated` (pointers from the state root) expanded by a repeat.
    static func merge(current: JSONValue?, oldSeed: JSONValue?, newSeed: JSONValue, repeated: [String]) -> JSONValue {
        merge(current: current, oldSeed: oldSeed, newSeed: newSeed, declarations: RepeatDeclarations(arrays: repeated)).state
    }

    /// The merge with the lists `declarations` work out.
    static func merge(current: JSONValue?, oldSeed: JSONValue?, newSeed: JSONValue, declarations: RepeatDeclarations) -> Result {
        let live = current ?? .object([:])
        let old = oldSeed ?? .object([:])
        // Equal seeds merge nothing (as a session never merged them).
        var result = old == newSeed ? live : merge(current: live, oldSeed: oldSeed, newSeed: newSeed)
        let lists: [(tokens: [String], changed: Bool)] = declarations.isComplete
            ? declarations.outermostArrays.map { ($0, old.value(at: JSONPointer.pointer($0)) != newSeed.value(at: JSONPointer.pointer($0))) }
            : Array(Set(outermostArrays(in: old) + outermostArrays(in: newSeed))).map { ($0, true) }

        var claims: [[String]] = []
        var kept: [[String]] = []
        for list in lists {
            let anchor = arrayAnchor(of: list.tokens, in: [live, old, newSeed])
            if list.changed {
                claims.append(anchor ?? list.tokens)
                continue
            }
            let pointer = JSONPointer.pointer(list.tokens)
            guard result.value(at: pointer) != live.value(at: pointer) else { continue }
            if let anchor, !aligned(list.tokens, result: result, live: live) {
                claims.append(anchor)
            } else {
                kept.append(list.tokens)
            }
        }
        for tokens in kept {
            var node: JSONValue? = result
            if place(live.value(at: JSONPointer.pointer(tokens)), at: tokens[...], in: &node), let node {
                result = node
            } else {
                claims.append(arrayAnchor(of: tokens, in: [live, old, newSeed]) ?? tokens)
            }
        }
        let outermost = claims.filter { claim in
            !claims.contains { other in other.count < claim.count && claim.starts(with: other) }
        }
        var streamed: Set<[String]> = []
        for tokens in outermost where streamed.insert(tokens).inserted {
            var node: JSONValue? = result
            // Only objects lead to a claim (an array on the way would be the claim), so this
            // always succeeds.
            if place(newSeed.value(at: JSONPointer.pointer(tokens)), at: tokens[...], in: &node), let node { result = node }
        }
        return Result(state: result, streamed: streamed.map(JSONPointer.pointer))
    }

    // MARK: Locations

    /// The outermost arrays in `value`, as tokens from its root.
    static func outermostArrays(in value: JSONValue, at tokens: [String] = []) -> [[String]] {
        switch value {
        case .array: return [tokens]
        case .object(let members): return members.flatMap { outermostArrays(in: $1, at: tokens + [$0]) }
        default: return []
        }
    }

    /// The outermost location strictly above `tokens` (the root aside) where one of `documents`
    /// holds an array: where a list's position is only known by index.
    private static func arrayAnchor(of tokens: [String], in documents: [JSONValue]) -> [String]? {
        for depth in tokens.indices.dropFirst() {
            let pointer = JSONPointer.pointer(Array(tokens[..<depth]))
            if documents.contains(where: { $0.value(at: pointer)?.arrayValue != nil }) { return Array(tokens[..<depth]) }
        }
        return nil
    }

    /// Whether `result` keeps every array on the way to `tokens` exactly where `live` has it: the
    /// same length as live's (so no streamed item was appended among them), or nothing of the
    /// user's there.
    private static func aligned(_ tokens: [String], result: JSONValue, live: JSONValue) -> Bool {
        for depth in tokens.indices.dropFirst() {
            let pointer = JSONPointer.pointer(Array(tokens[..<depth]))
            guard let items = result.value(at: pointer)?.arrayValue else { continue }
            switch live.value(at: pointer) {
            case nil: continue
            case .array(let liveItems)?: if liveItems.count != items.count { return false }
            default: return false
            }
        }
        return true
    }

    /// Writes `value` (`nil` removes it) at `tokens` below `node`, entering objects (or creating
    /// them where `value` needs one) and arrays at an existing index only. Returns `false` when the
    /// value can't be put exactly there (removing an array item would move the others).
    private static func place(_ value: JSONValue?, at tokens: ArraySlice<String>, in node: inout JSONValue?) -> Bool {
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
            // Nothing to remove below a scalar or an absent value; a value needs an object here.
            guard value != nil else { return true }
            var child: JSONValue?
            guard place(value, at: rest, in: &child), let child else { return false }
            node = .object([token: child])
            return true
        }
    }
}
