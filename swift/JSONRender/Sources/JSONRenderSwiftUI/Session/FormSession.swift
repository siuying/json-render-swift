import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import Observation
import OSLog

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
/// are merged without overwriting what the user has already entered.
@MainActor
@Observable
public final class FormSession {
    /// The state model (`spec.state` seeded, then user/action edits).
    public let store: StateStore
    /// Per-field validation state.
    @ObservationIgnored public let validation = ValidationStore()
    /// Built-in and host action handling.
    @ObservationIgnored public private(set) lazy var actions = ActionDispatcher(session: self)

    /// Custom validation functions available to `checks` (built-ins take precedence).
    @ObservationIgnored public var validators: [String: ValidationFunction]

    /// The spec being rendered. May be partial while streaming.
    ///
    /// Assigning the spec the session already has (the same value, e.g. a stream compiler's
    /// result re-assigned without new patches) does nothing. Any other assignment re-plans and
    /// reconciles within ``renderLimits``; element maps are never compared element by element,
    /// so the element-graph work does not grow with content past the limits.
    ///
    /// The `state` of a same-root spec is not bounded that way: it is compared with
    /// ``initialState`` and, when it differs, merged into the live state, in time proportional
    /// to the size of the state documents (parts that share storage compare quickly).
    public var spec: Spec? {
        get {
            access(keyPath: \.spec)
            return storedSpec
        }
        set {
            let oldSpec = storedSpec
            if let newValue, let oldSpec, newValue.isIdentical(to: oldSpec) { return }
            if newValue == nil, oldSpec == nil { return }
            // Not the generated setter: it would compare the specs structurally to decide
            // whether to notify, walking the whole element map.
            withMutation(keyPath: \.spec) { storedSpec = newValue }
            specDidChange(from: oldSpec)
        }
    }
    @ObservationIgnored private var storedSpec: Spec?

    /// How much of the spec renders. The single source of the limits: the renderer draws, and
    /// validation, `submit` and `watch` cover, only the elements within them. Changing them
    /// reconciles validation like a spec update.
    public var renderLimits: RenderLimits {
        didSet {
            guard renderLimits != oldValue else { return }
            planDidChange()
        }
    }

    /// Which component types render their children: the ``ChildPolicy/union(_:)`` of the
    /// policies the live ``JSONRenderView``s committed (see ``commit(_:for:)``), ``ChildPolicy/builtIn``
    /// before any did. When the last view goes away the policy stays, so values are kept for a
    /// view shown again. Read by the ``RenderPlan``.
    private(set) var childPolicy: ChildPolicy = .builtIn
    /// The policy each live view committed, by view.
    @ObservationIgnored private var committedPolicies: [ObjectIdentifier: ChildPolicy] = [:]

    /// Values of unbound input props, per element instance.
    @ObservationIgnored let localValues = LocalValueStore()

    /// The state the form resets to (`spec.state` of the current spec).
    public private(set) var initialState: JSONValue

    /// Alert requested by `showAlert`; presented by ``JSONRenderView``.
    public var alert: AlertRequest?
    /// Confirmation requested by an action's `confirm`; presented by ``JSONRenderView``.
    public private(set) var confirmation: ConfirmationRequest?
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
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var watchTasks: [String: (id: UUID, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var renderPlanCache: RenderPlan?
    #if DEBUG
    /// Plan instances whose visibility watcher dispatch and currentness checks evaluated
    /// (instrumentation for the scaling tests, DEBUG builds only).
    @ObservationIgnored private(set) var watcherMountChecks = 0
    #endif

    public init(
        spec: Spec? = nil,
        validators: [String: ValidationFunction] = [:],
        renderLimits: RenderLimits = .standard
    ) {
        storedSpec = spec
        self.validators = validators
        self.renderLimits = renderLimits
        let seed = spec?.state ?? .object([:])
        initialState = seed
        store = StateStore(initialState: seed)
        store.addObserver { [weak self] change in self?.stateDidChange(change) }
    }

    // MARK: Spec updates

    /// Seeding and merging `spec.state` is initialization, not a user change: it neither
    /// triggers change-validation nor fires `watch` bindings.
    private func specDidChange(from oldSpec: Spec?) {
        renderPlanCache = nil
        let newSeed = spec?.state ?? .object([:])
        if spec?.root != oldSpec?.root {
            generation += 1
            cancelWatchers { _ in true }
            initialState = newSeed
            validation.reset()
            localValues.removeAll { _ in true }
            seeding { store.replace(with: newSeed) }
            return
        }
        if newSeed != initialState {
            let merged = StateMerge.merge(current: store.peek(at: "") ?? .object([:]), oldSeed: initialState, newSeed: newSeed)
            initialState = newSeed
            seeding { store.replace(with: merged) }
        }
        planDidChange()
    }

    /// After the plan changed with the same root (a spec update, new limits or a new child
    /// policy): clears the validation state of fields no longer rendered (removed, rebound or
    /// cut off) and re-runs validation for validated fields, whose checks may have changed; drops
    /// the local values of instances no longer rendered; stops watchers of elements that no
    /// longer watch or render. Hidden-but-present fields keep their state.
    private func planDidChange() {
        renderPlanCache = nil
        guard let spec else { return }
        let plan = renderPlan
        localValues.removeAll { plan.instance(at: $0) == nil }
        cancelWatchers { key in
            spec.elements[key]?.watch.isEmpty != false || plan.instancesByKey[key] == nil
        }
        var mounts = MountResolver(plan: plan, spec: spec, state: store.peek(at: "") ?? .object([:]))
        let declaredPaths = Set(FormField.fields(mounts: &mounts, includeHidden: true).map(\.path))
        for field in validation.fieldsWithState where !declaredPaths.contains(field.path) {
            field.reset()
        }
        for field in FormField.fields(mounts: &mounts) where validation.field(field.path).validated {
            validate(field)
        }
    }

    @ObservationIgnored private var pendingRemovalReconcile = false

    /// Records the child policy of the registry a view renders with and, when the session's
    /// policy changes, re-plans and reconciles validation, unbound values and watchers with that
    /// plan right away. Called by ``JSONRenderView`` outside view updates, whenever its registry
    /// changes, so every committed policy is reconciled with its own plan.
    func commit(_ policy: ChildPolicy, for view: ObjectIdentifier) {
        committedPolicies[view] = policy
        reconcileCommittedPolicies()
    }

    /// Forgets the policy of a view that is gone. Views leaving in one update are one change:
    /// the session reconciles once they all left, with the views that remain (keeping its
    /// policy when none do), so the policy of a view about to leave too never evicts values.
    func withdrawPolicy(for view: ObjectIdentifier) {
        guard committedPolicies.removeValue(forKey: view) != nil, !pendingRemovalReconcile else { return }
        pendingRemovalReconcile = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            pendingRemovalReconcile = false
            reconcileCommittedPolicies()
        }
    }

    private func reconcileCommittedPolicies() {
        guard let effective = ChildPolicy.union(committedPolicies.values), effective != childPolicy else { return }
        childPolicy = effective
        planDidChange()
    }

    // MARK: Rendering

    /// Which parts of the spec render within ``renderLimits``; cached until the spec, the
    /// limits or the child policy change. Reading it observes all three.
    var renderPlan: RenderPlan { renderPlan(limits: renderLimits) }

    /// Which parts of the spec render within `limits`; cached until the spec or the child policy
    /// change. Reading it observes both.
    func renderPlan(limits: RenderLimits) -> RenderPlan {
        let spec = spec
        let policy = childPolicy
        if let cached = renderPlanCache, cached.limits == limits, cached.childPolicy == policy { return cached }
        let plan = RenderPlan(spec: spec, limits: limits, childPolicy: policy)
        renderPlanCache = plan
        return plan
    }

    /// Resolves which plan instances mount with the current state.
    private func mountResolver(state: JSONValue? = nil) -> MountResolver? {
        guard let spec else { return nil }
        return MountResolver(plan: renderPlan, spec: spec, state: state ?? store.peek(at: "") ?? .object([:]))
    }

    // MARK: Fields

    /// Fields (elements with `checks` bound via `$bindState`) currently visible and within
    /// ``renderLimits``.
    public var visibleFields: [FormField] {
        guard var mounts = mountResolver() else { return [] }
        return FormField.fields(mounts: &mounts)
    }

    /// Runs validation for one field and records the result.
    @discardableResult
    public func validate(_ field: FormField) -> ValidationResult {
        let state = store.peek(at: "") ?? .object([:])
        let result = Validation.run(
            field.config,
            value: state.value(at: field.path),
            state: state,
            customFunctions: validators,
            valuePointer: field.path
        )
        validation.field(field.path).record(result)
        return result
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
        validation.field(field.path).touched = true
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
    private func stateDidChange(_ change: StateStore.Change) {
        guard spec != nil else { return }
        if !suppressFieldValidation {
            for field in visibleFields {
                let valueChanged = change.oldState.value(at: field.path) != change.newState.value(at: field.path)
                if validation.field(field.path).validated || (field.validateOn == .change && valueChanged) {
                    validate(field)
                }
            }
        }
        if !suppressWatchers { fireWatchers(change) }
    }

    private func withoutFieldValidation(_ body: () -> Void) {
        suppressFieldValidation = true
        body()
        suppressFieldValidation = false
    }

    private func seeding(_ body: () -> Void) {
        suppressWatchers = true
        withoutFieldValidation(body)
        suppressWatchers = false
    }

    // MARK: Events & actions

    /// Dispatches the bindings an element declares for `event` (e.g. `"press"`).
    public func emit(_ event: String, from elementKey: String, datum: JSONValue? = nil) async {
        guard let bindings = spec?.elements[elementKey]?.on[event] else { return }
        await actions.dispatch(bindings, datum: datum)
    }

    /// Runs an action by name; `params` may contain expressions.
    public func perform(_ action: String, params: [String: JSONValue] = [:]) async {
        await actions.dispatch(ActionBinding(action: action, params: params))
    }

    /// Fires `watch` bindings of mounted (visible, within ``renderLimits``) elements whose
    /// watched value changed, in render order.
    /// Each element runs one chain at a time (a newer change cancels the older chain), and
    /// a chain stops once its element is removed, hidden or a new root is loaded.
    ///
    /// Only the plan's watched pointers are compared and only the instances watching a changed
    /// one are checked, so the cost follows the watchers, not the size of the spec.
    private func fireWatchers(_ change: StateStore.Change) {
        guard var mounts = mountResolver(state: change.newState) else { return }
        let plan = mounts.plan
        let changed = plan.watchers.filter { change.oldState.value(at: $0.key) != change.newState.value(at: $0.key) }
        guard !changed.isEmpty else { return }
        // Each element starts at its first mounted instance, in render order.
        var due: [(instance: Int, key: String)] = []
        for key in Set(changed.values.joined()) {
            guard let instance = plan.instancesByKey[key]?.first(where: { mounts.isMounted($0) }) else { continue }
            due.append((instance, key))
        }
        for (_, key) in due.sorted(by: { $0.instance < $1.instance }) {
            guard let element = mounts.spec.elements[key] else { continue }
            let triggered = element.watch.sorted(by: { $0.key < $1.key })
                .filter { changed[$0.key] != nil }
                .flatMap(\.value)
            startWatcher(key: key, bindings: triggered)
        }
        #if DEBUG
        watcherMountChecks += mounts.evaluated
        #endif
    }

    private func startWatcher(key: String, bindings: [ActionBinding]) {
        watchTasks[key]?.task.cancel()
        let id = UUID()
        let generation = generation
        let task = Task { [weak self] in
            guard let self else { return }
            await actions.run(bindings, while: { self.isWatcherCurrent(key: key, generation: generation) })
            if watchTasks[key]?.id == id { watchTasks[key] = nil }
        }
        watchTasks[key] = (id, task)
    }

    /// Whether a watcher chain of `key` may go on: same root, the element still watches and one
    /// of its instances mounts. Checks only that element's instances and their ancestors.
    private func isWatcherCurrent(key: String, generation: Int) -> Bool {
        guard !Task.isCancelled, generation == self.generation, spec?.elements[key]?.watch.isEmpty == false,
              var mounts = mountResolver() else {
            return false
        }
        #if DEBUG
        defer { watcherMountChecks += mounts.evaluated }
        #endif
        return mounts.isMounted(key: key)
    }

    private func cancelWatchers(where shouldCancel: (String) -> Bool) {
        for (key, entry) in watchTasks where shouldCancel(key) {
            entry.task.cancel()
            watchTasks[key] = nil
        }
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
            confirmation = ConfirmationRequest(
                title: title,
                message: message,
                confirmLabel: confirmLabel ?? "Confirm",
                cancelLabel: cancelLabel ?? "Cancel",
                isDestructive: isDestructive,
                continuation: continuation
            )
        }
    }

    /// Completes the pending confirmation (`true` runs the action).
    public func resolveConfirmation(_ confirmed: Bool) {
        guard let pending = confirmation else { return }
        confirmation = nil
        pending.continuation?.resume(returning: confirmed)
    }
}
