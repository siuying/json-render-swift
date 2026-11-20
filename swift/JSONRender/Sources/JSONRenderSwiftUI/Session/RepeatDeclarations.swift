/// The state arrays the `repeat` elements of one or more specs can expand, and how each identifies
/// its items, worked out from the element graphs alone: never from what renders, so a render limit,
/// a child policy or a hidden element doesn't change how streamed state merges. A session keeps
/// the declarations of every spec since its root loaded, so an array a spec update stops
/// repeating (the repeat re-pointed elsewhere) still merges by the key its items were edited under.
///
/// Locations are patterns from the state root: an absolute `statePath` is its own tokens; an
/// item-relative one (`{ "$item": "rows" }`) is the enclosing repeat's array, any item (`*`), then
/// its path, so `/groups/*/rows`. An array two repeats expand with different keys (or one without
/// a key) is positional: none of its items has a usable identity.
///
/// The walk follows every child reference from the root (the plan's limits don't apply), visiting
/// each element once per enclosing repeat array, and never nests a `repeat` element inside itself
/// (a cycle renders nothing). A graph that would take more than ``maxVisits`` visits is not worked
/// out: every array is then treated as positional (``isComplete`` is `false`), so a merge never
/// pairs items it can't identify.
struct RepeatDeclarations: Sendable {
    /// How the items of a repeated array are identified.
    enum Keying: Hashable, Sendable {
        /// By the value of this field (``RepeatConfig/identityKey(of:)``).
        case key(String)
        /// By position: no `repeat.key`, or repeats disagreeing on it.
        case positional
    }

    /// One node of the location trie.
    struct Node: Sendable {
        /// Children by literal token (object members, or array indices written in a pointer).
        var members: [String: Int] = [:]
        /// The child for any item of the array here (from an item-relative source).
        var anyItem: Int?
        /// Set when a `repeat` expands the array at this location.
        var keying: Keying?
    }

    static let maxVisits = 200_000

    private(set) var nodes: [Node] = [Node()]
    private(set) var isComplete = true

    /// Nodes for the state root.
    static let root: [Int] = [0]

    init() {}

    /// The arrays `keyedArrays` lists (pointers from the state root, as literal tokens) with their
    /// configs' keys; for tests and callers that know the locations.
    init(keyedArrays: [String: RepeatConfig]) {
        for (pointer, config) in keyedArrays {
            declare(config.key, at: insert(tokens: Self.tokens(pointer), from: 0))
        }
    }

    /// The declarations of `spec`'s `repeat` elements reachable from its root.
    init(spec: Spec) {
        declare(spec)
    }

    /// Adds the declarations of `spec`'s `repeat` elements reachable from its root.
    mutating func declare(_ spec: Spec) {
        guard isComplete, spec.hasRepeats, let root = spec.root, spec.elements[root] != nil else { return }
        /// Where an element renders: the array node of its nearest enclosing `repeat` (`nil`
        /// outside any), and the item-relative `repeat` elements enclosing it.
        struct Context: Hashable {
            let array: Int?
            let relativeRepeats: [String]
        }
        struct Visit: Hashable {
            let key: String
            let context: Int
        }
        var contexts: [Context] = [Context(array: nil, relativeRepeats: [])]
        var contextIDs: [Context: Int] = [contexts[0]: 0]
        var visited: Set<Visit> = [Visit(key: root, context: 0)]
        var pending = [Visit(key: root, context: 0)]
        var visits = 0
        while let visit = pending.popLast() {
            guard let element = spec.elements[visit.key] else { continue }
            var context = visit.context
            if let config = element.repeat {
                let enclosing = contexts[visit.context]
                let node: Int?
                var relative = enclosing.relativeRepeats
                switch config.statePath {
                case .string(let pointer):
                    node = insert(tokens: Self.tokens(pointer), from: 0)
                case .object:
                    guard case .string(let itemPath)? = config.statePath["$item"], let array = enclosing.array,
                          !relative.contains(visit.key) else { continue }
                    relative.append(visit.key)
                    node = insert(tokens: Self.tokens(itemPath), from: anyItem(of: array))
                default:
                    node = nil
                }
                guard let node else { continue }
                declare(config.key, at: node)
                let next = Context(array: node, relativeRepeats: relative)
                if let id = contextIDs[next] {
                    context = id
                } else {
                    context = contexts.count
                    contextIDs[next] = context
                    contexts.append(next)
                }
            }
            for child in element.children {
                visits += 1
                guard visits <= Self.maxVisits, nodes.count <= Self.maxVisits else {
                    isComplete = false
                    return
                }
                let next = Visit(key: child, context: context)
                if visited.insert(next).inserted { pending.append(next) }
            }
        }
    }

    /// How the array at the locations `nodes` identifies its items; `nil` when no `repeat`
    /// expands it. Every array is positional once the walk gave up.
    func keying(at nodes: [Int]) -> Keying? {
        guard isComplete else { return .positional }
        var result: Keying?
        for node in nodes {
            guard let keying = self.nodes[node].keying else { continue }
            if result == nil { result = keying } else if result != keying { return .positional }
        }
        return result
    }

    /// The locations of member `key` of the object at `nodes`.
    func member(_ key: String, of nodes: [Int]) -> [Int] {
        nodes.compactMap { self.nodes[$0].members[key] }
    }

    /// The locations of item `index` of the array at `nodes`: literal tokens that read that index
    /// (as `getByPath` parses them) and the any-item child.
    func item(_ index: Int, of nodes: [Int]) -> [Int] {
        var result: [Int] = []
        for node in nodes {
            if let any = self.nodes[node].anyItem { result.append(any) }
            for (token, child) in self.nodes[node].members where JS.parseInt(token) == index {
                result.append(child)
            }
        }
        return result
    }

    private static func tokens(_ pointer: String) -> [String] {
        pointer.isEmpty || pointer == "/" ? [] : JSONPointer.segments(pointer)
    }

    private mutating func anyItem(of node: Int) -> Int {
        if let child = nodes[node].anyItem { return child }
        nodes.append(Node())
        nodes[node].anyItem = nodes.count - 1
        return nodes.count - 1
    }

    private mutating func insert(tokens: [String], from start: Int) -> Int {
        var node = start
        for token in tokens {
            if let child = nodes[node].members[token] {
                node = child
            } else {
                nodes.append(Node())
                nodes[node].members[token] = nodes.count - 1
                node = nodes.count - 1
            }
        }
        return node
    }

    private mutating func declare(_ key: String?, at node: Int) {
        let keying: Keying = key.map(Keying.key) ?? .positional
        if let existing = nodes[node].keying, existing != keying {
            nodes[node].keying = .positional
        } else {
            nodes[node].keying = keying
        }
    }
}
