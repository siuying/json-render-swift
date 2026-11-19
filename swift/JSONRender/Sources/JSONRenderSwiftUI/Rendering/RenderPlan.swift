import OSLog

/// Which parts of a spec render within ``RenderLimits``, computed once per spec, limits,
/// ``ChildPolicy`` and the state arrays its `repeat` elements expand. It is the one traversal of
/// the element graph: the renderer draws what it lists, and the session validates and runs
/// watchers for the instances it lists that are visible.
///
/// The walk is iterative and visits each element instance (an element once per place it
/// appears, and the children of a `repeat` element once per item) in pre-order, stopping at
/// `maxElements` instances or `maxElements` child references that render nothing. It descends
/// only into the children of components that render them (``ChildPolicy``). For each instance it
/// lists the child instances that render; instances whose children were cut off by a limit are
/// marked, so the renderer draws a placeholder after them.
///
/// The walk also indexes what the session looks up on every state change, so that work grows
/// with the number of fields, watchers and repeated arrays, not with the size of the spec: the
/// instances of each key, the instances of fields, the watchers of each state pointer, and the
/// state arrays the plan expanded (``RepeatSource``).
struct RenderPlan: Equatable {
    enum Truncation: Equatable {
        /// Children below `maxDepth` were not rendered.
        case depth
        /// Children (or repeat items) after the `maxElements`-th instance were not rendered.
        case elements
        /// Children after the `maxElements`-th child reference that renders nothing were not
        /// rendered.
        case references
    }

    /// Where a repeat item sat in its array when the plan was made: the scope its subtree
    /// resolves `$item`, `$index` and `$bindItem` in (the item value itself is read from state).
    struct ItemScope: Hashable, Sendable {
        let index: Int
        /// Absolute pointer of the item, e.g. `/todos/3`.
        let basePath: String

        /// The scope with the item read from `state`.
        func repeatScope(in state: some StateReading) -> RepeatScope {
            RepeatScope(item: state.value(at: basePath), index: index, basePath: basePath)
        }
    }

    /// One rendered place of an element.
    struct Instance: Equatable {
        let key: String
        /// Index of the parent instance in ``RenderPlan/instances``; `nil` for the root.
        let parent: Int?
        /// On the children of a `repeat` element: the item they render.
        let item: ItemIdentity?
        /// The repeat item the instance resolves in (its own, or the nearest enclosing one);
        /// `nil` outside a repeat.
        let scope: ItemScope?
    }

    /// One watcher: an element, per repeat item it renders in. An element shared by several
    /// parents (outside a repeat, or within one item) is one watcher.
    struct WatcherID: Hashable, Sendable {
        let key: String
        /// The item identities from the outermost repeat inwards; empty outside a repeat.
        let items: [ItemIdentity]
    }

    /// A state array a `repeat` element expanded, so a state change can tell whether the plan
    /// still matches: only the identities of the planned items and the array's length matter.
    struct RepeatSource: Equatable {
        /// The `repeat` element's instance.
        let container: Int
        /// The resolved array pointer.
        let pointer: String
        /// How the element identifies its items.
        let config: RepeatConfig
        /// The array's length; `nil` when the value is not an array.
        let count: Int?
        /// Identities of the items the plan visited, in array order.
        let items: [ItemIdentity]
    }

    /// A child reference from a parent instance, for looking instances up by path.
    private struct Edge: Hashable {
        let parent: Int
        let step: InstancePath.Step
    }

    let limits: RenderLimits
    let childPolicy: ChildPolicy
    /// Rendered instances in pre-order (the root first; a parent precedes its children).
    private(set) var instances: [Instance] = []
    /// Child instances of each instance, in render order (parallel to ``instances``).
    private(set) var children: [[Int]] = []
    /// Instances some of whose children or repeat items were cut off by the limits.
    private(set) var cut: Set<Int> = []
    /// For the instances on the path to the last visited reference (outside a repeat): how many
    /// entries of their `children` list were visited.
    private var childLimits: [Int: Int] = [:]
    private(set) var truncations: Set<Truncation> = []
    /// Child references visited that render nothing (repeated, missing or cyclic keys).
    private(set) var skippedReferences = 0
    /// Instances of each element key, in render order.
    private(set) var instancesByKey: [String: [Int]] = [:]
    /// Instances of elements that are validation fields (``FormField``), in render order.
    private(set) var fieldInstances: [Int] = []
    /// Watched state pointer → the watchers of it, in the order of their first instance. Each
    /// watcher is listed once, however many places it renders in.
    private(set) var watchers: [String: [WatcherID]] = [:]
    /// Instances of each watcher, in render order.
    private(set) var watcherInstances: [WatcherID: [Int]] = [:]
    /// The arrays the plan's `repeat` elements expanded.
    private(set) var repeatSources: [RepeatSource] = []
    /// Item filters of `repeat` elements (the item part of their `visible`), by instance.
    private(set) var itemFilters: [Int: JSONValue] = [:]
    private var edges: [Edge: Int] = [:]
    #if DEBUG
    /// Items the walk looked at (test instrumentation: bounded by the limits).
    private(set) var itemsVisited = 0
    #endif

    /// Instances that render.
    var elementCount: Int { instances.count }

    init(spec: Spec?, state: JSONValue = .object([:]), limits: RenderLimits, childPolicy: ChildPolicy = .builtIn) {
        self.limits = limits
        self.childPolicy = childPolicy
        guard let spec, let root = spec.root, spec.elements[root] != nil else { return }
        var walk = Walk(spec: spec, state: state)
        walk.run(root: root, into: &self)
        if !truncations.isEmpty {
            let rendered = instances.count
            Logger.jsonRender.warning(
                "Spec exceeds render limits (maxDepth \(limits.maxDepth), maxElements \(limits.maxElements)); rendering \(rendered) elements"
            )
        }
    }

    /// The iterative pre-order walk.
    private struct Walk {
        let spec: Spec
        let state: JSONValue

        /// The items of a `repeat` element being expanded.
        struct Expansion {
            let pointer: String
            let items: [JSONValue]
            let config: RepeatConfig
            var item = -1
            var identities: [ItemIdentity] = []
            var occurrences: [String: Int] = [:]
            var scope: ItemScope?
        }

        struct Frame {
            let instance: Int
            let children: [String]
            var next = 0
            /// Keys already visited in this children list (per item): a repeated key renders once.
            var seen: Set<String> = []
            var expansion: Expansion?

            /// Whether references are left after the current one.
            var hasMore: Bool {
                if next < children.count { return true }
                guard let expansion else { return false }
                return expansion.item + 1 < expansion.items.count
            }
        }

        mutating func run(root: String, into plan: inout RenderPlan) {
            let limits = plan.limits
            var onPath: Set<String> = [root]
            var stack = [frame(for: plan.add(root, parent: nil, item: nil, scope: nil, spec: spec), plan: &plan)]
            while var top = stack.popLast() {
                // Move to the next item once the children of the current one are done.
                if top.next == top.children.count, var expansion = top.expansion, expansion.item + 1 < expansion.items.count {
                    expansion.item += 1
                    let identity = Self.identity(of: expansion.items[expansion.item], at: expansion.item, in: &expansion)
                    expansion.identities.append(identity)
                    expansion.scope = ItemScope(index: expansion.item, basePath: RepeatConfig.join(expansion.pointer, String(expansion.item)))
                    top.expansion = expansion
                    top.next = 0
                    top.seen = []
                    #if DEBUG
                    plan.itemsVisited += 1
                    #endif
                }
                guard top.next < top.children.count else {
                    finish(top, plan: &plan)
                    onPath.remove(plan.instances[top.instance].key)
                    continue
                }
                if stack.count + 1 >= limits.maxDepth {
                    plan.truncations.insert(.depth)
                    plan.cut.insert(top.instance)
                    top.next = top.children.count
                    top.expansion = nil
                    finish(top, plan: &plan)
                    onPath.remove(plan.instances[top.instance].key)
                    continue
                }
                let child = top.children[top.next]
                let renders = spec.elements[child] != nil && !onPath.contains(child) && !top.seen.contains(child)
                if renders ? plan.instances.count == limits.maxElements : plan.skippedReferences == limits.maxElements {
                    plan.truncations.insert(renders ? .elements : .references)
                    // The top frame's current reference is the first dropped one; a lower frame
                    // is cut when references are left after its partly rendered current child.
                    plan.cut.insert(top.instance)
                    finish(top, plan: &plan)
                    for frame in stack.reversed() {
                        if frame.hasMore { plan.cut.insert(frame.instance) }
                        finish(frame, plan: &plan)
                    }
                    for frame in stack + [top] where frame.expansion == nil {
                        plan.childLimits[frame.instance] = frame.next
                    }
                    return
                }
                top.next += 1
                guard renders else {
                    // Missing keys (still streaming), cycles and repeated keys render nothing.
                    plan.skippedReferences += 1
                    stack.append(top)
                    continue
                }
                top.seen.insert(child)
                let parentInstance = plan.instances[top.instance]
                let item = top.expansion.map { $0.identities[$0.item] }
                let scope = top.expansion?.scope ?? parentInstance.scope
                stack.append(top)
                onPath.insert(child)
                let instance = plan.add(child, parent: top.instance, item: item, scope: scope, spec: spec)
                stack.append(frame(for: instance, plan: &plan))
            }
        }

        /// The frame of a newly added instance: its children, expanded per item for `repeat`.
        private func frame(for instance: Int, plan: inout RenderPlan) -> Frame {
            let added = plan.instances[instance]
            guard let element = spec.elements[added.key], plan.childPolicy.rendersChildren(element.type),
                  !element.children.isEmpty else {
                return Frame(instance: instance, children: [])
            }
            guard let config = element.repeat else {
                return Frame(instance: instance, children: element.children)
            }
            // `$item` paths resolve against the enclosing item; outside one they render nothing.
            let scope = added.scope.map { RepeatScope(item: nil, index: $0.index, basePath: $0.basePath) }
            guard let pointer = config.resolvedStatePath(in: scope) else {
                return Frame(instance: instance, children: [])
            }
            if added.scope == nil, let filter = Visibility.splitRepeat(element.visible).itemFilter {
                plan.itemFilters[instance] = filter
            }
            let items = state.value(at: pointer)?.arrayValue
            let expansion = Expansion(pointer: pointer, items: items ?? [], config: config)
            plan.repeatSources.append(RepeatSource(container: instance, pointer: pointer, config: config, count: items?.count, items: []))
            // `next == children.count` makes the walk start the first item.
            return Frame(instance: instance, children: element.children, next: element.children.count, expansion: expansion)
        }

        /// Records which items a finished (or cut) repeat frame planned.
        private func finish(_ frame: Frame, plan: inout RenderPlan) {
            guard let expansion = frame.expansion,
                  let index = plan.repeatSources.lastIndex(where: { $0.container == frame.instance }) else { return }
            let source = plan.repeatSources[index]
            plan.repeatSources[index] = RepeatSource(
                container: source.container, pointer: source.pointer, config: source.config, count: source.count,
                items: expansion.identities
            )
        }

        static func identity(of item: JSONValue, at index: Int, in expansion: inout Expansion) -> ItemIdentity {
            guard let key = expansion.config.identityKey(of: item) else { return .index(index) }
            let occurrence = expansion.occurrences[key, default: 0]
            expansion.occurrences[key] = occurrence + 1
            if occurrence == 1 {
                let pointer = expansion.pointer
                Logger.jsonRender.warning("repeat at \(pointer, privacy: .public): duplicate item key \(key, privacy: .public)")
            }
            return .key(key, occurrence: occurrence)
        }
    }

    /// Records an instance and indexes it.
    private mutating func add(_ key: String, parent: Int?, item: ItemIdentity?, scope: ItemScope?, spec: Spec) -> Int {
        let index = instances.count
        instances.append(Instance(key: key, parent: parent, item: item, scope: scope))
        children.append([])
        instancesByKey[key, default: []].append(index)
        if let parent {
            children[parent].append(index)
            edges[Edge(parent: parent, step: InstancePath.Step(key: key, item: item))] = index
        }
        if let element = spec.elements[key] {
            if element.props["checks"] != nil,
               FormField(key: key, element: element, scope: scope.map { RepeatScope(item: nil, index: $0.index, basePath: $0.basePath) }) != nil {
                fieldInstances.append(index)
            }
            if !element.watch.isEmpty {
                let id = WatcherID(key: key, items: items(of: index))
                if watcherInstances[id] == nil {
                    for pointer in element.watch.keys {
                        watchers[pointer, default: []].append(id)
                    }
                }
                watcherInstances[id, default: []].append(index)
            }
        }
        return index
    }

    /// The repeat item identities on the path to `instance`, outermost first.
    func items(of instance: Int) -> [ItemIdentity] {
        var items: [ItemIdentity] = []
        var current: Int? = instance
        while let index = current {
            if let item = instances[index].item { items.append(item) }
            current = instances[index].parent
        }
        return items.reversed()
    }

    /// The path from the root to `instance`.
    func path(to instance: Int) -> InstancePath {
        var steps: [InstancePath.Step] = []
        var current: Int? = instance
        while let index = current {
            steps.append(InstancePath.Step(key: instances[index].key, item: instances[index].item))
            current = instances[index].parent
        }
        return InstancePath(scope: .main, steps: steps.reversed())
    }

    /// The paths of every instance, in instance order.
    func allPaths() -> [InstancePath] {
        var paths: [InstancePath] = []
        paths.reserveCapacity(instances.count)
        for instance in instances {
            let parentPath = instance.parent.map { paths[$0] } ?? .empty
            paths.append(parentPath.appending(instance.key, item: instance.item))
        }
        return paths
    }

    /// The instance rendered at `path`, if the plan contains it.
    func instance(at path: InstancePath) -> Int? {
        guard path.scope == .main, let first = path.steps.first, first.item == nil,
              instances.first?.key == first.key else { return nil }
        var current = 0
        for step in path.steps.dropFirst() {
            guard let next = edges[Edge(parent: current, step: step)] else { return nil }
            current = next
        }
        return current
    }

    /// How many entries of the `children` list of the element at `path` render; `nil` for all
    /// of them (or for a `repeat` element). Children of an element `maxDepth` levels down never
    /// render.
    func childLimit(at path: InstancePath) -> Int? {
        if path.count >= limits.maxDepth { return 0 }
        return instance(at: path).flatMap { childLimits[$0] }
    }

    /// The item filter that applies to `instance`: its `repeat` parent's, on an item child.
    func itemFilter(of instance: Int) -> JSONValue? {
        guard instances[instance].item != nil, let parent = instances[instance].parent else { return nil }
        return itemFilters[parent]
    }
}

/// Answers whether plan instances mount with one state: an instance mounts when its element and
/// every ancestor's element are visible (with their repeat item's scope, and the item filter of
/// their `repeat` parent). Answers are memoized, so checking any set of instances costs at most
/// one visibility evaluation per instance on their paths.
struct MountResolver {
    let plan: RenderPlan
    let spec: Spec
    let state: JSONValue
    private var mounted: [Int: Bool] = [:]
    /// Visibility of elements outside any repeat item (the same everywhere they render).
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
            parentMounted = parentMounted && isVisible(index)
            mounted[index] = parentMounted
        }
        return parentMounted
    }

    /// Whether any instance of `key` mounts.
    mutating func isMounted(key: String) -> Bool {
        plan.instancesByKey[key]?.contains { isMounted($0) } ?? false
    }

    /// The first instance of `watcher` that mounts, in render order.
    mutating func firstMounted(_ watcher: RenderPlan.WatcherID) -> Int? {
        plan.watcherInstances[watcher]?.first { isMounted($0) }
    }

    private mutating func isVisible(_ index: Int) -> Bool {
        let instance = plan.instances[index]
        guard let element = spec.elements[instance.key] else { return false }
        guard let itemScope = instance.scope else {
            if let known = visible[instance.key] { return known }
            let result = Visibility.evaluate(ElementVisibility.condition(of: element, inRepeat: false), state: state)
            visible[instance.key] = result
            return result
        }
        let scope = itemScope.repeatScope(in: state)
        guard Visibility.evaluate(ElementVisibility.condition(of: element, inRepeat: true), state: state, scope: scope) else {
            return false
        }
        return plan.itemFilter(of: index).map { Visibility.evaluate($0, state: state, scope: scope) } ?? true
    }
}

/// The `visible` condition that gates an element itself.
enum ElementVisibility {
    /// A `repeat` element outside any repeat item is gated by the part of its condition that
    /// doesn't read `$item`/`$index`; the rest filters its items (core `splitRepeatVisibility`).
    static func condition(of element: Element, inRepeat: Bool) -> JSONValue? {
        guard element.repeat != nil, !inRepeat else { return element.visible }
        return Visibility.splitRepeat(element.visible).container
    }
}
