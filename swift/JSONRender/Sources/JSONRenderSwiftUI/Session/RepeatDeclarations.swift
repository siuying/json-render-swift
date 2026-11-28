/// The state arrays the `repeat` elements of one or more specs can expand, worked out from the
/// element graphs alone: never from what renders, so a render limit, a child policy or a hidden
/// element doesn't change how streamed state merges (``StateMerge``). A session keeps the
/// declarations of every spec since its root loaded, so an array a spec update stops repeating
/// (the repeat re-pointed elsewhere) still counts as repeated.
///
/// Locations are patterns from the state root: an absolute `statePath` is its own tokens; an
/// item-relative one (`{ "$item": "rows" }`) is the enclosing repeat's array, any item (`*`), then
/// its path, so `/groups/*/rows`. A repeat whose `statePath` resolves to nothing (not a string or
/// `{ "$item": string }`, item-relative outside any repeat, or with a non-canonical index token:
/// ``RepeatConfig/hasSupportedPath``) renders nothing, so it declares nothing and its children are
/// not followed.
///
/// A `NavigationStack`'s `path` (bound with `$bindState`, or `$bindItem` inside a repeat item) is
/// declared like a `repeat` over it: its `NavigationDestination` children render per entry, its other
/// children (the root content) outside it.
///
/// The walk follows every child reference from the root (the plan's limits don't apply), visiting
/// each element once per enclosing repeat array, and never nests a `repeat` element inside itself
/// (a cycle renders nothing). A graph that would take more than ``maxVisits`` visits, or a
/// `statePath` of more than ``maxPointerTokens`` tokens, is not worked out: ``isComplete`` is then
/// `false` and every array counts as repeated and streamed over (``StateMerge``), so a merge never
/// pairs items positionally in an array a repeat may expand.
struct RepeatDeclarations: Sendable {
    /// One node of the location trie.
    struct Node: Sendable {
        /// Children by literal token (object members, or array indices written in a pointer).
        var members: [String: Int] = [:]
        /// The child for any item of the array here (from an item-relative source).
        var anyItem: Int?
        /// Set when a `repeat` expands the array at this location.
        var isRepeated = false
    }

    /// Where an element renders: the array node of its nearest enclosing `repeat` (`nil` outside
    /// any), and the item-relative `repeat` elements enclosing it.
    private struct Context: Hashable {
        let array: Int?
        let relativeRepeats: [String]
    }

    static let maxVisits = 200_000
    /// The most tokens a `statePath` (absolute, or relative to its item) may have.
    static let maxPointerTokens = 64

    private(set) var nodes: [Node] = [Node()]
    private(set) var isComplete = true

    init() {}

    /// The arrays at `pointers` (from the state root, as literal tokens); for tests and callers
    /// that know the locations.
    init(arrays pointers: [String]) {
        self.init(tokens: pointers.map(Self.tokens))
    }

    /// The arrays at `locations` (tokens from the state root).
    init(tokens locations: [[String]]) {
        for tokens in locations {
            let node = insert(tokens: tokens, from: 0)
            nodes[node].isRepeated = true
        }
    }

    /// Declarations that are not worked out (as after a walk over ``maxVisits``).
    static var incomplete: RepeatDeclarations {
        var declarations = RepeatDeclarations()
        declarations.isComplete = false
        return declarations
    }

    /// The declarations of `spec`'s `repeat` elements reachable from its root.
    init(spec: Spec) {
        declare(spec)
    }

    /// Adds the declarations of `spec`'s `repeat` elements reachable from its root, and with
    /// `screenSemantics` (``FormSession/hasScreenSemantics``) its `NavigationStack`s' paths too.
    /// Without them a spec with no `repeat` declares nothing and is not walked (an element named
    /// `NavigationStack` is then an ordinary container), so it never exhausts the walk.
    mutating func declare(_ spec: Spec, screenSemantics: Bool = true) {
        guard isComplete, spec.hasExplicitRepeats || (screenSemantics && spec.hasNavigationStacks),
              let root = spec.root, spec.elements[root] != nil else { return }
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
            var itemContext: Int?
            if screenSemantics, element.type == NavigationElements.stack {
                // The path's entries: only the destinations render per entry.
                guard let node = stackNode(of: element, in: contexts[visit.context]) else {
                    if !isComplete { return }
                    for child in element.children where spec.elements[child]?.type != NavigationElements.destination {
                        guard enqueue(child, context: visit.context) else { return }
                    }
                    continue
                }
                nodes[node].isRepeated = true
                let next = Context(array: node, relativeRepeats: contexts[visit.context].relativeRepeats)
                if let id = contextIDs[next] {
                    itemContext = id
                } else {
                    itemContext = contexts.count
                    contextIDs[next] = contexts.count
                    contexts.append(next)
                }
            } else if let config = element.repeat {
                guard config.hasSupportedPath else { continue }
                let enclosing = contexts[visit.context]
                let node: Int?
                var relative = enclosing.relativeRepeats
                switch config.statePath {
                case .string(let pointer):
                    let tokens = Self.tokens(pointer)
                    guard tokens.count <= Self.maxPointerTokens else {
                        isComplete = false
                        return
                    }
                    node = insert(tokens: tokens, from: 0)
                case .object:
                    guard case .string(let itemPath)? = config.statePath["$item"], let array = enclosing.array,
                          !relative.contains(visit.key) else { continue }
                    let tokens = Self.tokens(itemPath)
                    guard tokens.count <= Self.maxPointerTokens else {
                        isComplete = false
                        return
                    }
                    relative.append(visit.key)
                    node = insert(tokens: tokens, from: anyItem(of: array))
                default:
                    node = nil
                }
                guard let node else { continue }
                nodes[node].isRepeated = true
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
                let childContext = itemContext.flatMap { spec.elements[child]?.type == NavigationElements.destination ? $0 : nil } ?? context
                guard enqueue(child, context: childContext) else { return }
            }
        }

        /// Queues `child` in `context`; `false` once the walk is over budget.
        func enqueue(_ child: String, context: Int) -> Bool {
            visits += 1
            guard visits <= Self.maxVisits, nodes.count <= Self.maxVisits else {
                isComplete = false
                return false
            }
            let next = Visit(key: child, context: context)
            if visited.insert(next).inserted { pending.append(next) }
            return true
        }
    }

    /// The trie node of a stack's `path` array in `context`: its `$bindState` pointer, or its
    /// `$bindItem` field of the enclosing item; `nil` when it binds neither (or the pointer is not
    /// supported). Marks the declarations incomplete for an over-long pointer.
    private mutating func stackNode(of element: Element, in context: Context) -> Int? {
        guard let path = element.props["path"] else { return nil }
        if let pointer = path["$bindState"]?.stringValue {
            let tokens = Self.tokens(pointer)
            guard RepeatConfig.hasCanonicalIndices(pointer) else { return nil }
            guard tokens.count <= Self.maxPointerTokens else {
                isComplete = false
                return nil
            }
            return insert(tokens: tokens, from: 0)
        }
        guard let field = path["$bindItem"]?.stringValue, let array = context.array, RepeatConfig.hasCanonicalIndices(field) else { return nil }
        let tokens = Self.tokens(field)
        guard tokens.count <= Self.maxPointerTokens else {
            isComplete = false
            return nil
        }
        return insert(tokens: tokens, from: anyItem(of: array))
    }

    /// The outermost locations a `repeat` expands, as tokens from the state root: each is a
    /// literal pointer (an item-relative source only ever sits inside another repeated array).
    var outermostArrays: [[String]] {
        var result: [[String]] = []
        var pending: [(node: Int, tokens: [String])] = [(0, [])]
        while let (node, tokens) = pending.popLast() {
            if nodes[node].isRepeated {
                result.append(tokens)
                continue
            }
            for (token, child) in nodes[node].members { pending.append((child, tokens + [token])) }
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
}
