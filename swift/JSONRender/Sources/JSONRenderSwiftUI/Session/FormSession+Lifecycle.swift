import Foundation
import OSLog

/// The lifecycle events every laid-out screen element emits (``ComponentRegistry/screen``):
/// `appear` when one of its instances comes on screen, `disappear` when it leaves.
enum ElementLifecycle {
    static let appear = "appear"
    static let disappear = "disappear"
    /// Both events, in catalog order.
    static let events: [String] = [appear, disappear]
    /// Screen types without lifecycle events: they are attached to their parent (a menu, swipe
    /// buttons), never shown in place.
    static let attachedTypes: Set<String> = [NavigationElements.contextMenu, NavigationElements.swipeActions]

    /// Whether `element` binds a lifecycle event.
    static func binds(_ element: Element) -> Bool {
        element.on[appear] != nil || element.on[disappear] != nil
    }
}

/// A view on screen that renders an instance with lifecycle bindings (``LifecycleTrigger``).
struct LifecycleView {
    let key: String
    let lifetime: InstanceLifetime
    /// The ``JSONRenderView`` it renders in (its ``ChildPolicyRegistration``), when there is one.
    let renderView: PolicyRegistrationID?
    /// Where its chains ask for dialogs (``DialogOrigin``).
    let dialogRoot: PolicyRegistrationID?
}

/// One instance the session counts as shown (``FormSession/reconcileLifecycle(cause:previous:)``).
struct ShownInstance {
    let key: String
    let lifetime: InstanceLifetime
    /// The root generation it appeared in.
    let generation: Int
    /// Whether its appearance counts: it appeared while no stream was in progress, or the stream
    /// has ended since (``FormSession/isStreaming``). Only a counted appearance runs `appear`, and
    /// only a counted one runs `disappear` when it ends.
    var counted: Bool
    let dialogRoot: PolicyRegistrationID?
    let renderView: PolicyRegistrationID?
}

/// Where an instance is, for ordering an exit before the entry that replaces it: its element and
/// its parent instance, and inside a repeat its item's index. A row whose item is replaced (same
/// key, or another key at the same index) has the same slot as the row it replaces.
struct LifecycleSlot: Hashable {
    let key: String
    let parent: [InstancePath.Step]
    let index: Int?
}

extension FormSession {
    // MARK: Lifecycle events
    //
    // Views report only that they are on screen (``lifecycleViewAppeared(_:view:)``). Whether an
    // instance is shown is the session's call (``isLifecycleShown(_:in:mounts:)``): one of its views
    // is on screen in a JSONRenderView that still shows the session, its lifetime is live, and the
    // resolved state shows it: it and its ancestors are visible, every Tab on its path is its tab
    // view's selection, it is on the top screen of every stack on its path, and every Sheet on its
    // path is presented. The session reconciles what is shown after every state change, re-plan,
    // and (coalesced, on the next main-actor turn) change of the views on screen: exits first, then
    // entries.

    /// A view started showing the instance whose lifetime is `view.lifetime` (or shows another
    /// lifetime of it now).
    func lifecycleViewAppeared(_ view: LifecycleView, id: UUID) {
        lifecycleViews[id] = view
        scheduleLifecycleReconcile()
    }

    /// A view stopped showing its instance (it left the screen or now renders another session).
    func lifecycleViewDisappeared(_ id: UUID) {
        guard lifecycleViews.removeValue(forKey: id) != nil else { return }
        scheduleLifecycleReconcile()
    }

    /// The JSONRenderView `renderView` stopped showing the session: what it showed is forgotten,
    /// and nothing runs for it (no `disappear`, and its running lifecycle chains stop at their next
    /// step). When it shows the session again, its instances appear again.
    func lifecycleRendererWithdrawn(_ renderView: PolicyRegistrationID) {
        lifecycleViews = lifecycleViews.filter { $0.value.renderView != renderView }
        shownInstances = shownInstances.filter { $0.value.renderView != renderView }
    }

    /// Reconciles on the next main-actor turn (once for every view change until then), so a view
    /// replaced by another in one update (an exit and an entry of the same instance) changes nothing.
    private func scheduleLifecycleReconcile() {
        guard !lifecycleReconcileScheduled else { return }
        lifecycleReconcileScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            lifecycleReconcileScheduled = false
            reconcileLifecycle(cause: nil)
        }
    }

    /// Runs `body`, which assigns a stream's partial specs, with ``isStreaming`` set, and clears it
    /// when `body` returns or throws (unless it was already set), so the elements on screen then
    /// run their `appear`.
    public func streaming<T>(_ body: () async throws -> T) async rethrows -> T {
        let outer = isStreaming
        isStreaming = true
        defer { isStreaming = outer }
        return try await body()
    }

    /// A stream ended (``isStreaming`` turned `false`): every instance shown during it whose
    /// appearance didn't count appears now, in render order.
    func streamDidEnd() {
        reconcileLifecycle(cause: nil)
        let plan = renderPlan
        let pending = shownInstances.values.filter { !$0.counted && $0.generation == generation }
        for var shown in pending.sorted(by: { Self.order($0.lifetime, in: plan) < Self.order($1.lifetime, in: plan) }) {
            shown.counted = true
            shownInstances[shown.lifetime.id] = shown
            runLifecycleEvent(ElementLifecycle.appear, of: shown, cascade: LifecycleCascade())
        }
    }

    /// A new root loaded: what the old root showed is forgotten, so nothing runs for it.
    func forgetShownInstances() {
        shownInstances = [:]
        pendingLifecycleCauses = [:]
    }

    /// Whether the plan instance `instance` is shown by the resolved state (see above): it mounts,
    /// every `Tab` on its path is its tab view's selection, every screen on its path is the top of
    /// its stack (a stack's root content while its path is empty, a path entry while it is the
    /// last), and every `Sheet` on its path is presented.
    func isLifecycleShown(_ instance: Int, in plan: RenderPlan, mounts: inout MountResolver) -> Bool {
        guard mounts.isMounted(instance) else { return false }
        let spec = mounts.spec
        var current = instance
        while true {
            let node = plan.instances[current]
            let type = spec.elements[node.key]?.type
            if type == NavigationElements.sheet, !isPresentedSheet(current, in: plan, state: mounts.state) { return false }
            guard let parent = node.parent else { return true }
            switch spec.elements[plan.instances[parent].key]?.type {
            case NavigationElements.tabView? where type == NavigationElements.tab:
                if shownTab(of: parent, in: plan, mounts: &mounts) != current { return false }
            case NavigationElements.stack? where !NavigationElements.attachmentTypes.contains(type ?? ""):
                let entries = plan.source(of: parent).map { $0.kind == .navigationStack ? $0.items : [] } ?? []
                if let item = node.item {
                    if entries.last != item { return false }
                } else if !entries.isEmpty {
                    return false
                }
            default:
                break
            }
            current = parent
        }
    }

    /// Whether the `Sheet` instance `sheet` is presented (`isPresented` or `item`).
    private func isPresentedSheet(_ sheet: Int, in plan: RenderPlan, state: JSONValue) -> Bool {
        guard let element = storedSpecValue?.elements[plan.instances[sheet].key] else { return false }
        let scope = scope(of: sheet, in: plan, state: state)
        return ["isPresented", "item"].contains { prop in
            let value: JSONValue?
            if let pointer = NavigationElements.boundPointer(prop, of: element, scope: scope) {
                value = state.value(at: pointer)
            } else {
                value = localValues.value(prop, at: plan.path(to: sheet))
                    ?? Expressions.resolve(element.props[prop], state: state, scope: scope)
            }
            return NavigationElements.isPresented(value)
        }
    }

    /// Brings what is shown in line with the views on screen and the resolved state: instances that
    /// stopped being shown exit (`disappear`), then instances that started entering (`appear`).
    ///
    /// `cause` is the cascade of the state change being reconciled, when a lifecycle chain made it:
    /// what that change shows or hides belongs to it. With `previous` (that change's plan and state
    /// before), the bound instances it starts showing that no view shows yet (a new row, a tab not
    /// built yet) are noted, so their entry belongs to it when their view comes. Anything else
    /// (the user scrolling, a host change, a stream) starts a new cascade.
    func reconcileLifecycle(cause: LifecycleCascade?, previous: (plan: RenderPlan?, state: JSONValue)? = nil) {
        guard !lifecycleViews.isEmpty || !shownInstances.isEmpty || cause != nil, let spec = storedSpecValue else { return }
        let plan = renderPlan
        let state = store.peek(at: "") ?? .object([:])
        var mounts = MountResolver(plan: plan, spec: spec, state: state)
        var target: [UInt64: LifecycleView] = [:]
        for view in lifecycleViews.values where target[view.lifetime.id] == nil && view.lifetime.isLive {
            if let renderView = view.renderView, committedPolicies[renderView] == nil { continue }
            guard spec.elements[view.key].map(ElementLifecycle.binds) == true,
                  let instance = plan.instance(at: view.lifetime.path),
                  isLifecycleShown(instance, in: plan, mounts: &mounts) else { continue }
            target[view.lifetime.id] = view
        }
        let exits = shownInstances.values.filter { target[$0.lifetime.id] == nil }
            .sorted { Self.order($0.lifetime, in: plan) < Self.order($1.lifetime, in: plan) }
        let entries = target.values.filter { shownInstances[$0.lifetime.id] == nil }
            .sorted { Self.order($0.lifetime, in: plan) < Self.order($1.lifetime, in: plan) }
        for shown in exits {
            shownInstances[shown.lifetime.id] = nil
            let cascade = cause ?? pendingLifecycleCauses.removeValue(forKey: shown.lifetime.path) ?? LifecycleCascade()
            if shown.counted { runLifecycleEvent(ElementLifecycle.disappear, of: shown, cascade: cascade) }
        }
        for view in entries {
            let shown = ShownInstance(
                key: view.key, lifetime: view.lifetime, generation: generation, counted: !isStreaming,
                dialogRoot: view.dialogRoot, renderView: view.renderView
            )
            shownInstances[view.lifetime.id] = shown
            let pending = pendingLifecycleCauses.removeValue(forKey: view.lifetime.path)
            if shown.counted { runLifecycleEvent(ElementLifecycle.appear, of: shown, cascade: cause ?? pending ?? LifecycleCascade()) }
        }
        if let cause, let previous { notePendingCauses(cause, previous: previous, plan: plan, mounts: &mounts, shown: target) }
    }

    /// Notes `cause` for the bound instances the change shows (shown now, not before) that no view
    /// shows yet.
    private func notePendingCauses(
        _ cause: LifecycleCascade, previous: (plan: RenderPlan?, state: JSONValue), plan: RenderPlan,
        mounts: inout MountResolver, shown: [UInt64: LifecycleView]
    ) {
        guard let spec = storedSpecValue else { return }
        let shownPaths = Set(shown.values.map(\.lifetime.path))
        var before = previous.plan.map { MountResolver(plan: $0, spec: spec, state: previous.state) }
        for (key, element) in spec.elements where ElementLifecycle.binds(element) {
            for instance in plan.instancesByKey[key] ?? [] {
                let path = plan.path(to: instance)
                guard !shownPaths.contains(path), isLifecycleShown(instance, in: plan, mounts: &mounts) else { continue }
                var wasShown = false
                if var old = before, let previousPlan = previous.plan, let index = previousPlan.instance(at: path) {
                    wasShown = isLifecycleShown(index, in: previousPlan, mounts: &old)
                    before = old
                }
                if !wasShown { pendingLifecycleCauses[path] = cause }
            }
        }
    }

    /// Render order of a lifetime's instance (instances no longer planned last).
    private static func order(_ lifetime: InstanceLifetime, in plan: RenderPlan) -> (Int, UInt64) {
        (plan.instance(at: lifetime.path) ?? Int.max, lifetime.id)
    }

    /// The slot of an instance (``LifecycleSlot``), from where its item is or last was.
    private func slot(of shown: ShownInstance) -> LifecycleSlot {
        let path = shown.lifetime.path
        let index: Int? = path.steps.last?.item == nil ? nil
            : (shown.lifetime.isLive ? (itemScope(at: path) ?? nil)?.index : shown.lifetime.lastScope?.index)
        return LifecycleSlot(key: shown.key, parent: Array(path.steps.dropLast()), index: index)
    }

    /// Runs the instance's `event` bindings as a chain on the next main-actor turn, when the session
    /// still renders the same root, the element still binds the event, and the JSONRenderView it
    /// was shown in still shows the session. An `appear` asked for before a stream started and
    /// still waiting when it did waits for the stream's end. Params resolve against the instance's
    /// repeat item like an event's.
    ///
    /// Each step checks again that the root and the JSONRenderView are the same, so a chain whose
    /// handler awaited while the view went away writes nothing more. An `appear` chain stops once
    /// its instance ends (its row removed, its screen popped). A `disappear` chain of an instance
    /// that ended runs with its item's last value and index (``ActionOrigin/outlivesLifetimes``):
    /// host actions and writes to literal paths run, state actions whose destination is computed
    /// from the item stop it; and once another lifecycle chain started in its slot (the row that
    /// replaced it appeared), it stops at its next step, so an exit whose handler awaited never
    /// overwrites what the entry set up.
    ///
    /// The run belongs to `cascade`, which bounds how often one instance and how many in all run
    /// lifecycle events because of each other's changes (``LifecycleCascade``).
    func runLifecycleEvent(_ event: String, of shown: ShownInstance, cascade: LifecycleCascade) {
        let lifetime = shown.lifetime
        let path = lifetime.path
        let generation = shown.generation
        let key = shown.key
        let root = shown.dialogRoot
        let renderView = shown.renderView
        let disappearing = event == ElementLifecycle.disappear
        let slot = slot(of: shown)
        #if DEBUG
        lifecycleEventsRequested += 1
        #endif
        Task { [weak self] in
            guard let self, generation == self.generation, let bindings = spec?.elements[key]?.on[event], !bindings.isEmpty
            else { return }
            let isCurrentView = { renderView.map { self.committedPolicies[$0] != nil } ?? true }
            guard isCurrentView() else { return }
            if !disappearing, isStreaming {
                // Asked for before the stream started: it appears when the stream ends.
                if shownInstances[lifetime.id] != nil { shownInstances[lifetime.id]?.counted = false }
                return
            }
            guard cascade.admit(path: path, event: event, limit: renderLimits.maxCascadeRuns) else {
                #if DEBUG
                refusedLifecycleRuns += 1
                #endif
                return
            }
            #if DEBUG
            lifecycleRuns.append((key, event, path))
            #endif
            let epoch = (lifecycleSlotEpochs[slot] ?? 0) + 1
            lifecycleSlotEpochs[slot] = epoch
            var origin: ActionOrigin?
            if actsAsInstance(path) {
                origin = self.origin(for: lifetime)
                if disappearing { origin?.outlivesLifetimes = true }
            }
            await LifecycleCascade.$current.withValue(cascade) {
                await DialogOrigin.$current.withValue(root) {
                    await actions.run(bindings, origin: origin, trigger: path, while: {
                        guard !Task.isCancelled, generation == self.generation, isCurrentView() else { return false }
                        if disappearing { return self.lifecycleSlotEpochs[slot] == epoch }
                        return lifetime.isLive || origin?.retiredItself == true
                    })
                }
            }
        }
    }
}

/// The lifecycle runs one cause led to. A cause is a state change from outside the lifecycle
/// chains (the user, the host, a stream) or a view coming on screen or leaving it (scrolling, the
/// platform showing a screen again); the runs it sets off are its cascade. A state change a
/// lifecycle chain makes (in the chain's task, or a task inheriting its task-local values) belongs
/// to the chain's cascade, and so do the exits and entries it causes: those the session reconciles
/// with that change, and the entries of the instances it started showing that no view showed yet,
/// whenever their view comes (a row it added, a tab it selected that isn't built yet). A
/// change that shows or hides nothing else (an impression counter) passes the cascade to nobody,
/// and a delayed view callback (a removal transition) is not a cause: what is shown follows state.
///
/// One cascade runs each instance's `appear` (and each one's `disappear`) at most
/// ``maxRunsPerInstance`` times, and at most ``RenderLimits/maxCascadeRuns`` lifecycle runs in
/// all: an `appear` that hides its own element and a `disappear` that shows it again, or an
/// `appear` that replaces its own row, stop after a few rounds; an `appear` that adds a row which
/// appears and adds another stops at the total (or once the rows are cut off by the render
/// limits). Past a limit nothing more runs in the cascade (logged once).
@MainActor
final class LifecycleCascade {
    @TaskLocal static var current: LifecycleCascade?

    /// How many times one cascade runs the same event of the same instance.
    static let maxRunsPerInstance = 4

    private var runs = 0
    private var perInstance: [ContainerChain: Int] = [:]
    private var isExhausted = false

    /// Whether `event` of the instance at `path` may run in this cascade (counting it when it may).
    func admit(path: InstancePath, event: String, limit: Int) -> Bool {
        let chain = ContainerChain(path: path, event: event)
        let count = perInstance[chain, default: 0]
        guard runs < limit, count < Self.maxRunsPerInstance else {
            if !isExhausted {
                isExhausted = true
                Logger.jsonRender.warning(
                    "\(event, privacy: .public) of \(path.description, privacy: .public): lifecycle events keep setting each other off; no more run for this change (\(self.runs) runs)"
                )
            }
            return false
        }
        runs += 1
        perInstance[chain] = count + 1
        return true
    }
}
