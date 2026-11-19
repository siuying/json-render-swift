import OSLog

/// Which parts of a spec render within ``RenderLimits``, computed once per spec, limits and
/// ``ChildPolicy``. It is the one traversal of the element graph: the renderer draws what it
/// lists, and the session validates and runs watchers for the elements it lists that are visible.
///
/// The walk is iterative and visits each element instance (an element once per place it
/// appears) in pre-order, stopping at `maxElements` instances or `maxElements` child references
/// that render nothing. It descends only into the children of components that render them
/// (``ChildPolicy``). That leaves, along the path to the last visited reference, each ancestor
/// with a prefix of its `children` list, so the plan stores those prefix lengths.
///
/// The walk also indexes what the session looks up on every state change, so that work grows
/// with the number of fields and watchers, not with the size of the spec: the instances of each
/// key, the instances of fields, and the elements watching each state pointer.
struct RenderPlan: Equatable {
    enum Truncation: Equatable {
        /// Children below `maxDepth` were not rendered.
        case depth
        /// Children after the `maxElements`-th instance were not rendered.
        case elements
        /// Children after the `maxElements`-th child reference that renders nothing were not
        /// rendered.
        case references
    }

    /// One rendered place of an element.
    struct Instance: Equatable {
        let key: String
        /// Index of the parent instance in ``RenderPlan/instances``; `nil` for the root.
        let parent: Int?
    }

    /// A child reference from a parent instance, for looking instances up by path.
    private struct Edge: Hashable {
        let parent: Int
        let key: String
    }

    let limits: RenderLimits
    let childPolicy: ChildPolicy
    /// Rendered instances in pre-order (the root first; a parent precedes its children).
    private(set) var instances: [Instance] = []
    /// Element path → length of the prefix of its `children` list that renders (duplicates in
    /// the prefix render once). Only cut elements are listed.
    private(set) var childLimits: [InstancePath: Int] = [:]
    private(set) var truncations: Set<Truncation> = []
    /// Child references visited that render nothing (repeated, missing or cyclic keys).
    private(set) var skippedReferences = 0
    /// Instances of each element key, in render order.
    private(set) var instancesByKey: [String: [Int]] = [:]
    /// Instances of elements that are validation fields (``FormField``), in render order.
    private(set) var fieldInstances: [Int] = []
    /// Watched state pointer → keys of the elements watching it, in the order of their first
    /// instance. A watcher is one per element, however many places it renders in, so an element
    /// is listed once (its instances are in ``instancesByKey``).
    private(set) var watchers: [String: [String]] = [:]
    private var edges: [Edge: Int] = [:]

    /// Instances that render.
    var elementCount: Int { instances.count }

    init(spec: Spec?, limits: RenderLimits, childPolicy: ChildPolicy = .builtIn) {
        self.limits = limits
        self.childPolicy = childPolicy
        guard let spec, let root = spec.root, spec.elements[root] != nil else { return }

        struct Frame {
            let instance: Int
            let children: [String]
            var next = 0
            /// Keys already visited in this children list: a repeated key renders once.
            var seen: Set<String> = []
        }
        var onPath: Set<String> = [root]
        var stack = [Frame(instance: add(root, parent: nil, spec: spec), children: renderedChildren(of: root, in: spec))]
        while var top = stack.popLast() {
            guard top.next < top.children.count else {
                onPath.remove(instances[top.instance].key)
                continue
            }
            if stack.count + 1 >= limits.maxDepth {
                truncations.insert(.depth)
                onPath.remove(instances[top.instance].key)
                continue
            }
            let child = top.children[top.next]
            let renders = spec.elements[child] != nil && !onPath.contains(child) && !top.seen.contains(child)
            if renders ? instances.count == limits.maxElements : skippedReferences == limits.maxElements {
                truncations.insert(renders ? .elements : .references)
                stack.append(top)
                // The top frame's current reference is the first dropped one; every lower
                // frame has already moved past its partly rendered current child.
                for frame in stack {
                    childLimits[path(to: frame.instance)] = frame.next
                }
                break
            }
            top.next += 1
            guard renders else {
                // Missing keys (still streaming), cycles and repeated keys render nothing.
                skippedReferences += 1
                stack.append(top)
                continue
            }
            top.seen.insert(child)
            stack.append(top)
            onPath.insert(child)
            stack.append(Frame(instance: add(child, parent: top.instance, spec: spec), children: renderedChildren(of: child, in: spec)))
        }
        if !truncations.isEmpty {
            let rendered = instances.count
            Logger.jsonRender.warning(
                "Spec exceeds render limits (maxDepth \(limits.maxDepth), maxElements \(limits.maxElements)); rendering \(rendered) elements"
            )
        }
    }

    /// The child references of `key` the walk follows: none for components that don't render
    /// children.
    private func renderedChildren(of key: String, in spec: Spec) -> [String] {
        guard let element = spec.elements[key], childPolicy.rendersChildren(element.type) else { return [] }
        return element.children
    }

    /// Records an instance of `key` and indexes it.
    private mutating func add(_ key: String, parent: Int?, spec: Spec) -> Int {
        let index = instances.count
        instances.append(Instance(key: key, parent: parent))
        let isFirstInstance = instancesByKey[key] == nil
        instancesByKey[key, default: []].append(index)
        if let parent { edges[Edge(parent: parent, key: key)] = index }
        if let element = spec.elements[key] {
            if element.props["checks"] != nil, FormField(key: key, element: element) != nil {
                fieldInstances.append(index)
            }
            if isFirstInstance {
                for pointer in element.watch.keys {
                    watchers[pointer, default: []].append(key)
                }
            }
        }
        return index
    }

    /// The path from the root to `instance`.
    func path(to instance: Int) -> InstancePath {
        var keys: [String] = []
        var current: Int? = instance
        while let index = current {
            keys.append(instances[index].key)
            current = instances[index].parent
        }
        return InstancePath(keys: keys.reversed())
    }

    /// The instance rendered at `path`, if the plan contains it.
    func instance(at path: InstancePath) -> Int? {
        guard path.scope == .main, let first = path.steps.first, first.item == nil,
              instances.first?.key == first.key else { return nil }
        var current = 0
        for step in path.steps.dropFirst() {
            guard step.item == nil, let next = edges[Edge(parent: current, key: step.key)] else { return nil }
            current = next
        }
        return current
    }

    /// How many entries of the `children` list of the element at `path` render; `nil` for all
    /// of them. Children of an element `maxDepth` levels down never render.
    func childLimit(at path: InstancePath) -> Int? {
        if path.count >= limits.maxDepth { return 0 }
        return childLimits[path]
    }
}

/// Answers whether plan instances mount with one state: an instance mounts when its element and
/// every ancestor's element are visible. Answers are memoized, so checking any set of instances
/// costs at most one visibility evaluation per instance on their paths.
struct MountResolver {
    let plan: RenderPlan
    let spec: Spec
    let state: JSONValue
    private var mounted: [Int: Bool] = [:]
    private var visible: [String: Bool] = [:]
    /// Instances whose visibility was evaluated (each at most once).
    private(set) var evaluated = 0

    init(plan: RenderPlan, spec: Spec, state: JSONValue) {
        self.plan = plan
        self.spec = spec
        self.state = state
    }

    mutating func isMounted(_ instance: Int) -> Bool {
        // Walk up to the first ancestor with a known answer (or past the root), then resolve
        // the chain downwards.
        var chain: [Int] = []
        var current: Int? = instance
        var parentMounted = true
        while let index = current {
            if let known = mounted[index] {
                parentMounted = known
                break
            }
            chain.append(index)
            current = plan.instances[index].parent
        }
        for index in chain.reversed() {
            evaluated += 1
            parentMounted = parentMounted && isVisible(plan.instances[index].key)
            mounted[index] = parentMounted
        }
        return parentMounted
    }

    /// Whether any instance of `key` mounts.
    mutating func isMounted(key: String) -> Bool {
        plan.instancesByKey[key]?.contains { isMounted($0) } ?? false
    }

    private mutating func isVisible(_ key: String) -> Bool {
        if let known = visible[key] { return known }
        let result = spec.elements[key].map { Visibility.evaluate($0.visible, state: state) } ?? false
        visible[key] = result
        return result
    }
}
