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
/// Then the list rule has the last word, at every outermost location a `repeat` expands
/// (``RepeatDeclarations``) where one of live state, the old seed or the new seed holds an array
/// (the arrays inside its items go with it; a declared location that is an object or absent in all
/// three is not a list, and the lists declared inside it are decided on their own), comparing the
/// old seed with the new seed there:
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
/// The list rule walks the declarations (a trie, ``RepeatDeclarations``) and the documents
/// together, once, and writes its decisions into the merged state in one more pass over the same
/// trie nodes, so its time grows with the declarations plus the documents, never their product.
/// The ordinary merge is linear in the size of the three documents.
enum StateMerge {
    struct Result {
        var state: JSONValue
        /// Where the stream won (pointers from the state root, outermost only, in no particular
        /// order): a changed list, or the outermost undeclared array around one.
        var streamed: [String]
        /// Declaration-trie nodes the list rule visited (instrumentation for the scaling tests).
        var steps = 0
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
        let merged = old == newSeed ? live : merge(current: live, oldSeed: oldSeed, newSeed: newSeed)
        // Undetermined declarations: every outermost array either seed has is a changed list.
        let lists = declarations.isComplete
            ? declarations
            : RepeatDeclarations(tokens: outermostArrays(in: old) + outermostArrays(in: newSeed))
        var walk = ListWalk(lists: lists, allChanged: !declarations.isComplete)
        walk.decide(node: 0, depth: 0, Documents(live: live, old: old, new: newSeed, result: merged), Above())
        var streamed: [String] = []
        var path: [String] = []
        let state = walk.apply(node: 0, value: merged, new: newSeed, path: &path, streamed: &streamed) ?? merged
        return Result(state: state, streamed: streamed, steps: walk.steps)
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

    /// One step down a document, as `getByPath` reads it.
    static func child(of value: JSONValue?, _ token: String) -> JSONValue? {
        switch value {
        case .array(let items)?:
            guard let index = JS.parseInt(token), items.indices.contains(index) else { return nil }
            return items[index]
        case .object(let members)?:
            return members[token]
        default:
            return nil
        }
    }

    /// The documents at one location.
    private struct Documents {
        var live: JSONValue?
        var old: JSONValue?
        var new: JSONValue?
        /// The ordinary merge's result.
        var result: JSONValue?

        func child(_ token: String) -> Documents {
            Documents(
                live: StateMerge.child(of: live, token), old: StateMerge.child(of: old, token),
                new: StateMerge.child(of: new, token), result: StateMerge.child(of: result, token)
            )
        }

        /// Whether one of the merge inputs holds an array here.
        var hasArray: Bool {
            live?.arrayValue != nil || old?.arrayValue != nil || new?.arrayValue != nil
        }
    }

    /// What the walk knows about the locations above a list (the root aside, for the first two).
    private struct Above {
        /// The outermost location above where a merge input holds an array (its trie node): where
        /// the list's position is only known by index.
        var anchor: Int?
        /// The result keeps every array above exactly where live state has it: the same length
        /// as live's (so no streamed item was appended among them), or nothing of the user's there.
        var aligned = true
        /// Whether live state's value can be put back exactly at the list (see ``Placing``).
        var placing = Placing.start
    }

    /// How putting a value back into the result at a location goes, from the root down: entering
    /// objects, creating them below a scalar or an absent value, entering arrays at an existing
    /// canonical index only.
    private enum Placing {
        /// Every step so far entered an existing object or array item; `inArray` when the last
        /// one was an array item (the value can't be removed there: the others would move).
        case open(inArray: Bool)
        /// A step went below a scalar or absent value: objects are created on the way.
        case creating
        /// A step needed an array item that isn't there: only removing (nothing to do) works.
        case blocked

        static let start = Placing.open(inArray: false)

        /// Whether `value` (`nil`: removal) can be put at the location.
        func allows(_ value: JSONValue?) -> Bool {
            switch self {
            case .open(let inArray): !(inArray && value == nil)
            case .creating: true
            case .blocked: value == nil
            }
        }

        /// The next step, entering `token` of the result's `value` here.
        func entering(_ token: String, of value: JSONValue?) -> Placing {
            guard case .open = self else { return self }
            switch value {
            case .array(let items)?:
                guard let index = Int(token), String(index) == token, items.indices.contains(index) else { return .blocked }
                return .open(inArray: true)
            case .object?:
                return .open(inArray: false)
            default:
                return .creating
            }
        }
    }

    /// The list rule over the declaration trie and the documents, walked together: each trie
    /// node (an object member below its parent, or an array index) is visited once, so the work
    /// grows with the declarations and the documents, never with their product.
    private struct ListWalk {
        enum Operation {
            /// The stream wins here: the new seed's value.
            case stream
            /// Live state's value is put back here.
            case keep(JSONValue?)
        }

        let lists: RepeatDeclarations
        let allChanged: Bool
        /// Per trie node: what happens there.
        var operations: [Int: Operation] = [:]
        /// Trie nodes with an operation at or below them.
        var marked: Set<Int> = []
        /// Trie nodes the walks visited (instrumentation for the scaling tests).
        var steps = 0

        init(lists: RepeatDeclarations, allChanged: Bool) {
            self.lists = lists
            self.allChanged = allChanged
        }

        /// Decides every outermost list at or below `node`; returns whether it set an operation
        /// at or below `node`, or at an anchor above it.
        @discardableResult
        mutating func decide(node: Int, depth: Int, _ documents: Documents, _ above: Above) -> Bool {
            steps += 1
            let entry = lists.nodes[node]
            // A declared location is a list only where a merge input holds an array: a repeat
            // over what is an object everywhere renders nothing and leaves the lists inside it
            // (`/panel/rows` under a repeat over `/panel`) to their own declarations.
            if depth > 0, entry.isRepeated, documents.hasArray {
                return decideList(node: node, documents, above)
            }
            var below = above
            if depth > 0 {
                if below.anchor == nil, documents.hasArray { below.anchor = node }
                if let items = documents.result?.arrayValue {
                    switch documents.live {
                    case nil: break
                    case .array(let liveItems)?: if liveItems.count != items.count { below.aligned = false }
                    default: below.aligned = false
                    }
                }
            }
            var any = false
            for (token, child) in entry.members {
                var next = below
                next.placing = above.placing.entering(token, of: documents.result)
                if decide(node: child, depth: depth + 1, documents.child(token), next) { any = true }
            }
            if any { marked.insert(node) }
            return any
        }

        /// One outermost list, at `node`.
        private mutating func decideList(node: Int, _ documents: Documents, _ above: Above) -> Bool {
            let claim = { (walk: inout ListWalk) -> Bool in
                let target = above.anchor ?? node
                walk.operations[target] = .stream
                walk.marked.insert(target)
                return true
            }
            if allChanged || documents.old != documents.new { return claim(&self) }
            guard documents.result != documents.live else { return false }
            if above.anchor != nil, !above.aligned { return claim(&self) }
            guard above.placing.allows(documents.live) else { return claim(&self) }
            if case .stream? = operations[node] { return true }
            operations[node] = .keep(documents.live)
            marked.insert(node)
            return true
        }

        /// Writes the operations into `value`, the result's value at `node` (`new`: the new seed's
        /// there); returns the value there afterwards (`nil`: absent). Records where the stream
        /// won in `streamed` (outermost only: a won location is not entered).
        mutating func apply(
            node: Int, value: JSONValue?, new: JSONValue?, path: inout [String], streamed: inout [String]
        ) -> JSONValue? {
            steps += 1
            switch operations[node] {
            case .stream?:
                streamed.append(JSONPointer.pointer(path))
                return new
            case .keep(let live)?:
                return live
            case nil:
                break
            }
            guard marked.contains(node) else { return value }
            let members = lists.nodes[node].members.filter { marked.contains($0.value) }
            switch value {
            case .object(var object)?:
                for (token, child) in members {
                    path.append(token)
                    object[token] = apply(node: child, value: object[token], new: StateMerge.child(of: new, token), path: &path, streamed: &streamed)
                    path.removeLast()
                }
                return .object(object)
            case .array(var items)?:
                for (token, child) in members {
                    // An item is only ever replaced, never removed (the others would move).
                    guard let index = Int(token), String(index) == token, items.indices.contains(index) else { continue }
                    path.append(token)
                    let placed = apply(node: child, value: items[index], new: StateMerge.child(of: new, token), path: &path, streamed: &streamed)
                    path.removeLast()
                    if let placed { items[index] = placed }
                }
                return .array(items)
            default:
                // Below a scalar or nothing, values need objects on the way.
                var object: [String: JSONValue] = [:]
                for (token, child) in members {
                    path.append(token)
                    object[token] = apply(node: child, value: nil, new: StateMerge.child(of: new, token), path: &path, streamed: &streamed)
                    path.removeLast()
                }
                return object.isEmpty ? value : .object(object)
            }
        }
    }
}
