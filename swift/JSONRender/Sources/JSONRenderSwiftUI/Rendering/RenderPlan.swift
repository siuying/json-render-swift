import OSLog

/// Which parts of a spec render within ``RenderLimits``, computed once per spec, limits,
/// ``ChildPolicy`` and the state arrays its `repeat` elements expand. It is the one traversal of
/// the element graph: the renderer draws what it lists, and the session validates and runs
/// watchers for the instances it lists that are visible.
///
/// The walk is iterative and visits each element instance (an element once per place it
/// appears, and the children of a `repeat` element once per item) in pre-order, stopping at
/// `maxElements` instances or `maxElements` child references that render nothing. It descends
/// only into the children of components that render them, per ``ChildPolicy``: each instance
/// carries the policies that reach it (the root is reached by all of them), and a child is reached
/// by those of its parent's policies that render the parent's type. An instance is planned when at
/// least one policy reaches it along its whole path, so with several views on one session (each
/// committing its registry's policy) the plan holds exactly what at least one of them can render.
/// For each instance it lists the child instances that render; instances whose children were cut
/// off by a limit are marked, so the renderer draws a placeholder after them.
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

    /// One watcher: an element, per logical repeat item it renders in, in one scope. An element
    /// shared by several parents (outside a repeat, or within one item) is one watcher, and so is
    /// an element placed under two `repeat` elements that reach the same array (one by an
    /// item-relative path, one by an absolute pointer, or both by the same pointer); the same
    /// template under two different arrays is one watcher per array, even for items with equal keys.
    struct WatcherID: Hashable, Sendable {
        /// The tree the watcher renders in (``InstancePath/Scope``).
        let scope: InstancePath.Scope
        let key: String
        /// The logical items (``ItemAnchor/Identity``) from the outermost repeat inwards; empty
        /// outside a repeat.
        let items: [ItemAnchor.Identity]
    }

    /// A state array a `repeat` element (or a `NavigationStack`'s path) expanded, so a state change
    /// can tell whether the plan still matches: only the identities of the planned items and the
    /// array's length matter.
    struct RepeatSource: Equatable {
        /// What expands the array.
        enum Kind: Equatable {
            /// A `repeat` element: each item renders the element's children.
            case `repeat`
            /// A `NavigationStack`'s path: each entry renders the `NavigationDestination` child for
            /// its `route` (``NavigationElements``), after the stack's root content.
            case navigationStack
        }

        /// The `repeat` element's (or stack's) instance.
        let container: Int
        /// The resolved array pointer. Canonical by construction: a supported `statePath` writes
        /// its index tokens canonically (``RepeatConfig/hasSupportedPath``) and an item's base
        /// path is built from indices.
        let pointer: String
        /// How the element identifies its items.
        let config: RepeatConfig
        /// The array's length; `nil` when the value is not an array.
        let count: Int?
        /// Identities of the items the plan visited, in array order.
        let items: [ItemIdentity]
        var kind: Kind = .repeat
        /// For a stack: the `route` of each visited entry (`nil` when it is not a string). A path
        /// entry is identified by its `id` and its route: a route changed in place is another
        /// screen.
        var routes: [String?] = []

        /// Whether `item`, the value now at visited position `index`, still has the identity the
        /// plan gave it there.
        func matches(_ item: JSONValue, at index: Int) -> Bool {
            guard items[index].matches(key: config.identityKey(of: item)) else { return false }
            return kind != .navigationStack || routes[index] == NavigationElements.route(of: item)
        }
    }

    /// A `Sheet` instance: whether it was presented when the plan was made (its children are
    /// planned only then), and the pointers that decide it, so a state change can tell whether the
    /// plan still matches. It is presented while its `isPresented` or its `item` presents it
    /// (``NavigationElements/isPresented(_:)``).
    struct Presentation: Equatable {
        /// The pointers its `isPresented` and `item` bind or read (`$bindState`, `$bindItem`, `$state`).
        let pointers: [String]
        /// Whether a literal (or another expression) presents it, whatever state holds.
        let presentedByValue: Bool
        let presented: Bool

        /// Whether it is presented with `state`.
        func isPresented(in state: JSONValue) -> Bool {
            presentedByValue || pointers.contains { NavigationElements.isPresented(state.value(at: $0)) }
        }
    }

    /// A child reference from a parent instance, for looking instances up by path.
    private struct Edge: Hashable {
        let parent: Int
        let step: InstancePath.Step
    }

    let limits: RenderLimits
    /// The policies of the views the plan is for (distinct; at least one).
    let childPolicies: [ChildPolicy]
    /// Whether the navigation components plan as such (the session's
    /// ``FormSession/hasScreenSemantics``): a `NavigationStack`'s path entries, a `Sheet`'s
    /// content only while presented. Without it every element plans its children like any
    /// container, as plain forms always did.
    let screenSemantics: Bool
    /// Rendered instances in pre-order (the root first; a parent precedes its children).
    private(set) var instances: [Instance] = []
    /// Child instances of each instance, in render order (parallel to ``instances``).
    private(set) var children: [[Int]] = []
    /// Instances whose children some policy that reaches them renders (and that list children):
    /// the containers the renderer draws children for.
    private(set) var containers: Set<Int> = []
    /// Instances some of whose children or repeat items were cut off by the limits.
    private(set) var cut: Set<Int> = []
    /// For the instances on the path to the last visited reference (outside a repeat): how many
    /// entries of their `children` list were visited.
    private var childLimits: [Int: Int] = [:]
    private(set) var truncations: Set<Truncation> = []
    /// Child references visited that render nothing (repeated, missing or cyclic keys).
    private(set) var skippedReferences = 0
    /// Stack path entries visited whose route no destination declares: each renders a placeholder
    /// and is charged against `maxElements` like an instance.
    private(set) var placeholders = 0
    /// Instances of each element key, in render order.
    private(set) var instancesByKey: [String: [Int]] = [:]
    /// Instances of elements that are validation fields (``FormField``), in render order.
    private(set) var fieldInstances: [Int] = []
    /// Watched state pointer → the keys of the elements that watch it, in the order of their
    /// first instance: each element once, however many places and items it renders in, so the
    /// index grows with pointers per element, not pointers × rows.
    private(set) var watchingKeys: [String: [String]] = [:]
    /// Watchers of each watching element, in the order of their first instance.
    private(set) var watchersByKey: [String: [WatcherID]] = [:]
    /// Instances of each watcher, in render order.
    private(set) var watcherInstances: [WatcherID: [Int]] = [:]
    /// The index in ``repeatSources`` of each `repeat` instance's array, by instance.
    private var sourceIndex: [Int: Int] = [:]
    /// Keys more than one planned item of a `repeat` instance has, by instance.
    private var duplicateKeys: [Int: Set<String>] = [:]
    /// The arrays the plan's `repeat` elements expanded.
    private(set) var repeatSources: [RepeatSource] = []
    /// Item filters of `repeat` elements (the item part of their `visible`), by instance.
    private(set) var itemFilters: [Int: JSONValue] = [:]
    /// The logical item of each instance a `repeat` element renders per item (its item children).
    private(set) var anchors: [Int: ItemAnchor] = [:]
    /// The `Sheet` instances, by instance.
    private(set) var presentations: [Int: Presentation] = [:]
    /// Instances of elements that watch state, in render order.
    private var watchingInstances: [Int] = []
    private var edges: [Edge: Int] = [:]
    #if DEBUG
    /// Items the walk looked at (test instrumentation: bounded by the limits).
    private(set) var itemsVisited = 0
    #endif

    /// Instances that render.
    var elementCount: Int { instances.count }

    init(spec: Spec?, state: JSONValue = .object([:]), limits: RenderLimits, childPolicy: ChildPolicy = .builtIn, screenSemantics: Bool = true) {
        self.init(spec: spec, state: state, limits: limits, childPolicies: [childPolicy], screenSemantics: screenSemantics)
    }

    /// The plan for views rendering with `childPolicies` (an instance is planned when one of them
    /// reaches it); ``ChildPolicy/builtIn`` when empty. A session passes its own
    /// `screenSemantics` (``FormSession/hasScreenSemantics``).
    init(spec: Spec?, state: JSONValue = .object([:]), limits: RenderLimits, childPolicies: [ChildPolicy], screenSemantics: Bool = true) {
        self.limits = limits
        self.childPolicies = childPolicies.isEmpty ? [.builtIn] : childPolicies
        self.screenSemantics = screenSemantics
        guard let spec, let root = spec.root, spec.elements[root] != nil else { return }
        var walk = Walk(spec: spec, state: state, screenSemantics: screenSemantics)
        walk.run(root: root, into: &self)
        resolveAnchors(state: state)
        indexWatchers()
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
        let screenSemantics: Bool

        /// The items of a `repeat` element (or a stack's path) being expanded.
        struct Expansion {
            let pointer: String
            let items: [JSONValue]
            let config: RepeatConfig
            /// The children one item renders.
            let children: (JSONValue) -> [String]
            var kind: RepeatSource.Kind = .repeat
            var item = -1
            var identities: [ItemIdentity] = []
            /// For a stack: the route of each visited entry.
            var routes: [String?] = []
            var occurrences: [String: Int] = [:]
            var scope: ItemScope?
        }

        struct Frame {
            let instance: Int
            /// The children being visited: the element's, or the current item's.
            var children: [String]
            /// Indices (in ``RenderPlan/childPolicies``) of the policies that reach the children.
            var reach: [Int] = []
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
            let all = Array(plan.childPolicies.indices)
            var stack = [frame(for: plan.add(root, parent: nil, item: nil, scope: nil, spec: spec), reach: all, plan: &plan)]
            while var top = stack.popLast() {
                // Move to the next item once the children of the current one are done (past items
                // that render nothing, such as a path entry whose route has no destination).
                while top.next == top.children.count, var expansion = top.expansion, expansion.item + 1 < expansion.items.count {
                    // A path entry is charged against the budget before anything is worked out for
                    // it: one unit for its destination instance, or for its placeholder.
                    if expansion.kind == .navigationStack, plan.instances.count + plan.placeholders >= limits.maxElements {
                        plan.truncations.insert(.elements)
                        plan.cut.insert(top.instance)
                        finish(top, plan: &plan)
                        for frame in stack.reversed() {
                            if frame.hasMore { plan.cut.insert(frame.instance) }
                            finish(frame, plan: &plan)
                        }
                        for frame in stack where frame.expansion == nil {
                            plan.childLimits[frame.instance] = frame.next
                        }
                        return
                    }
                    expansion.item += 1
                    let item = expansion.items[expansion.item]
                    let identity = Self.identity(of: item, at: expansion.item, in: &expansion)
                    if case .key(let key, 1) = identity { plan.duplicateKeys[top.instance, default: []].insert(key) }
                    expansion.identities.append(identity)
                    expansion.scope = ItemScope(index: expansion.item, basePath: RepeatConfig.join(expansion.pointer, String(expansion.item)))
                    top.children = expansion.children(item)
                    if expansion.kind == .navigationStack {
                        expansion.routes.append(NavigationElements.route(of: item))
                        if top.children.isEmpty { plan.placeholders += 1 }
                    }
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
                // A stack's root content comes before its first entry: no item yet.
                let expanding = top.expansion.map { $0.item >= 0 } ?? false
                let item = expanding ? top.expansion.map { $0.identities[$0.item] } : nil
                let scope = (expanding ? top.expansion?.scope : nil) ?? parentInstance.scope
                stack.append(top)
                onPath.insert(child)
                let instance = plan.add(child, parent: top.instance, item: item, scope: scope, spec: spec)
                stack.append(frame(for: instance, reach: top.reach, plan: &plan))
            }
        }

        /// The frame of a newly added instance reached by the policies `reach`: its children (for
        /// those of the policies that render its type), expanded per item for `repeat`.
        private func frame(for instance: Int, reach: [Int], plan: inout RenderPlan) -> Frame {
            let added = plan.instances[instance]
            guard let element = spec.elements[added.key], !element.children.isEmpty else {
                return Frame(instance: instance, children: [])
            }
            let policies = plan.childPolicies
            let renders = { (index: Int) in policies[index].rendersChildren(element.type) }
            let childReach = reach.allSatisfy(renders) ? reach : reach.filter(renders)
            guard !childReach.isEmpty else { return Frame(instance: instance, children: []) }
            plan.containers.insert(instance)
            let scope = added.scope.map { RepeatScope(item: nil, index: $0.index, basePath: $0.basePath) }
            // Only with screen semantics do a stack and a sheet plan as navigation.
            switch screenSemantics ? element.type : "" {
            case NavigationElements.stack:
                return stackFrame(for: instance, element: element, scope: scope, reach: childReach, plan: &plan)
            case NavigationElements.sheet:
                let presentation = presentation(of: element, scope: added.scope)
                plan.presentations[instance] = presentation
                return Frame(instance: instance, children: presentation.presented ? element.children : [], reach: childReach)
            default:
                break
            }
            guard let config = element.repeat else {
                return Frame(instance: instance, children: element.children, reach: childReach)
            }
            // `$item` paths resolve against the enclosing item; outside one they render nothing.
            guard let pointer = config.resolvedStatePath(in: scope) else {
                #if DEBUG
                if !config.hasSupportedPath {
                    Logger.jsonRender.warning(
                        "repeat \(added.key, privacy: .public): statePath with a non-canonical index token is not supported; it renders nothing"
                    )
                }
                #endif
                return Frame(instance: instance, children: [], reach: childReach)
            }
            if added.scope == nil, let filter = Visibility.splitRepeat(element.visible).itemFilter {
                plan.itemFilters[instance] = filter
            }
            let items = state.value(at: pointer)?.arrayValue
            let children = element.children
            let expansion = Expansion(pointer: pointer, items: items ?? [], config: config, children: { _ in children })
            plan.sourceIndex[instance] = plan.repeatSources.count
            plan.repeatSources.append(RepeatSource(container: instance, pointer: pointer, config: config, count: items?.count, items: []))
            // No children of its own: the walk starts the first item.
            return Frame(instance: instance, children: [], reach: childReach, expansion: expansion)
        }

        /// The frame of a `NavigationStack`: its root content (every child but its
        /// `NavigationDestination`s), then one destination per entry of its path, identified by the
        /// entry's `id`. A stack whose `path` binds no pointer has root content only.
        private func stackFrame(for instance: Int, element: Element, scope: RepeatScope?, reach: [Int], plan: inout RenderPlan) -> Frame {
            let spec = spec
            let content = element.children.filter { spec.elements[$0]?.type != NavigationElements.destination }
            guard let pointer = NavigationElements.boundPointer("path", of: element, scope: scope),
                  RepeatConfig.hasCanonicalIndices(pointer) else {
                return Frame(instance: instance, children: content, reach: reach)
            }
            let config = RepeatConfig(statePath: .string(pointer), key: NavigationElements.entryKey)
            let items = state.value(at: pointer)?.arrayValue
            // Routes looked up once per stack, not once per entry.
            let destinations = NavigationElements.destinationsByRoute(of: element, spec: spec)
            let expansion = Expansion(pointer: pointer, items: items ?? [], config: config, children: { entry in
                NavigationElements.route(of: entry).flatMap { destinations[$0] }.map { [$0] } ?? []
            }, kind: .navigationStack)
            plan.sourceIndex[instance] = plan.repeatSources.count
            plan.repeatSources.append(RepeatSource(
                container: instance, pointer: pointer, config: config, count: items?.count, items: [], kind: .navigationStack
            ))
            return Frame(instance: instance, children: content, reach: reach, expansion: expansion)
        }

        /// Whether a `Sheet` is presented: by its `isPresented` or `item` binding's value in state,
        /// or the value either resolves to.
        private func presentation(of element: Element, scope itemScope: ItemScope?) -> Presentation {
            let scope = itemScope?.repeatScope(in: state)
            var pointers: [String] = []
            var byValue = false
            for prop in ["isPresented", "item"] {
                guard let value = element.props[prop] else { continue }
                if let pointer = NavigationElements.boundPointer(prop, of: element, scope: scope) ?? value["$state"]?.stringValue {
                    pointers.append(pointer)
                } else {
                    byValue = byValue || NavigationElements.isPresented(Expressions.resolve(value, state: state, scope: scope))
                }
            }
            let presentation = Presentation(pointers: pointers, presentedByValue: byValue, presented: false)
            return Presentation(pointers: pointers, presentedByValue: byValue, presented: presentation.isPresented(in: state))
        }

        /// Records which items a finished (or cut) repeat frame planned.
        private func finish(_ frame: Frame, plan: inout RenderPlan) {
            guard let expansion = frame.expansion, let index = plan.sourceIndex[frame.instance] else { return }
            let source = plan.repeatSources[index]
            plan.repeatSources[index] = RepeatSource(
                container: source.container, pointer: source.pointer, config: source.config, count: source.count,
                items: expansion.identities, kind: source.kind, routes: expansion.routes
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
                if watchersByKey[key] == nil {
                    watchersByKey[key] = []
                    for pointer in element.watch.keys {
                        watchingKeys[pointer, default: []].append(key)
                    }
                }
                watchingInstances.append(index)
            }
        }
        return index
    }

    /// The logical repeat items `instance` renders in, outermost first (empty outside a repeat):
    /// what its lifetime is the lifetime of (``InstanceLifetime``).
    func lineage(of instance: Int) -> [ItemAnchor] {
        var lineage: [ItemAnchor] = []
        var current: Int? = instance
        while let index = current {
            if let anchor = anchors[index] { lineage.append(anchor) }
            current = instances[index].parent
        }
        return lineage.reversed()
    }

    /// Indexes the watchers of the watching instances by their logical items, in render order.
    private mutating func indexWatchers() {
        for index in watchingInstances {
            let key = instances[index].key
            let id = WatcherID(scope: .main, key: key, items: lineage(of: index).map(\.identity))
            if watcherInstances[id] == nil { watchersByKey[key, default: []].append(id) }
            watcherInstances[id, default: []].append(index)
        }
        watchingInstances = []
    }

    /// Works out the logical item (``ItemAnchor``) of every item child: its array's logical
    /// location (enclosing items and arrays by identity) and whether each item on the way is
    /// ambiguous. Linear in the planned repeat items (times the depth of their pointers).
    private mutating func resolveAnchors(state: JSONValue) {
        guard !repeatSources.isEmpty else { return }
        var resolver = AnchorResolver(plan: self, state: state)
        var resolved: [Int: ItemAnchor] = [:]
        for (index, instance) in instances.enumerated() {
            guard instance.item != nil, let parent = instance.parent, let source = sourceIndex[parent],
                  let itemIndex = instance.scope?.index, let anchor = resolver.anchor(source: source, item: itemIndex)
            else { continue }
            resolved[index] = anchor
        }
        anchors = resolved
    }

    /// Resolves logical locations for ``resolveAnchors(state:)``, memoized per array and item.
    private struct AnchorResolver {
        let plan: RenderPlan
        let state: JSONValue
        /// The planned sources of each array pointer.
        let sourcesByPointer: [String: [Int]]
        private var arrays: [Int: (steps: [LogicalStep], positions: [ItemPosition])] = [:]
        private var items: [Int: [Int: ItemAnchor]] = [:]

        init(plan: RenderPlan, state: JSONValue) {
            self.plan = plan
            self.state = state
            var byPointer: [String: [Int]] = [:]
            for (index, source) in plan.repeatSources.enumerated() {
                byPointer[source.pointer, default: []].append(index)
            }
            sourcesByPointer = byPointer
        }

        /// The anchor of item `index` of the array of `repeatSources[source]`, when planned.
        mutating func anchor(source: Int, item index: Int) -> ItemAnchor? {
            if let known = items[source]?[index] { return known }
            let repeatSource = plan.repeatSources[source]
            guard index < repeatSource.items.count else { return nil }
            let identity = repeatSource.items[index]
            // Items the plan never looked at could share any planned item's key.
            let truncated = repeatSource.count.map { $0 > repeatSource.items.count } ?? false
            let ambiguous: Bool = switch identity {
            case .index: true
            case .key(let key, _): truncated || plan.duplicateKeys[repeatSource.container]?.contains(key) == true
            }
            let array = logicalArray(source: source)
            let anchor = ItemAnchor(
                identity: .init(array: array.steps, keyField: repeatSource.config.key, item: identity),
                positions: array.positions + [ItemPosition(
                    array: repeatSource.pointer, index: index, key: identity.key, keyField: repeatSource.config.key, isAmbiguous: ambiguous
                )]
            )
            items[source, default: [:]][index] = anchor
            return anchor
        }

        /// The logical location of the array of `repeatSources[source]`: from its enclosing item
        /// for an item-relative source, else from the state root; every array item on the way is
        /// identified the way a planned `repeat` over that array identifies it, else by position.
        private mutating func logicalArray(source: Int) -> (steps: [LogicalStep], positions: [ItemPosition]) {
            if let known = arrays[source] { return known }
            let repeatSource = plan.repeatSources[source]
            let tokens = repeatSource.pointer.isEmpty ? [] : JSONPointer.segments(repeatSource.pointer)
            var steps: [LogicalStep] = []
            var positions: [ItemPosition] = []
            var consumed = 0
            if case .object = repeatSource.config.statePath, let enclosing = enclosingAnchor(of: repeatSource.container),
               let base = plan.instances[repeatSource.container].scope?.basePath {
                let baseTokens = JSONPointer.segments(base)
                if tokens.starts(with: baseTokens) {
                    steps = enclosing.identity.array + [enclosing.step]
                    positions = enclosing.positions
                    consumed = baseTokens.count
                }
            }
            for depth in consumed..<max(consumed, tokens.count) {
                let prefix = JSONPointer.pointer(Array(tokens[..<depth]))
                let token = tokens[depth]
                guard case .array? = state.value(at: prefix), let index = Int(token) else {
                    steps.append(.member(token))
                    continue
                }
                if let anchor = plannedAnchor(array: prefix, item: index) {
                    steps = anchor.identity.array + [anchor.step]
                    positions = anchor.positions
                } else {
                    steps.append(.item(.index(index), keyedBy: nil))
                    positions.append(ItemPosition(array: prefix, index: index, key: nil, isAmbiguous: true))
                }
            }
            arrays[source] = (steps, positions)
            return (steps, positions)
        }

        /// The anchor of the repeat item the instance `container` renders in (its own item, or its
        /// nearest ancestor's).
        private mutating func enclosingAnchor(of container: Int) -> ItemAnchor? {
            var current: Int? = container
            while let index = current {
                let instance = plan.instances[index]
                if instance.item != nil, let parent = instance.parent, let source = plan.sourceIndex[parent],
                   let itemIndex = instance.scope?.index {
                    return anchor(source: source, item: itemIndex)
                }
                current = instance.parent
            }
            return nil
        }

        /// The anchor of item `index` of the array at `pointer` when a planned `repeat` expands it
        /// and planned that item; `nil` when none did, or repeats over it disagree on the key.
        private mutating func plannedAnchor(array pointer: String, item index: Int) -> ItemAnchor? {
            guard let candidates = sourcesByPointer[pointer], let first = candidates.first else { return nil }
            let keyField = plan.repeatSources[first].config.key
            guard candidates.allSatisfy({ plan.repeatSources[$0].config.key == keyField }) else { return nil }
            guard let candidate = candidates.first(where: { index < plan.repeatSources[$0].items.count }) else { return nil }
            return anchor(source: candidate, item: index)
        }
    }

    /// The array `instance` (a `repeat` element or a `NavigationStack`) expanded, if any.
    func source(of instance: Int) -> RepeatSource? {
        sourceIndex[instance].map { repeatSources[$0] }
    }

    /// Whether `instance` is below a `Sheet` (whose children are planned only while it is presented);
    /// always `false` without screen semantics.
    func isInsidePresentation(_ instance: Int, spec: Spec) -> Bool {
        guard screenSemantics else { return false }
        var current = instances[instance].parent
        while let index = current {
            if spec.elements[instances[index].key]?.type == NavigationElements.sheet { return true }
            current = instances[index].parent
        }
        return false
    }

    /// Whether `ancestor` is `instance` or one of its ancestors.
    func isAncestor(_ ancestor: Int, of instance: Int) -> Bool {
        var current: Int? = instance
        while let index = current {
            if index == ancestor { return true }
            current = instances[index].parent
        }
        return false
    }

    /// The watchers of `pointer`, in the order of their first instance (each element's in turn).
    func watchers(of pointer: String) -> [WatcherID] {
        (watchingKeys[pointer] ?? []).flatMap { watchersByKey[$0] ?? [] }
    }

    #if DEBUG
    /// Entries in the watcher indexes (test instrumentation: grows with watched pointers per
    /// element plus watchers, never pointers × rows).
    var watchIndexEntries: Int {
        watchingKeys.values.reduce(0) { $0 + $1.count } + watchersByKey.values.reduce(0) { $0 + $1.count }
    }
    #endif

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
