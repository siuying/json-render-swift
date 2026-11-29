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
    /// The view left the screen because the state stopped showing its instance (hidden by
    /// `visible`, its tab deselected), or it is a `Sheet`'s placeholder: it stands for the
    /// instance until its lifetime ends, so the state alone decides when the instance shows again
    /// (or, for a sheet, when it is dismissed).
    var isDormant = false
}

/// One instance the session counts as shown (``FormSession/reconcileLifecycle(cause:previous:holdingEntries:)``).
struct ShownInstance {
    let key: String
    let lifetime: InstanceLifetime
    /// The root generation it appeared in.
    let generation: Int
    /// Whether its appearance counts: it appeared while no stream was in progress, or the stream
    /// has ended since (``FormSession/isStreaming``). Only a counted appearance runs `appear`, and
    /// only a counted one runs `disappear` when it ends.
    var counted: Bool
    /// The view whose JSONRenderView shows it (another of its views takes over when that
    /// JSONRenderView goes away).
    var dialogRoot: PolicyRegistrationID?
    var renderView: PolicyRegistrationID?
}

/// Where an instance is, for ordering an exit before the entry that replaces it: its element and
/// its parent instance, and inside a repeat its item's index. A row whose item is replaced (same
/// key, or another key at the same index) has the same slot as the row it replaces.
struct LifecycleSlot: Hashable {
    let key: String
    let parent: [InstancePath.Step]
    let index: Int?
}

/// Entries of an element that a lifecycle chain's change caused before their views existed: the
/// next `remaining` lifetimes of the element made after the change (`after`) enter in `cascade`.
struct PendingLifecycleCause {
    let cascade: LifecycleCascade
    var remaining: Int
    let after: UInt64
}

/// What one reconcile pass reads, each at most once: mounts, and the shown tab of each tab view.
struct LifecyclePass {
    var mounts: MountResolver
    var shownTabs: [Int: Int?] = [:]
}

extension FormSession {
    // MARK: Lifecycle events
    //
    // Views report only that they are on screen (``lifecycleViewAppeared(_:id:)``). Whether an
    // instance is shown is the session's call (``isLifecycleShown(_:in:pass:)``): one of its views
    // is on screen in a JSONRenderView that still shows the session, its lifetime is live, and the
    // resolved state shows it. The session reconciles what is shown after state changes that can
    // change that (``lifecycleReads``), unbound navigation writes, re-plans, and (coalesced, on the
    // next main-actor turn) changes of the views on screen: exits first, then entries.

    /// Props whose unbound values decide what shows (a tab view's selection, a stack's path, a
    /// sheet's presentation).
    static let lifecycleLocalProps: Set<String> = ["selection", "path", "isPresented", "item"]

    /// A view started showing the instance whose lifetime is `view.lifetime` (or shows another
    /// lifetime of it now).
    func lifecycleViewAppeared(_ view: LifecycleView, id: UUID) {
        lifecycleViews = lifecycleViews.filter { !($0.value.isDormant && $0.value.lifetime.id == view.lifetime.id) }
        lifecycleViews[id] = view
        scheduleLifecycleReconcile()
    }

    /// A view stopped showing its instance (it left the screen or now renders another session).
    /// When the state no longer shows the instance (it already exited), or the view is a `Sheet`'s
    /// placeholder, the registration stays, dormant (``LifecycleView/isDormant``).
    func lifecycleViewDisappeared(_ id: UUID) {
        guard var view = lifecycleViews[id] else { return }
        let others = lifecycleViews.contains { $0.key != id && $0.value.lifetime.id == view.lifetime.id }
        let isSheet = storedSpecValue?.elements[view.key]?.type == NavigationElements.sheet
        if view.lifetime.isLive, !others, isSheet || shownInstances[view.lifetime.id] == nil {
            view.isDormant = true
            lifecycleViews[id] = view
            return
        }
        lifecycleViews[id] = nil
        scheduleLifecycleReconcile()
    }

    /// An unbound value changed (a native tab tap or `selectTab` on an unbound tab view, ...):
    /// one that decides what shows reconciles like a state change.
    func localValueDidChange(_ prop: String) {
        guard Self.lifecycleLocalProps.contains(prop), !lifecycleViews.isEmpty || !shownInstances.isEmpty else { return }
        reconcileLifecycle(cause: LifecycleCascade.current)
    }

    /// The JSONRenderView `renderView` stopped showing the session. Its views are forgotten; an
    /// instance another JSONRenderView still shows stays shown (counted as it was), anything else
    /// is dropped without running anything (no `disappear`, and its running lifecycle chains stop
    /// at their next step). When it shows the session again, its instances appear again.
    func lifecycleRendererWithdrawn(_ renderView: PolicyRegistrationID) {
        lifecycleViews = lifecycleViews.filter { $0.value.renderView != renderView }
        for (id, shown) in shownInstances where shown.renderView == renderView {
            if let survivor = lifecycleViews.values.first(where: { $0.lifetime.id == id }) {
                shownInstances[id]?.renderView = survivor.renderView
                shownInstances[id]?.dialogRoot = survivor.dialogRoot
            } else {
                shownInstances[id] = nil
            }
        }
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

    /// Runs `body`, which assigns a stream's partial specs, with ``isStreaming`` set. Overlapping
    /// and nested calls share it: it is cleared (back to what it was before the first) when the
    /// last of them returns or throws, so the elements on screen then run their `appear`.
    public func streaming<T>(_ body: () async throws -> T) async rethrows -> T {
        if streamingScopes == 0 { streamingWasSet = isStreaming }
        streamingScopes += 1
        isStreaming = true
        defer {
            streamingScopes -= 1
            if streamingScopes == 0 { isStreaming = streamingWasSet }
        }
        return try await body()
    }

    /// A stream ended (``isStreaming`` turned `false`): every instance shown now whose appearance
    /// didn't count appears, in render order.
    func streamDidEnd() {
        reconcileLifecycle(cause: nil, holdingEntries: true)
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

    /// Whether the plan instance `instance` is shown by the resolved state: it mounts, and on its
    /// path every `Tab` is its tab view's shown tab and every screen the top of its stack (a
    /// stack's root content while its path is empty, a path entry while it is the last), up to
    /// the nearest `Sheet`: a presented sheet and its content show until it is dismissed, whatever
    /// happens to the screen that presented it.
    func isLifecycleShown(_ instance: Int, in plan: RenderPlan, pass: inout LifecyclePass) -> Bool {
        #if DEBUG
        lifecycleShownChecks += 1
        #endif
        guard pass.mounts.isMounted(instance) else { return false }
        let spec = pass.mounts.spec
        var current = instance
        while true {
            let node = plan.instances[current]
            let type = spec.elements[node.key]?.type
            if type == NavigationElements.sheet { return isPresentedSheet(current, in: plan, state: pass.mounts.state) }
            guard let parent = node.parent else { return true }
            switch spec.elements[plan.instances[parent].key]?.type {
            case NavigationElements.tabView? where type == NavigationElements.tab:
                let shown: Int?
                if let known = pass.shownTabs[parent] {
                    shown = known
                } else {
                    shown = shownTab(of: parent, in: plan, mounts: &pass.mounts)
                    pass.shownTabs[parent] = .some(shown)
                }
                if shown != current { return false }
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

    /// The element keys that bind a lifecycle event in the current spec (computed once per spec).
    func lifecycleBoundKeys() -> [String] {
        guard let spec = storedSpecValue else { return [] }
        if let cached = lifecycleKeysCache, cached.digest == spec.digest { return cached.keys }
        let keys = spec.elements.filter { ElementLifecycle.binds($0.value) }.map(\.key).sorted()
        lifecycleKeysCache = (spec.digest, keys)
        return keys
    }

    /// Whether a state change can change what is shown: it writes a pointer that a `visible`
    /// condition, a stack path, a tab selection or a sheet presentation reads (an item-scoped one
    /// reads the arrays repeats expand), or a shown lifetime ended.
    func lifecycleMayChange(_ change: StateStore.Change) -> Bool {
        if shownInstances.values.contains(where: { !$0.lifetime.isLive }) { return true }
        return !lifecycleReads().related(to: change.pointers).isEmpty
    }

    /// What decides visibility and navigation, by pointer (rebuilt once per plan).
    private func lifecycleReads() -> PointerIndex<Bool> {
        if let cached = lifecycleReadsCache, cached.revision == planRevision { return cached.index }
        var index = PointerIndex<Bool>()
        var readsItems = false
        func collect(_ value: JSONValue?) {
            switch value {
            case .object(let members)?:
                for name in ["$state", "$bindState"] { if let pointer = members[name]?.stringValue { index.insert(true, at: pointer) } }
                if members["$item"] != nil || members["$index"] != nil || members["$bindItem"] != nil { readsItems = true }
                for member in members.values { collect(member) }
            case .array(let items)?:
                for item in items { collect(item) }
            default:
                break
            }
        }
        for element in (storedSpecValue?.elements ?? [:]).values {
            collect(element.visible)
            switch element.type {
            case NavigationElements.tabView: collect(element.props["selection"])
            case NavigationElements.stack: collect(element.props["path"])
            case NavigationElements.sheet: collect(element.props["isPresented"]); collect(element.props["item"])
            default: break
            }
        }
        let plan = renderPlan
        for source in plan.repeatSources where readsItems || source.kind == .navigationStack {
            index.insert(true, at: source.pointer)
        }
        lifecycleReadsCache = (planRevision, index)
        return index
    }

    /// Brings what is shown in line with the views on screen and the resolved state: instances that
    /// stopped being shown exit (`disappear`), then instances that started entering (`appear`).
    ///
    /// `cause` is the cascade of the change being reconciled, when a lifecycle chain made it: what
    /// that change shows or hides belongs to it. The entries it causes before their views exist
    /// are noted per element (``PendingLifecycleCause``): one for each shown lifetime it retired (a
    /// row replaced, even at the same path) and, with `previous` (the plan before a re-plan), one
    /// for each instance it added to an element. Anything else (the user scrolling, a host change,
    /// a stream) starts a new cascade. `holdingEntries` records entries without running them (the
    /// stream's end runs them all in order).
    func reconcileLifecycle(cause: LifecycleCascade?, previous: RenderPlan? = nil, holdingEntries: Bool = false) {
        guard !lifecycleViews.isEmpty || !shownInstances.isEmpty || cause != nil, let spec = storedSpecValue else { return }
        #if DEBUG
        lifecycleReconciles += 1
        #endif
        let plan = renderPlan
        let state = store.peek(at: "") ?? .object([:])
        var pass = LifecyclePass(mounts: MountResolver(plan: plan, spec: spec, state: state))
        var target: [UInt64: LifecycleView] = [:]
        lifecycleViews = lifecycleViews.filter { !$0.value.isDormant || $0.value.lifetime.isLive }
        for view in lifecycleViews.values where target[view.lifetime.id] == nil && view.lifetime.isLive {
            if let renderView = view.renderView, committedPolicies[renderView] == nil { continue }
            guard spec.elements[view.key].map(ElementLifecycle.binds) == true,
                  let instance = plan.instance(at: view.lifetime.path),
                  isLifecycleShown(instance, in: plan, pass: &pass) else { continue }
            target[view.lifetime.id] = view
        }
        let exits = shownInstances.values.filter { target[$0.lifetime.id] == nil }
            .sorted { Self.order($0.lifetime, in: plan) < Self.order($1.lifetime, in: plan) }
        let entries = target.values.filter { shownInstances[$0.lifetime.id] == nil }
            .sorted { Self.order($0.lifetime, in: plan) < Self.order($1.lifetime, in: plan) }
        if let cause {
            // Entries this change causes later: the replacements of what it retired, and what it added.
            var added: [String: Int] = [:]
            for shown in exits where !shown.lifetime.isLive { added[shown.key, default: 0] += 1 }
            if let previous {
                for key in lifecycleBoundKeys() {
                    let gained = (plan.instancesByKey[key]?.count ?? 0) - (previous.instancesByKey[key]?.count ?? 0)
                    if gained > 0 { added[key, default: 0] += gained }
                }
            }
            for (key, count) in added {
                pendingLifecycleCauses[key] = PendingLifecycleCause(cascade: cause, remaining: count, after: InstanceLifetime.lastID)
            }
        }
        for shown in exits {
            shownInstances[shown.lifetime.id] = nil
            if shown.counted { runLifecycleEvent(ElementLifecycle.disappear, of: shown, cascade: cause ?? LifecycleCascade()) }
        }
        for view in entries {
            let shown = ShownInstance(
                key: view.key, lifetime: view.lifetime, generation: generation, counted: !isStreaming && !holdingEntries,
                dialogRoot: view.dialogRoot, renderView: view.renderView
            )
            shownInstances[view.lifetime.id] = shown
            let pending = takePendingCause(for: view)
            if shown.counted { runLifecycleEvent(ElementLifecycle.appear, of: shown, cascade: cause ?? pending ?? LifecycleCascade()) }
        }
    }

    /// The cascade an entry of `view` belongs to when a lifecycle chain's earlier change caused it
    /// (its lifetime was made after that change), counting it.
    private func takePendingCause(for view: LifecycleView) -> LifecycleCascade? {
        guard var pending = pendingLifecycleCauses[view.key], view.lifetime.id > pending.after else { return nil }
        pending.remaining -= 1
        pendingLifecycleCauses[view.key] = pending.remaining > 0 ? pending : nil
        return pending.cascade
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
    /// overwrites what the entry set up. A slot's record lives only while its latest chain runs.
    ///
    /// The run belongs to `cascade`, which bounds how often one instance and how many in all run
    /// lifecycle events because of each other's changes (``LifecycleCascade``).
    func runLifecycleEvent(_ event: String, of shown: ShownInstance, cascade: LifecycleCascade) {
        let lifetime = shown.lifetime
        let path = lifetime.path
        let generation = shown.generation
        let key = shown.key
        let disappearing = event == ElementLifecycle.disappear
        let slot = slot(of: shown)
        #if DEBUG
        lifecycleEventsRequested += 1
        #endif
        Task { [weak self] in
            guard let self, generation == self.generation, let bindings = spec?.elements[key]?.on[event], !bindings.isEmpty
            else { return }
            // The record may have moved to another JSONRenderView since (or be gone with its own).
            let current = shownInstances[lifetime.id] ?? shown
            let renderView = current.renderView
            let isCurrentView = { renderView.map { self.committedPolicies[$0] != nil } ?? true }
            guard isCurrentView() else { return }
            if !disappearing {
                guard shownInstances[lifetime.id] != nil else { return }
                if isStreaming {
                    // Asked for before the stream started: it appears when the stream ends.
                    shownInstances[lifetime.id]?.counted = false
                    return
                }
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
            nextLifecycleEpoch &+= 1
            let epoch = nextLifecycleEpoch
            lifecycleSlotEpochs[slot] = epoch
            defer { if lifecycleSlotEpochs[slot] == epoch { lifecycleSlotEpochs[slot] = nil } }
            var origin: ActionOrigin?
            if actsAsInstance(path) {
                origin = self.origin(for: lifetime)
                if disappearing { origin?.outlivesLifetimes = true }
            }
            await LifecycleCascade.$current.withValue(cascade) {
                await DialogOrigin.$current.withValue(current.dialogRoot) {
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
