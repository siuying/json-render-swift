/// What an action chain's `$item`, `$index` and item pointers resolve against at one binding.
struct ActionTarget {
    var scope: RepeatScope?
    /// The chain's lifetime ended: ``scope`` holds the item's last index and value but no base
    /// path, so item pointers resolve to absent, and state built-ins with a computed destination
    /// are refused.
    var isDetached = false
    /// The lifetime ended by anything but one of the chain's own state built-ins: nothing more runs.
    var halts = false
}

/// The repeat item an action chain acts for: the item of the instance whose lifetime
/// (``InstanceLifetime``) the chain holds: an element's events, a `List` row's, a container's
/// lifecycle events, a watcher's. A watcher's chain holds the lifetimes of every placement of its
/// logical item (instances that render the same item, ``RenderPlan/WatcherID``) and acts through
/// whichever of them is still live, so it outlives one placement moving onto another item.
///
/// The chain resolves its item at each binding, after the binding's confirmation and after the
/// previous binding's handler returned, so it acts on the item where it is then, never where it
/// was when the chain started. Whether it is still the same item is the lifetimes' call: once all
/// of them ended (the item removed, re-pointed, replaced, or moved while its identity was
/// ambiguous), the origin is detached for good, and what happens next depends on who ended them:
/// - anything but the chain itself (another chain, the user, the host, the stream): the chain
///   halts; nothing more of it runs, whatever its destination;
/// - one of the chain's own state built-ins (its `removeState` removed its own row): later bindings
///   see the item's last value and index from just before the change (so `[removeState, save]`
///   saves the removed item's data) and may run host actions and writes to literal paths, but a
///   state built-in whose destination is an expression (``ActionBinding/hasComputedDestination(screenSemantics:)``)
///   halts the chain.
@MainActor
final class ActionOrigin {
    /// The placements' lifetimes, in render order.
    private let lifetimes: [InstanceLifetime]
    private let store: StateStore
    /// Where a lifetime's instance is planned now: `.some(nil)` outside any repeat (e.g. in a
    /// sheet), `nil` when it is not planned.
    private let locate: (InstanceLifetime) -> RenderPlan.ItemScope??
    private var snapshot: RepeatScope?
    /// The lifetime the chain last acted through.
    private var current: InstanceLifetime?
    private var detached = false
    /// Every lifetime ended during one of the chain's own state built-ins (``runOwnStep(_:)``).
    private(set) var retiredItself = false
    /// One of the chain's own state built-ins is running.
    private(set) var isRunningOwnStep = false
    /// The chain runs on once every lifetime ended, whoever ended them, as if its own step had
    /// (a `disappear` chain, which the end of its instance starts): it never halts for that.
    var outlivesLifetimes = false

    init(lifetimes: [InstanceLifetime], store: StateStore, locate: @escaping (InstanceLifetime) -> RenderPlan.ItemScope??) {
        self.lifetimes = lifetimes
        self.store = store
        self.locate = locate
        current = lifetimes.first
        _ = target()
    }

    /// Whether one of the placements' lifetimes is live (always `false` once detached).
    var isLive: Bool {
        !detached && lifetimes.contains(where: \.isLive)
    }

    /// The lifetime the chain writes as (``FormSession/write(as:_:)``) while it is attached.
    var writer: InstanceLifetime? {
        detached ? nil : lifetimes.first(where: \.isLive)
    }

    /// Runs one of the chain's own state writes (synchronously), noting whether it ended the last
    /// live lifetimes itself: each was ended by a commit the step made, not by one a state observer
    /// made while the step's commit was being notified (a host removing the row from an observer
    /// is not the chain's own step).
    func runOwnStep(_ body: () -> Void) {
        let live = detached ? [] : lifetimes.filter(\.isLive)
        let depth = store.commitDepth
        let start = store.lastSerial
        let outer = isRunningOwnStep
        isRunningOwnStep = true
        body()
        isRunningOwnStep = outer
        guard !live.isEmpty, !lifetimes.contains(where: \.isLive) else { return }
        retiredItself = live.allSatisfy { lifetime in
            guard let commit = lifetime.endedBy else { return false }
            return commit.depth == depth && commit.serial > start
        }
    }

    /// The item now, or its last snapshot once every lifetime ended.
    func target() -> ActionTarget {
        if !detached {
            for lifetime in lifetimes where lifetime.isLive {
                guard case .some(let planned) = locate(lifetime) else { continue }
                current = lifetime
                snapshot = planned.map { RepeatScope(item: store.peek(at: $0.basePath), index: $0.index, basePath: $0.basePath) }
                return ActionTarget(scope: snapshot)
            }
            detached = true
            if let last = current?.lastScope { snapshot = last }
        }
        return ActionTarget(
            scope: snapshot.map { RepeatScope(item: $0.item, index: $0.index, basePath: nil) }, isDetached: true, halts: !retiredItself && !outlivesLifetimes
        )
    }
}

extension ActionBinding {
    /// The params of each state built-in that decide where it writes.
    private static let destinationParams: [String: [String]] = [
        "setState": ["statePath"],
        "pushState": ["statePath", "clearStatePath"],
        "removeState": ["statePath", "index"],
        "resetForm": ["statePath"],
        "push": ["stack"],
        "pop": ["stack"],
        "popToRoot": ["stack"],
        "selectTab": ["tabView"],
        "present": ["sheet"],
        "dismiss": ["sheet"],
    ]

    /// Whether the binding is a state built-in whose destination is computed: a destination param
    /// is an expression (any object or array: `$item`, `$index`, `$bindItem`, but also `$state`,
    /// `$cond` or `$template`, which can resolve to where the chain's gone item was) rather than a
    /// literal string or number. A value param that is an expression (e.g. `setState` of a literal
    /// path to `$index`) doesn't decide where the write lands.
    /// The navigation actions' targets count only for a session with screen semantics (without
    /// them those names are ordinary host actions).
    func hasComputedDestination(screenSemantics: Bool) -> Bool {
        if !screenSemantics, ActionDispatcher.navigationActions.contains(action) { return false }
        guard let params = Self.destinationParams[action] else { return false }
        return params.contains { name in
            switch self.params[name] {
            case .object?, .array?: true
            default: false
            }
        }
    }
}
