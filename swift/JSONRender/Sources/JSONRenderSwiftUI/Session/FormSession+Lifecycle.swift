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

/// One instance with lifecycle bindings that is on screen: the views showing it (usually one).
struct ShownInstance {
    let key: String
    let lifetime: InstanceLifetime
    /// The root generation it appeared in.
    let generation: Int
    var views: Set<UUID>
    /// Whether its appearance counts: it appeared while no stream was in progress, or the stream
    /// has ended since (``FormSession/isStreaming``). Only a counted appearance runs `appear`, and
    /// only a counted one runs `disappear` when it ends.
    var counted: Bool
    /// The view that reported it first, for its dialogs (``DialogOrigin``).
    let dialogRoot: PolicyRegistrationID?
    /// The ``JSONRenderView`` that view is in (``ChildPolicyRegistration``), when there is one.
    let renderView: PolicyRegistrationID?
}

extension FormSession {
    // MARK: Lifecycle events

    /// A view started showing the instance whose lifetime is `lifetime` (``LifecycleTrigger``).
    /// The first view of a live lifetime makes the instance appear: its `appear` bindings run,
    /// unless a stream is in progress (then they run when it ends, if the instance is still shown).
    /// More views of the same lifetime, and the same view reporting again, change nothing; a view
    /// rendering an ended lifetime once more (a removed row on its way out) is ignored.
    func instanceAppeared(
        key: String, lifetime: InstanceLifetime, view: UUID, dialogRoot: PolicyRegistrationID?, renderView: PolicyRegistrationID? = nil
    ) {
        guard lifetime.isLive, spec?.elements[key].map(ElementLifecycle.binds) == true else { return }
        if shownInstances[lifetime.id] != nil {
            shownInstances[lifetime.id]?.views.insert(view)
            return
        }
        let counted = !isStreaming
        shownInstances[lifetime.id] = ShownInstance(
            key: key, lifetime: lifetime, generation: generation, views: [view], counted: counted, dialogRoot: dialogRoot,
            renderView: renderView
        )
        if counted { runLifecycleEvent(ElementLifecycle.appear, of: shownInstances[lifetime.id]!) }
    }

    /// A view stopped showing the instance whose lifetime is `lifetime`. When it was the last, the
    /// instance disappeared: its `disappear` bindings run if its appearance counted, even when its
    /// lifetime ended meanwhile (its row removed, its screen popped, its sheet dismissed; see
    /// ``runLifecycleEvent(_:of:)``).
    func instanceDisappeared(lifetime: InstanceLifetime, view: UUID) {
        guard var shown = shownInstances[lifetime.id], shown.views.remove(view) != nil else { return }
        guard shown.views.isEmpty else {
            shownInstances[lifetime.id] = shown
            return
        }
        shownInstances[lifetime.id] = nil
        if shown.counted { runLifecycleEvent(ElementLifecycle.disappear, of: shown) }
    }

    /// A stream ended (``isStreaming`` turned `false`): every instance that appeared during it and
    /// is still shown appears now, in render order.
    func streamDidEnd() {
        let plan = renderPlan
        let pending = shownInstances.values.filter { !$0.counted && $0.generation == generation }
        let order = { (shown: ShownInstance) in plan.instance(at: shown.lifetime.path) ?? Int.max }
        for var shown in pending.sorted(by: { (order($0), $0.lifetime.id) < (order($1), $1.lifetime.id) }) {
            shown.counted = true
            shownInstances[shown.lifetime.id] = shown
            if shown.lifetime.isLive { runLifecycleEvent(ElementLifecycle.appear, of: shown) }
        }
    }

    /// A new root loaded: what the old root showed is forgotten, so its views going away run nothing.
    func forgetShownInstances() {
        shownInstances = [:]
        recentLifecycleCascade = nil
    }

    /// Notes what caused a state change: a change made by a lifecycle chain (or a chain it set off)
    /// keeps its cascade current for ``LifecycleCascade/attributionWindow``, so the appearances its
    /// re-render causes count against it; any other change ends it.
    func noteLifecycleCause() {
        if let cascade = LifecycleCascade.current {
            recentLifecycleCascade = (cascade, .now)
        } else {
            recentLifecycleCascade = nil
        }
    }

    /// The cascade a lifecycle event that happens now belongs to.
    private func lifecycleCascade() -> LifecycleCascade {
        if let recent = recentLifecycleCascade, ContinuousClock.now - recent.at <= LifecycleCascade.attributionWindow {
            return recent.cascade
        }
        return LifecycleCascade()
    }

    /// Runs the instance's `event` bindings as a chain on the next main-actor turn, when the session
    /// still renders the same root, the element still binds the event, and, for `disappear`, the
    /// ``JSONRenderView`` it appeared in still shows this session (a view leaving the screen, or
    /// showing another session, runs no `disappear`). Params resolve against the instance's repeat
    /// item like an event's. An `appear` chain stops once its instance ends (its row removed, its
    /// screen popped). A `disappear` chain of an instance that ended runs with its item's last
    /// value and index (``ActionOrigin/outlivesLifetimes``): host actions and writes to literal
    /// paths run, state actions whose destination is computed from the item stop it.
    ///
    /// Each run belongs to a ``LifecycleCascade``, which bounds how often one instance and how
    /// many instances in all run lifecycle events because of each other's changes.
    func runLifecycleEvent(_ event: String, of shown: ShownInstance) {
        let cascade = lifecycleCascade()
        let lifetime = shown.lifetime
        let path = lifetime.path
        let generation = shown.generation
        let key = shown.key
        let root = shown.dialogRoot
        let renderView = shown.renderView
        let disappearing = event == ElementLifecycle.disappear
        #if DEBUG
        lifecycleEventsRequested += 1
        #endif
        Task { [weak self] in
            guard let self, generation == self.generation, let bindings = spec?.elements[key]?.on[event], !bindings.isEmpty
            else { return }
            if disappearing, let renderView, committedPolicies[renderView] == nil { return }
            guard cascade.admit(path: path, event: event, limit: renderLimits.maxCascadeRuns) else {
                #if DEBUG
                refusedLifecycleRuns += 1
                #endif
                return
            }
            #if DEBUG
            lifecycleRuns.append((key, event, path))
            #endif
            var origin: ActionOrigin?
            if actsAsInstance(path) {
                origin = self.origin(for: lifetime)
                if disappearing { origin?.outlivesLifetimes = true }
            }
            await LifecycleCascade.$current.withValue(cascade) {
                await DialogOrigin.$current.withValue(root) {
                    await actions.run(bindings, origin: origin, trigger: path, while: {
                        guard !Task.isCancelled, generation == self.generation else { return false }
                        return disappearing || lifetime.isLive || origin?.retiredItself == true
                    })
                }
            }
        }
    }
}

/// The lifecycle runs that one cause led to: an appearance from outside (the user scrolling,
/// switching a tab, a host change), then every appearance and disappearance the state changes of
/// its chains cause by re-rendering (directly, or through chains and watchers they set off), and
/// so on. A change counts as a lifecycle chain's when that chain (a task-local value its tasks
/// inherit) makes it; the appearances within ``attributionWindow`` after such a change belong to
/// its cascade. Any other state change ends the attribution.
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

    /// How long after a lifecycle chain's state change an appearance counts as caused by it.
    static let attributionWindow: Duration = .seconds(1)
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
