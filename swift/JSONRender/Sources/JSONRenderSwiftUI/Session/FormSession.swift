import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import Observation
import OSLog
import SwiftUI

/// The runtime for one rendered spec: state, validation, actions and presentation.
///
/// ```swift
/// let session = FormSession(spec: spec)
/// JSONRenderView(session: session)
///     .onJSONRenderAction("submit") { params, session in … }
/// ```
///
/// Assigning ``spec`` repeatedly while a spec streams in is cheap and safe: state is
/// re-seeded only when the root key changes; otherwise newly streamed `state` values
/// are merged without overwriting what the user has already entered, except in lists (arrays a
/// `repeat` expands) the stream changes: such a list takes the streamed version, and the unsaved
/// edits, drafts, errors and running chains of its rows are reset. A list the stream leaves
/// alone stays exactly as the user and the app left it.
///
/// One session renders a whole app in the screen catalog (tabs, stacks, a sidebar, sheets), with
/// navigation kept in its state; ``JSONRenderSession`` names it for that use.
@MainActor
@Observable
public final class FormSession {
    /// The state model (`spec.state` seeded, then user/action edits).
    public let store: StateStore
    /// Whether the session runs the screen catalog's action semantics. With them, the navigation
    /// actions (`push`, `pop`, `popToRoot`, `selectTab`, `present`, `dismiss`) are built-ins a host
    /// handler can intercept (its params then carry the resolved target as `$target`), and `submit`
    /// validates the fields of its scope (its `scope` param, else the nearest navigation boundary).
    /// Without them, as for plain forms, those names are ordinary host actions whose handlers get
    /// their params unchanged (unhandled, they are logged and ignored like any unknown action), and
    /// `submit` validates every visible field, passing a `scope` param to its handler like any
    /// other param.
    ///
    /// A session has screen semantics from the first time a ``JSONRenderView`` renders it with a
    /// registry that has them (``ComponentRegistry/hasScreenSemantics``: ``ComponentRegistry/screen``),
    /// or from the start when created with `screenSemantics: true` (for a session the host drives
    /// before or without a view). It never loses them. Observed: gaining them re-renders every view
    /// showing the session, so one rendering it with the forms registry attaches its sheets and
    /// toolbar items too once another view gave it screen semantics.
    public private(set) var hasScreenSemantics: Bool
    /// Per-field validation state.
    @ObservationIgnored public let validation = ValidationStore()
    /// Built-in and host action handling.
    @ObservationIgnored public private(set) lazy var actions = ActionDispatcher(session: self)

    /// Custom validation functions available to `checks` (built-ins take precedence).
    @ObservationIgnored public var validators: [String: ValidationFunction]

    /// The spec being rendered. May be partial while streaming.
    ///
    /// Assigning a spec with the same document as the current one (the same value, e.g. a stream
    /// compiler's result re-assigned without new patches, or the same JSON decoded again) does
    /// nothing: documents are told apart by a 128-bit digest each spec computes once when it is
    /// made, never compared element by element. Any other assignment re-plans and reconciles
    /// within ``renderLimits``, so the element-graph work does not grow with content past them.
    ///
    /// The `state` of a same-root spec is not bounded that way: it is compared with
    /// ``initialState`` and, when it differs, merged into the live state, in time proportional
    /// to the size of the state documents (parts that share storage compare quickly). A list
    /// whose streamed state changed replaces the live list, and what belonged to its rows ends
    /// (``StateMerge``).
    public var spec: Spec? {
        get {
            access(keyPath: \.spec)
            return storedSpec
        }
        set {
            let oldSpec = storedSpec
            if let newValue, let oldSpec, newValue.hasSameContent(as: oldSpec) { return }
            if newValue == nil, oldSpec == nil { return }
            // A spec update never animates, even when it is made from a store observer (inside
            // the commit's marked transaction) or in a host's `withAnimation`: the assignment and
            // the reconciliation run in a transaction of their own, unmarked and unanimated.
            withTransaction(Self.specUpdateTransaction) {
                // Not the generated setter: it would compare the specs structurally to decide
                // whether to notify, walking the whole element map.
                withMutation(keyPath: \.spec) { storedSpec = newValue }
                specDidChange(from: oldSpec)
            }
        }
    }
    @ObservationIgnored private var storedSpec: Spec?
    /// The transaction spec updates run in: no animation, animations disabled, not a state change.
    /// Each set explicitly, so none is taken from an enclosing transaction.
    private static var specUpdateTransaction: Transaction {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        transaction.jsonRenderStateChange = false
        transaction.jsonRenderAnimationOff = true
        return transaction
    }
    /// The planned containers with a child whose element has a `transition` prop, found while
    /// refreshing the plan's nodes (``transitionWatch(of:)``).
    @ObservationIgnored var transitionParents: Set<InstancePath> = []
    /// Per such container, whether each child last rendered with a transition (read when it leaves).
    @ObservationIgnored var renderedTransitions: [InstancePath: [InstancePath.Step: Bool]] = [:]
    /// The spec without observing it.
    var storedSpecValue: Spec? { storedSpec }

    /// How much of the spec renders. The single source of the limits: the renderer draws, and
    /// validation, `submit` and `watch` cover, only the elements within them. Changing them
    /// reconciles validation like a spec update (changing only
    /// ``RenderLimits/maxCascadeRuns`` re-plans nothing; it applies from the next watcher run).
    public var renderLimits: RenderLimits {
        didSet {
            guard renderLimits != oldValue else { return }
            planningLimits = renderLimits
            if !renderLimits.plansLike(oldValue) { planDidChange() }
        }
    }
    /// ``renderLimits`` and ``childPolicies`` as the plan uses them, unobserved.
    @ObservationIgnored var planningLimits: RenderLimits
    @ObservationIgnored var planningPolicies: [ChildPolicy] = [.builtIn]

    /// The distinct policies of the live ``JSONRenderView``s (see ``commit(_:for:)``),
    /// ``ChildPolicy/builtIn`` before any committed. When the last view goes away they stay, so
    /// values are kept for a view shown again. The plan holds an instance when one of them
    /// reaches it along its whole path (``RenderPlan``); observed by containers, so they re-render
    /// when the set changes.
    var childPolicies: [ChildPolicy] = [.builtIn]
    /// The policy each live view committed, by its registration.
    @ObservationIgnored var committedPolicies: [PolicyRegistrationID: ChildPolicy] = [:]

    /// The lifetimes of planned instances, with their unbound input values (see
    /// ``InstanceLifetime``).
    @ObservationIgnored let localValues = LocalValueStore()
    /// The repeat declarations of every spec since the root loaded (``RepeatDeclarations``): the
    /// arrays streamed state never merges item by item (``StateMerge``).
    @ObservationIgnored private(set) var repeatDeclarations = RepeatDeclarations()
    /// The live lifetime whose handle is writing state now (``write(as:_:)``), with the commit depth
    /// its own writes are made at: only those commits are its writes, never a commit an observer
    /// makes while one of them is being notified.
    @ObservationIgnored var writer: (lifetime: InstanceLifetime, depth: Int)?
    /// Set while a spec update replaces the state: the update re-plans once afterwards.
    @ObservationIgnored private var replacingSpecState = false

    /// The state the form resets to (`spec.state` of the current spec).
    public private(set) var initialState: JSONValue

    /// Alert requested by `showAlert`; presented by ``JSONRenderView``.
    public var alert: AlertRequest? {
        didSet { if let oldValue, oldValue.id != alert?.id { forgetDialog(oldValue.id) } }
    }
    /// Confirmation requested by an action's `confirm`; presented by ``JSONRenderView``.
    public private(set) var confirmation: ConfirmationRequest?
    /// Per stack path pointer, how many times the session changed the path there
    /// (``navigationRevision(of:)``; observed by pushed screens).
    var pathChanges: [String: Int] = [:]
    /// The commit depth of the back write-back being applied, if one is.
    @ObservationIgnored var writingBack: Int?
    /// Per stack, the pushed screen the system started to pop and the path revision then
    /// (``backStarted(on:at:revision:)``).
    @ObservationIgnored var backStarts: [InstancePath: (step: InstancePath.Step, revision: PathRevision)] = [:]
    /// Back write-backs refused (observed by stacks, so they show the session's path again).
    var navigationRefusals = 0
    /// Per stack path pointer, how many times the stack was rebuilt to show the session's path
    /// after the view and the session disagreed during a pop (``scheduleRebuild(_:at:)``; observed
    /// by stacks).
    var stackRebuilds: [String: Int] = [:]
    /// Per stack path pointer, the last pop and whether the main-actor job that made it is still
    /// running.
    @ObservationIgnored var lastPops: [String: (at: ContinuousClock.Instant, sameJob: Bool)] = [:]
    /// The stack path pointers with a rebuild scheduled.
    @ObservationIgnored var scheduledRebuilds: Set<String> = []
    /// The places showing the session that can present its dialogs, in the order they registered
    /// (``SessionDialogs``, ``dialogPresenter(origin:)``).
    var dialogPresenters: [DialogPresenter] = []
    /// Bumped when a sheet's presentation grace period is over (``presentationGrace``).
    var presentationClock = 0
    /// When each sheet presented now started to be presented.
    @ObservationIgnored var sheetPresentedAt: [InstancePath: ContinuousClock.Instant] = [:]
    /// The presenter showing each dialog, from when it first showed it.
    @ObservationIgnored var dialogBindings: [UUID: PolicyRegistrationID] = [:]
    /// The view each dialog was asked for from (``DialogOrigin``).
    @ObservationIgnored var dialogOrigins: [UUID: PolicyRegistrationID] = [:]
    /// Host actions currently executing (e.g. `"submit"` while the handler awaits). An
    /// action stays listed until every concurrent run of it has finished.
    public var runningActions: Set<String> { Set(runningCounts.keys) }
    private var runningCounts: [String: Int] = [:]

    /// Opens URLs for the `openURL` action. Defaults to the SwiftUI environment's
    /// `openURL` once a ``JSONRenderView`` has rendered, else the system
    /// (`UIApplication` / `NSWorkspace`); set it to intercept links.
    @ObservationIgnored public var urlOpener: (@MainActor (URL) -> Void)?

    @ObservationIgnored var openURLAction: (@MainActor (URL) -> Void)?
    @ObservationIgnored private var suppressFieldValidation = false
    @ObservationIgnored private var suppressWatchers = false
    /// Incremented whenever a new root is loaded; stale watcher chains check it.
    @ObservationIgnored var generation = 0
    @ObservationIgnored var watchTasks: [RenderPlan.WatcherID: ChainTask] = [:]
    @ObservationIgnored var containerTasks: [ContainerChain: ChainTask] = [:]
    /// The last child each container ran `endReached` for.
    @ObservationIgnored var endReachedTokens: [InstancePath: EndReachedToken] = [:]
    /// The instances the session counts as shown, by lifetime id (``reconcileLifecycle(cause:previous:)``).
    @ObservationIgnored var shownInstances: [UInt64: ShownInstance] = [:]
    /// The views on screen that render an instance with lifecycle bindings, by view id.
    @ObservationIgnored var lifecycleViews: [UUID: LifecycleView] = [:]
    /// Instances a lifecycle chain's change started showing before any view showed them: their
    /// entry belongs to that chain's cascade (``LifecycleCascade``).
    @ObservationIgnored var pendingLifecycleCauses: [String: PendingLifecycleCause] = [:]
    @ObservationIgnored var lifecycleReconcileScheduled = false
    /// Per slot, the epoch of the latest lifecycle chain running there (a `disappear` chain stops
    /// once another one started); removed when that chain ends.
    @ObservationIgnored var lifecycleSlotEpochs: [LifecycleSlot: UInt64] = [:]
    @ObservationIgnored var nextLifecycleEpoch: UInt64 = 0
    /// The element keys with lifecycle bindings, for the spec with this digest.
    @ObservationIgnored var lifecycleKeysCache: (digest: Spec.Digest, keys: [String])?
    /// What decides visibility and navigation, by pointer, for a plan revision.
    @ObservationIgnored var lifecycleReadsCache: (revision: Int, index: PointerIndex<Bool>)?
    /// Running ``streaming(_:)`` calls, and ``isStreaming`` before the first of them.
    @ObservationIgnored var streamingScopes = 0
    @ObservationIgnored var streamingWasSet = false
    /// Set while a state change is reconciled (its re-plan doesn't reconcile lifecycle on its own).
    @ObservationIgnored var reconcilingStateChange = false

    /// Whether the spec is still streaming in. Set it while you assign a stream's partial specs
    /// and clear it when the stream ends (or fails): meanwhile no `appear` bindings run, since the
    /// state or the elements they rely on may not have arrived yet. When it turns `false`, every
    /// element with `on.appear` that is on screen then runs it, in render order; one that came and
    /// went during the stream runs neither `appear` nor `disappear`. `false` by default.
    @ObservationIgnored public var isStreaming = false {
        didSet { if oldValue, !isStreaming { streamDidEnd() } }
    }
    @ObservationIgnored var renderPlanCache: RenderPlan?
    /// ``RenderPlan/repeatSources`` by pointer, for the plan of ``planRevision``.
    @ObservationIgnored var repeatSourceIndexCache: (revision: Int, index: PointerIndex<Int>)?
    /// ``RenderPlan/presentations`` by pointer, for the plan of ``planRevision``.
    @ObservationIgnored var presentationIndexCache: (revision: Int, index: PointerIndex<Int>)?
    /// Planned children of each container instance (see ``PlanNode``).
    @ObservationIgnored var planNodes: [InstancePath: PlanNode] = [:]
    /// Incremented on every re-plan (observed by containers not planned yet).
    var planRevision = 0
    #if DEBUG
    /// Plan instances whose visibility watcher dispatch and currentness checks evaluated
    /// (instrumentation for the scaling tests, DEBUG builds only).
    @ObservationIgnored var watcherMountChecks = 0
    /// Children checked for ``transitionWatch(of:)`` (instrumentation for the tests).
    @ObservationIgnored var transitionMembershipChecks = 0
    /// Planned children looked at to find ``transitionParents`` (instrumentation for the tests).
    @ObservationIgnored var transitionIndexChecks = 0
    /// Plans built (instrumentation for the scaling tests, DEBUG builds only).
    @ObservationIgnored var planBuilds = 0
    /// Watchers and watch entries watcher dispatch looked at (instrumentation for the scaling
    /// tests, DEBUG builds only).
    @ObservationIgnored var watcherDispatchSteps = 0
    /// Lifecycle events asked for, runs started (element key, event, instance path) and runs
    /// refused by their cascade (``LifecycleCascade``; instrumentation for tests).
    @ObservationIgnored var lifecycleEventsRequested = 0
    @ObservationIgnored var lifecycleRuns: [(key: String, event: String, path: InstancePath)] = []
    @ObservationIgnored var refusedLifecycleRuns = 0
    /// Lifecycle reconcile passes, and instances whose shown state they resolved.
    @ObservationIgnored var lifecycleReconciles = 0
    @ObservationIgnored var lifecycleShownChecks = 0
    /// Cascades that ran out of watcher runs (``RenderLimits/maxCascadeRuns``; instrumentation for
    /// tests, DEBUG builds only).
    @ObservationIgnored var exhaustedCascades = 0
    /// Repeat sources a state change compared with its writes (instrumentation for the scaling
    /// tests, DEBUG builds only).
    @ObservationIgnored var repeatSourcesConsidered = 0
    #endif

    /// - Parameter screenSemantics: whether the session has screen semantics from the start
    ///   (``hasScreenSemantics``); otherwise it gets them once a view renders it with the screen
    ///   registry.
    public init(
        spec: Spec? = nil,
        validators: [String: ValidationFunction] = [:],
        renderLimits: RenderLimits = .standard,
        screenSemantics: Bool = false
    ) {
        hasScreenSemantics = screenSemantics
        storedSpec = spec
        self.validators = validators
        self.renderLimits = renderLimits
        planningLimits = renderLimits
        let seed = spec?.state ?? .object([:])
        initialState = seed
        if let spec { repeatDeclarations.declare(spec, screenSemantics: screenSemantics) }
        store = StateStore(initialState: seed)
        // Before any host observer, so they see the session reconciled with each change.
        store.sessionHook = { [weak self] change in self?.stateDidChange(change) }
        // Planned now, so views never build the plan during an update.
        rebuildPlan()
    }

    /// A view rendering the session with a screen registry committed it (``hasScreenSemantics``).
    /// Gaining them re-plans: from then on a `NavigationStack` plans its path's screens and a
    /// `Sheet` its content only while presented.
    func gainScreenSemantics() {
        guard !hasScreenSemantics else { return }
        hasScreenSemantics = true
        if let spec = storedSpecValue { repeatDeclarations.declare(spec, screenSemantics: true) }
        planDidChange()
    }

    // MARK: Spec updates

    /// Seeding and merging `spec.state` is initialization, not a user change: it neither
    /// triggers change-validation nor fires `watch` bindings.
    private func specDidChange(from oldSpec: Spec?) {
        let previousPlan = renderPlanCache
        let previousState = store.peek(at: "") ?? .object([:])
        let newSeed = spec?.state ?? .object([:])
        if spec?.root != oldSpec?.root {
            repeatDeclarations = RepeatDeclarations()
            if let spec { repeatDeclarations.declare(spec, screenSemantics: hasScreenSemantics) }
            renderPlanCache = nil
            generation += 1
            cancelWatchers { _ in true }
            cancelContainerChains { _ in true }
            endReachedTokens = [:]
            forgetShownInstances()
            initialState = newSeed
            validation.reset()
            validation.removeRecords { key in
                if case .pointer = key { return false }
                return true
            }
            localValues.end(where: { _ in true }, lastScope: { Self.lastScope(at: $0, in: previousPlan, state: previousState) })
            seeding { store.replace(with: newSeed) }
            rebuildPlan()
            return
        }
        if let spec { repeatDeclarations.declare(spec, screenSemantics: hasScreenSemantics) }
        // Undetermined declarations stream over every array, equal seeds included.
        if newSeed != initialState || !repeatDeclarations.isComplete {
            let merged = StateMerge.merge(
                current: store.peek(at: "") ?? .object([:]), oldSeed: initialState, newSeed: newSeed,
                declarations: repeatDeclarations
            )
            endLifetimesOfStreamedArrays(merged.streamed)
            initialState = newSeed
            // The previous plan stays current until the re-plan below, so lifetimes whose items the
            // merge moved end with their items' last positions.
            replacingSpecState = true
            seeding { store.replace(with: merged.state) }
            replacingSpecState = false
        }
        planDidChange(previous: previousPlan, previousState: previousState)
    }

    /// Re-plans after the spec (same root), the limits, the child policy or a repeated array
    /// changed, and reconciles with the new plan: ends the lifetimes the new plan doesn't tie to
    /// their items (``InstanceLifetime``); clears the validation state of fields no longer planned
    /// (removed, rebound, cut off, or of a removed repeat item) and re-runs validation for
    /// validated fields, whose checks may have changed; stops watchers and container chains no
    /// longer planned. Hidden-but-present fields keep their state.
    /// - Parameters:
    ///   - previous: the plan before the change (the current one when `nil`), and
    ///   - previousState: the state it was made with, so ending lifetimes record where their item was.
    func planDidChange(previous: RenderPlan? = nil, previousState: JSONValue? = nil) {
        let previous = previous ?? renderPlanCache
        let previousState = previousState ?? store.peek(at: "") ?? .object([:])
        let plan = rebuildPlan()
        guard let spec else { return }
        reconcileLifetimes(previous: previous, previousState: previousState)
        // A chain whose own step retired its item goes on (``ActionOrigin``): the re-plan its step
        // caused doesn't stop it.
        cancelWatchers(sparingOwnRemovals: true) { watcher in
            spec.elements[watcher.key]?.watch.isEmpty != false || plan.watcherInstances[watcher] == nil
        }
        cancelContainerChains(sparingOwnRemovals: true) { plan.instance(at: $0) == nil }
        endReachedTokens = endReachedTokens.filter { plan.instance(at: $0.key) != nil }
        var mounts = MountResolver(plan: plan, spec: spec, state: store.peek(at: "") ?? .object([:]))
        let declared = Set(issuedFields(mounts: &mounts, includeHidden: true).map(\.validationKey))
        for key in validation.keysWithState where !declared.contains(key) {
            validation.reset(key)
        }
        validation.removeRecords { key in
            if case .pointer = key { return false }
            return !declared.contains(key)
        }
        for field in issuedFields(mounts: &mounts) where validation.field(for: field).validated {
            validate(field)
        }
        if !reconcilingStateChange { reconcileLifecycle(cause: LifecycleCascade.current) }
    }

    /// Where the repeat item of the instance at `path` was in `plan`, with its value in `state`.
    static func lastScope(at path: InstancePath, in plan: RenderPlan?, state: JSONValue) -> RepeatScope? {
        guard let plan, let instance = plan.instance(at: path), let scope = plan.instances[instance].scope else { return nil }
        return RepeatScope(item: state.value(at: scope.basePath), index: scope.index, basePath: scope.basePath)
    }

    // MARK: Rendering

    /// Resolves which plan instances mount with the current state.
    func mountResolver(state: JSONValue? = nil) -> MountResolver? {
        guard let spec else { return nil }
        return MountResolver(plan: renderPlan, spec: spec, state: state ?? store.peek(at: "") ?? .object([:]))
    }

    // MARK: Fields

    /// Fields (elements with `checks` bound via `$bindState`, or `$bindItem` inside a `repeat`)
    /// currently visible and within ``renderLimits``: one per element outside a repeat, one per
    /// instance inside one. Lazy containers don't change it: every planned row counts, whether or
    /// not its view has been created.
    ///
    /// Each field holds the lifetime of the instance it was issued for (``InstanceLifetime``): a
    /// field inside a repeat or a `Sheet` kept after that lifetime ended (its item removed, moved
    /// while ambiguous, its element removed, its sheet dismissed, its screen popped) validates and
    /// marks nothing, even when a new instance renders at the same place. Any other field validates
    /// and marks its pointer whenever it is used.
    public var visibleFields: [FormField] {
        guard var mounts = mountResolver() else { return [] }
        return issuedFields(mounts: &mounts)
    }

    /// The fields among `mounts`' plan (``FormField/fields(mounts:includeHidden:)``), each holding
    /// the lifetime of its instance (outside a repeat, of the field's first instance).
    private func issuedFields(mounts: inout MountResolver, includeHidden: Bool = false) -> [FormField] {
        let plan = mounts.plan
        return FormField.fields(mounts: &mounts, includeHidden: includeHidden, lifetime: { instance in
            self.lifetime(at: plan.path(to: instance)).id
        })
    }

    /// Runs validation for one field and records the result. A field outside a repeat and a `Sheet`
    /// validates its pointer, even when it was issued before a new root loaded. A field inside one
    /// is validated where its item is now; once its instance's lifetime ended it passes without
    /// recording anything.
    @discardableResult
    public func validate(_ field: FormField) -> ValidationResult {
        guard let field = current(field) else { return .passed }
        return record(field)
    }

    /// Runs validation for a field as the current plan has it, and records the result.
    @discardableResult
    private func record(_ field: FormField) -> ValidationResult {
        let state = store.peek(at: "") ?? .object([:])
        let result = Validation.run(
            field.config,
            value: state.value(at: field.path),
            state: state,
            customFunctions: validators,
            valuePointer: field.path,
            scope: field.itemScope?.repeatScope(in: state)
        )
        validation.field(for: field).record(result)
        return result
    }

    /// The field as its instance is planned now (a repeated field's item may have moved); `nil`
    /// once the lifetime a field inside a repeat or a `Sheet` was issued for ended. Any other field
    /// is its element's binding to a pointer, whoever holds it and whatever lifetime it was issued
    /// with, so it is returned as it is (views guard their own callbacks with their lifetime).
    private func current(_ field: FormField) -> FormField? {
        guard field.instance != nil else { return field }
        guard let token = field.lifetime, let lifetime = localValues.live(token) else { return nil }
        guard let spec, let element = spec.elements[field.key], case .some(let itemScope) = itemScope(at: lifetime.path),
              var current = FormField(key: field.key, element: element, instance: lifetime.path, itemScope: itemScope)
        else { return nil }
        current.lifetime = token
        return current
    }

    /// Validates every visible field within ``renderLimits``; returns `true` when all pass
    /// (core `validateAll`).
    @discardableResult
    public func validateAll() -> Bool {
        var allValid = true
        for field in visibleFields where !validate(field).valid {
            allValid = false
        }
        return allValid
    }

    /// Called by input components when focus leaves a field.
    public func fieldDidBlur(_ field: FormField) {
        guard let field = current(field) else { return }
        validation.field(for: field).touched = true
        if field.validateOn == .blur { validate(field) }
    }

    /// Restores `initialState` (or writes `value` / the initial value at `statePath`)
    /// and clears the affected validation state. `watch` bindings still fire.
    public func resetForm(statePath: String? = nil, value: JSONValue? = nil) {
        withoutFieldValidation {
            if let statePath, !statePath.isEmpty {
                store.set(value ?? initialState.value(at: statePath), at: statePath)
                validation.reset(under: statePath)
            } else {
                store.replace(with: initialState)
                validation.reset()
            }
        }
    }

    /// Re-validates fields that already show results, plus `validateOn: change` fields
    /// whose value changed, so errors stay current (including cross-field checks).
    ///
    /// A change that inserts, removes or moves a planned repeat item (or changes the length of a
    /// repeated array) re-plans first, so validation and watchers see the new items.
    private func stateDidChange(_ change: StateStore.Change) {
        guard spec != nil else { return }
        let planBefore = renderPlanCache
        let revisionBefore = planRevision
        let outerReconciling = reconcilingStateChange
        reconcilingStateChange = true
        defer { reconcilingStateChange = outerReconciling }
        // Lifetimes ended while reconciling with this change are ended by its commit.
        let outer = localValues.endingCommit
        localValues.endingCommit = change.commit
        defer { localValues.endingCommit = outer }
        countPathChanges(change)
        endLifetimesOfMovedItems(change)
        if !replacingSpecState, changeAffectsRepeats(change) {
            planDidChange(previous: renderPlanCache, previousState: change.oldState)
        }
        if !suppressFieldValidation {
            // Every visible field that shows a result is re-run, so checks that read other
            // pointers (and fields that were hidden while what they read changed) stay current.
            for field in visibleFields {
                let valueChanged = change.oldState.value(at: field.path) != change.newState.value(at: field.path)
                if validation.field(for: field).validated || (field.validateOn == .change && valueChanged) {
                    record(field)
                }
            }
        }
        if !suppressWatchers { fireWatchers(change) }
        let replanned = planRevision != revisionBefore
        if replanned || lifecycleMayChange(change) {
            reconcileLifecycle(cause: LifecycleCascade.current, previous: replanned ? planBefore : nil)
        }
    }

    private func withoutFieldValidation(_ body: () -> Void) {
        suppressFieldValidation = true
        body()
        suppressFieldValidation = false
    }

    private func seeding(_ body: () -> Void) {
        suppressWatchers = true
        store.withoutAnimation { withoutFieldValidation(body) }
        suppressWatchers = false
    }

    // MARK: Events & actions

    /// Dispatches the bindings an element declares for `event` (e.g. `"press"`), as an event of the
    /// element's first planned instance does (``emit(_:from:origin:datum:)``): navigation actions
    /// and `submit` act for the screen it is on, and a chain from a repeat item or a navigation
    /// boundary (a pushed screen, a sheet, a tab, a split-view column) halts once something else
    /// retires that instance (a pop, a dismissal, the stream removing its tab). An element inside a
    /// repeat, or with screen semantics inside a navigation boundary, with no planned instance
    /// dispatches nothing (``rendersOnlyAsInstance(_:in:screenSemantics:)``); any other element
    /// dispatches, planned or not, as it always did. Without screen semantics the navigation
    /// components' names are ordinary element types here.
    public func emit(_ event: String, from elementKey: String, datum: JSONValue? = nil) async {
        guard let spec = storedSpecValue, let bindings = spec.elements[elementKey]?.on[event] else { return }
        let plan = renderPlan
        if let instance = plan.instancesByKey[elementKey]?.first {
            await run(bindings, as: lifetime(at: plan.path(to: instance)), datum: datum)
            return
        }
        guard !Self.rendersOnlyAsInstance(elementKey, in: spec, screenSemantics: hasScreenSemantics) else {
            Logger.jsonRender.info("\(event, privacy: .public) from \(elementKey, privacy: .public): no instance is planned; ignored")
            return
        }
        await actions.run(bindings, datum: datum, trigger: nil, while: { true })
    }

    /// Whether `key` renders only as an instance of a repeat item or inside a navigation boundary:
    /// one of the elements whose children lead to it (in the element graph, through any parent)
    /// repeats them, or with `screenSemantics` it is a `NavigationDestination` or a `Tab`, or one of
    /// those elements is a `Sheet`, a `NavigationDestination`, a `Tab` or a `NavigationSplitView`
    /// (whose children are its columns).
    static func rendersOnlyAsInstance(_ key: String, in spec: Spec, screenSemantics: Bool) -> Bool {
        let screens: Set<String> = screenSemantics
            ? [NavigationElements.sheet, NavigationElements.destination, NavigationElements.tab, NavigationElements.splitView]
            : []
        if screenSemantics, let type = spec.elements[key]?.type, type == NavigationElements.destination || type == NavigationElements.tab { return true }
        var parents: [String: [String]] = [:]
        for (parent, element) in spec.elements {
            for child in element.children { parents[child, default: []].append(parent) }
        }
        var pending = parents[key] ?? []
        var seen: Set<String> = [key]
        while let parent = pending.popLast() {
            guard seen.insert(parent).inserted, let element = spec.elements[parent] else { continue }
            if element.repeat != nil || screens.contains(element.type) { return true }
            pending += parents[parent] ?? []
        }
        return false
    }

    /// Dispatches `elementKey`'s bindings for `event` for the instance whose lifetime is `origin`
    /// (the element's own, or a `List` row's). An event of a lifetime that ended (a retained view, a
    /// late callback) dispatches nothing, inside a repeat or not. Outside a repeat the bindings run
    /// as a plain chain (params resolve before the confirmation, as in core). Inside one, `$item`
    /// and `$index` params resolve at each binding, after its confirmation, against where the
    /// instance's item is then. Once the lifetime ended the chain stops, unless its own state
    /// built-in ended it: then params resolve against the item's last value and index, and state
    /// built-ins whose destination depends on the item stop the chain (``ActionOrigin``).
    func emit(_ event: String, from elementKey: String, origin lifetime: InstanceLifetime, datum: JSONValue? = nil) async {
        guard let bindings = spec?.elements[elementKey]?.on[event] else { return }
        guard lifetime.isLive else {
            Logger.jsonRender.info("\(event, privacy: .public) from \(lifetime.path.description, privacy: .public) after its lifetime ended: ignored")
            return
        }
        await run(bindings, as: lifetime, datum: datum)
    }

    /// Runs `bindings` as a chain of the instance whose lifetime is `lifetime` (see
    /// ``emit(_:from:origin:datum:)``); `false` when it halted. Nothing runs once the lifetime ended.
    /// A chain from a repeat item or a route entry, or with screen semantics from inside a
    /// navigation boundary (a `Sheet`, a `Tab`, a split-view column), acts for its instance (``actsAsInstance(_:)``,
    /// ``ActionOrigin``): it halts once something else ends that lifetime (a pop, a dismissal, the
    /// stream removing its tab).
    @discardableResult
    func run(_ bindings: [ActionBinding], as lifetime: InstanceLifetime, datum: JSONValue? = nil) async -> Bool {
        guard lifetime.isLive else { return false }
        guard actsAsInstance(lifetime.path) else {
            return await actions.run(bindings, datum: datum, trigger: lifetime.path, while: { true })
        }
        return await actions.run(bindings, datum: datum, origin: origin(for: lifetime), trigger: lifetime.path, while: { true })
    }

    /// Runs an action by name; `params` may contain expressions.
    public func perform(_ action: String, params: [String: JSONValue] = [:]) async {
        await actions.dispatch(ActionBinding(action: action, params: params))
    }

    func actionStarted(_ action: String) { runningCounts[action, default: 0] += 1 }

    func actionFinished(_ action: String) {
        let remaining = (runningCounts[action] ?? 1) - 1
        runningCounts[action] = remaining > 0 ? remaining : nil
    }

    func open(_ url: URL) {
        if let urlOpener { return urlOpener(url) }
        if let openURLAction { return openURLAction(url) }
        #if canImport(UIKit)
        UIApplication.shared.open(url)
        #elseif canImport(AppKit)
        NSWorkspace.shared.open(url)
        #endif
    }

    // MARK: Confirmation

    func requestConfirmation(
        title: String, message: String, confirmLabel: String?, cancelLabel: String?, isDestructive: Bool
    ) async -> Bool {
        resolveConfirmation(false)
        return await withCheckedContinuation { continuation in
            let request = ConfirmationRequest(
                title: title,
                message: message,
                confirmLabel: confirmLabel ?? "Confirm",
                cancelLabel: cancelLabel ?? "Cancel",
                isDestructive: isDestructive,
                continuation: continuation
            )
            noteDialogOrigin(request.id)
            confirmation = request
        }
    }

    /// Asks for a confirmation only while none is pending: `nil`, asking nothing, when one is (it is
    /// never replaced). `onRequest` receives the request's id before the dialog shows, so the caller
    /// can withdraw it with ``cancelConfirmation(_:)``.
    func requestConfirmationIfIdle(
        title: String, message: String, confirmLabel: String?, cancelLabel: String?, isDestructive: Bool,
        onRequest: (UUID) -> Void
    ) async -> Bool? {
        guard confirmation == nil else { return nil }
        return await withCheckedContinuation { continuation in
            let request = ConfirmationRequest(
                title: title,
                message: message,
                confirmLabel: confirmLabel ?? "Confirm",
                cancelLabel: cancelLabel ?? "Cancel",
                isDestructive: isDestructive,
                continuation: continuation
            )
            onRequest(request.id)
            noteDialogOrigin(request.id)
            confirmation = request
        }
    }

    /// Withdraws the confirmation `id` (resolving it as cancelled) if it is still the pending one.
    func cancelConfirmation(_ id: UUID) {
        guard confirmation?.id == id else { return }
        resolveConfirmation(false)
    }

    /// Completes the pending confirmation (`true` runs the action).
    public func resolveConfirmation(_ confirmed: Bool) {
        guard let pending = confirmation else { return }
        confirmation = nil
        forgetDialog(pending.id)
        pending.continuation?.resume(returning: confirmed)
    }
}

/// The session of a rendered spec, form or app: another name for ``FormSession``.
public typealias JSONRenderSession = FormSession
