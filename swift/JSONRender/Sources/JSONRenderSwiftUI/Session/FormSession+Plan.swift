import Observation

/// One planned child of an element instance, as its container renders it.
struct PlannedChild: Hashable, Identifiable {
    let key: String
    /// On the children of a `repeat` element: the item they render.
    let item: ItemIdentity?
    /// The repeat item the child resolves in (its own or the nearest enclosing one).
    let scope: RenderPlan.ItemScope?
    /// The item filter of the `repeat` parent (its `visible` conditions on `$item`/`$index`).
    let itemFilter: JSONValue?

    var id: InstancePath.Step { InstancePath.Step(key: key, item: item) }
}

/// The planned children of one container instance, observed separately: a container re-renders
/// when its own children change (an item inserted, removed or moved), not when another
/// container's do, and not when an item's data changes.
@MainActor
@Observable
final class PlanNode {
    private(set) var children: [PlannedChild] = []
    /// Some of its children or repeat items were cut off by the render limits.
    private(set) var isCut = false

    /// How many children are rows for `endReached` (the repeat items, else all).
    var rowCount: Int {
        let items = children.reduce(0) { $0 + ($1.item == nil ? 0 : 1) }
        return items > 0 ? items : children.count
    }

    func update(children: [PlannedChild], isCut: Bool) {
        if self.children != children { self.children = children }
        if self.isCut != isCut { self.isCut = isCut }
    }
}

extension FormSession {
    // MARK: Plan

    /// Which parts of the spec render within ``renderLimits``, with the session's
    /// committed child policies and the current state of the arrays it repeats. Rebuilt eagerly whenever
    /// one of them changes (a state change only when it inserts, removes or moves a planned
    /// item), never while views update; reading it observes nothing (containers observe their
    /// ``PlanNode``).
    var renderPlan: RenderPlan {
        renderPlanCache ?? rebuildPlan()
    }

    /// The plan with other limits than ``renderLimits`` (not cached; for diagnostics and tests).
    func renderPlan(limits: RenderLimits) -> RenderPlan {
        guard !limits.plansLike(planningLimits) else { return renderPlan }
        return RenderPlan(
            spec: spec, state: store.peek(at: "") ?? .object([:]), limits: limits, childPolicies: planningPolicies,
            screenSemantics: hasScreenSemantics
        )
    }

    /// Builds the plan from the current spec, limits, policy and state, and updates the
    /// containers' ``PlanNode``s.
    @discardableResult
    func rebuildPlan() -> RenderPlan {
        let spec = storedSpecValue
        // Unobserved copies: views never depend on the plan as a whole.
        let plan = RenderPlan(
            spec: spec, state: store.peek(at: "") ?? .object([:]), limits: planningLimits, childPolicies: planningPolicies,
            screenSemantics: hasScreenSemantics
        )
        notePresentations(from: renderPlanCache, to: plan)
        renderPlanCache = plan
        planRevision &+= 1
        #if DEBUG
        planBuilds += 1
        #endif
        refreshNodes(plan, spec: spec)
        return plan
    }

    /// The planned children of the container instance at `path`; `nil` when it is not planned.
    func planNode(at path: InstancePath) -> PlanNode? {
        _ = renderPlan
        return planNodes[path]
    }

    /// Updates the node of every planned container (an instance whose element lists children
    /// its component renders), so only containers whose children changed re-render.
    private func refreshNodes(_ plan: RenderPlan, spec: Spec?) {
        guard spec != nil else {
            for node in planNodes.values { node.update(children: [], isCut: false) }
            planNodes = [:]
            transitionParents = []
            renderedTransitions = [:]
            return
        }
        let paths = plan.allPaths()
        var live: Set<InstancePath> = []
        var transitionParents: Set<InstancePath> = []
        for index in plan.containers {
            var hasTransitionChild = false
            let children = plan.children[index].map { child in
                let planned = plan.instances[child]
                #if DEBUG
                transitionIndexChecks += 1
                #endif
                if !hasTransitionChild, spec?.elements[planned.key]?.props["transition"] != nil { hasTransitionChild = true }
                return PlannedChild(key: planned.key, item: planned.item, scope: planned.scope, itemFilter: plan.itemFilter(of: child))
            }
            let path = paths[index]
            if hasTransitionChild { transitionParents.insert(path) }
            let node = planNodes[path] ?? PlanNode()
            node.update(children: children, isCut: plan.cut.contains(index))
            planNodes[path] = node
            live.insert(path)
        }
        for (path, node) in planNodes where !live.contains(path) {
            node.update(children: [], isCut: false)
            planNodes[path] = nil
        }
        self.transitionParents = transitionParents
        renderedTransitions = renderedTransitions.filter { $0.key == .empty || transitionParents.contains($0.key) }
    }

    /// Where the repeat item of the instance at `path` is now: `.some(nil)` for a planned
    /// instance outside a repeat, `nil` when the plan no longer contains the instance.
    func itemScope(at path: InstancePath) -> RenderPlan.ItemScope?? {
        let plan = renderPlan
        guard let instance = plan.instance(at: path) else { return nil }
        return .some(plan.instances[instance].scope)
    }

    /// Whether the current spec exceeds the render limits, so some elements (or repeat items)
    /// are not rendered, validated or watched. DEBUG builds also draw a placeholder where they
    /// were cut off, and every build logs a warning.
    public var isRenderTruncated: Bool { !renderPlan.truncations.isEmpty }

    // MARK: Repeat sources

    /// Whether `change` inserted, removed or moved an item the plan expanded (or changed the
    /// length of an expanded array, a stack's path included), or presented or dismissed a `Sheet`,
    /// so the plan must be rebuilt. A write inside one item checks that item's key only; typing in
    /// a row never re-plans.
    func changeAffectsRepeats(_ change: StateStore.Change) -> Bool {
        guard let plan = renderPlanCache else { return false }
        // Canonical like the sources: `/groups/0foo` writes the item `/groups/0`.
        let canonical = change.pointers.map { JSONPointer.canonical($0, in: change.newState) }
        if !plan.presentations.isEmpty {
            for instance in Set(presentationIndex(of: plan).related(to: canonical)) {
                guard let presentation = plan.presentations[instance] else { continue }
                if presentation.isPresented(in: change.newState) != presentation.presented { return true }
            }
        }
        guard !plan.repeatSources.isEmpty else { return false }
        let written = canonical.map(PointerPath.init)
        // Only the sources at, above or below a written location.
        for index in repeatSourceIndex(of: plan).related(to: canonical) {
            let source = plan.repeatSources[index]
            #if DEBUG
            repeatSourcesConsidered += 1
            #endif
            let sourcePath = PointerPath(source.pointer)
            for pointer in written {
                switch pointer.relation(to: sourcePath) {
                case .unrelated:
                    continue
                case .item(let index), .slot(let index):
                    let items = change.newState.value(at: source.pointer)?.arrayValue
                    if items?.count != source.count { return true }
                    guard let items, index < source.items.count, index < items.count else { continue }
                    if !source.matches(items[index], at: index) { return true }
                case .whole:
                    if repeatSourceChanged(source, state: change.newState) { return true }
                }
            }
        }
        return false
    }

    /// The plan's `Sheet` instances by the pointer that presents them (built once per plan).
    private func presentationIndex(of plan: RenderPlan) -> PointerIndex<Int> {
        if let cached = presentationIndexCache, cached.revision == planRevision { return cached.index }
        var index = PointerIndex<Int>()
        for (instance, presentation) in plan.presentations {
            for pointer in presentation.pointers { index.insert(instance, at: pointer) }
        }
        presentationIndexCache = (planRevision, index)
        return index
    }

    /// The plan's repeat sources by pointer (built once per plan).
    func repeatSourceIndex(of plan: RenderPlan) -> PointerIndex<Int> {
        if let cached = repeatSourceIndexCache, cached.revision == planRevision { return cached.index }
        var index = PointerIndex<Int>()
        for (offset, source) in plan.repeatSources.enumerated() { index.insert(offset, at: source.pointer) }
        repeatSourceIndexCache = (planRevision, index)
        return index
    }

    private func repeatSourceChanged(_ source: RenderPlan.RepeatSource, state: JSONValue) -> Bool {
        let items = state.value(at: source.pointer)?.arrayValue
        guard items?.count == source.count else { return true }
        guard let items else { return false }
        for index in source.items.indices where index < items.count {
            if !source.matches(items[index], at: index) { return true }
        }
        return false
    }

    // MARK: Child policy

    /// Records the child policy of the registry a view renders with. When the set of committed
    /// policies changes, the session re-plans and reconciles validation, unbound values, watchers
    /// and container chains with the new membership before returning. Called by
    /// ``JSONRenderView`` outside view updates, whenever its registry changes.
    func commit(_ policy: ChildPolicy, for view: PolicyRegistrationID) {
        committedPolicies[view] = policy
        reconcileCommittedPolicies()
    }

    /// Forgets the policy of a view that is gone, and reconciles with the views that remain before
    /// returning: what only the withdrawn view could render leaves the plan (and stops being
    /// validated, watched and kept) at once. When no view remains, the membership is kept, so
    /// values survive the last view going away and coming back.
    func withdrawPolicy(for view: PolicyRegistrationID) {
        lifecycleRendererWithdrawn(view)
        guard committedPolicies.removeValue(forKey: view) != nil, !committedPolicies.isEmpty else { return }
        reconcileCommittedPolicies()
    }

    private func reconcileCommittedPolicies() {
        let effective = Set(committedPolicies.values)
        guard !effective.isEmpty, effective != Set(planningPolicies) else { return }
        planningPolicies = Array(effective)
        childPolicies = planningPolicies
        planDidChange()
    }
}

extension ItemIdentity {
    /// The key the item is identified by; `nil` for an item identified by its index.
    var key: String? {
        if case .key(let key, _) = self { key } else { nil }
    }

    /// Whether an item whose key is now `key` still has this identity (occurrences of
    /// duplicates are unchanged as long as every key is).
    func matches(key: String?) -> Bool {
        switch self {
        case .key(let own, _): own == key
        case .index: key == nil
        }
    }
}

/// A JSON Pointer's tokens, for telling whether a write can affect a location. Numeric tokens are
/// compared as numbers (`/a/01` is `/a/1`), and `-` (an append) matches any index.
struct PointerPath {
    let tokens: [String]

    init(_ pointer: String) {
        tokens = pointer.isEmpty || pointer == "/" ? [] : JSONPointer.segments(pointer)
    }

    enum Relation: Equatable {
        /// Neither contains the other.
        case unrelated
        /// The write is the location or one of its ancestors (or appends to it).
        case whole
        /// The write is inside the element `index` of the array at the location.
        case item(Int)
        /// The write replaces (or clears) the element `index` of the array at the location itself.
        case slot(Int)
    }

    /// How a write at this path relates to the array at `location`.
    func relation(to location: PointerPath) -> Relation {
        for (own, other) in zip(tokens, location.tokens) where !Self.sameToken(own, other) {
            return .unrelated
        }
        guard tokens.count > location.tokens.count else { return .whole }
        let next = tokens[location.tokens.count]
        guard JSONPointer.isNumericToken(next), let index = Int(next) else { return .whole }
        return tokens.count == location.tokens.count + 1 ? .slot(index) : .item(index)
    }

    private static func sameToken(_ lhs: String, _ rhs: String) -> Bool {
        if lhs == rhs || lhs == "-" || rhs == "-" { return true }
        guard JSONPointer.isNumericToken(lhs), JSONPointer.isNumericToken(rhs) else { return false }
        return Int(lhs) == Int(rhs)
    }
}
