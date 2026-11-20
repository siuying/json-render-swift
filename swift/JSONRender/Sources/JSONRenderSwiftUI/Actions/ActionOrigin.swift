/// What an action chain's `$item`, `$index` and item pointers resolve against at one binding.
struct ActionTarget {
    var scope: RepeatScope?
    /// The chain's lifetime ended: ``scope`` holds the item's last index and value but no base
    /// path, so item pointers resolve to absent, and state built-ins whose destination depends on
    /// the item are refused.
    var isDetached = false
}

/// The repeat item an action chain acts for: the item of the instance whose lifetime
/// (``InstanceLifetime``) the chain holds: an element's events, a `List` row's, a container's
/// lifecycle events, a watcher's.
///
/// The chain resolves its item at each binding, after the binding's confirmation and after the
/// previous binding's handler returned, so it acts on the item where it is then, never where it
/// was when the chain started. Whether it is still the same item is the lifetime's call: once the
/// lifetime ended (the item removed, re-pointed, or moved while its identity was ambiguous, even by
/// the chain's own `removeState`), the origin is detached for good. Later bindings then see the
/// item's last value and index from just before the change (so `[removeState, save]` saves the
/// removed item's data), and state built-ins whose destination depends on the item halt the chain.
@MainActor
final class ActionOrigin {
    private let lifetime: InstanceLifetime
    private let store: StateStore
    /// Where the lifetime's instance is planned now.
    private let locate: () -> RenderPlan.ItemScope?
    private var snapshot: RepeatScope?
    private var detached = false

    init(lifetime: InstanceLifetime, store: StateStore, locate: @escaping () -> RenderPlan.ItemScope?) {
        self.lifetime = lifetime
        self.store = store
        self.locate = locate
        _ = target()
    }

    /// The lifetime the chain writes as (``FormSession/write(as:_:)``) while it is attached.
    var writer: InstanceLifetime? {
        detached || !lifetime.isLive ? nil : lifetime
    }

    /// The item now, or its last snapshot once the lifetime ended.
    func target() -> ActionTarget {
        if !detached, lifetime.isLive, let scope = locate() {
            snapshot = RepeatScope(item: store.peek(at: scope.basePath), index: scope.index, basePath: scope.basePath)
            return ActionTarget(scope: snapshot)
        }
        if !detached {
            detached = true
            if let last = lifetime.lastScope { snapshot = last }
        }
        return ActionTarget(scope: snapshot.map { RepeatScope(item: $0.item, index: $0.index, basePath: nil) }, isDetached: true)
    }
}

extension ActionBinding {
    /// The params of each state built-in that decide where it writes.
    private static let destinationParams: [String: [String]] = [
        "setState": ["statePath"],
        "pushState": ["statePath", "clearStatePath"],
        "removeState": ["statePath", "index"],
        "resetForm": ["statePath"],
    ]

    /// Whether the binding is a state built-in whose destination depends on its repeat item: a
    /// destination param mentions `$item`, `$index` or `$bindItem`. A value param that does (e.g.
    /// `setState` of a literal path to `$index`) doesn't decide where the write lands.
    var destinationDependsOnItem: Bool {
        guard let params = Self.destinationParams[action] else { return false }
        return params.contains { name in self.params[name].map(Self.mentionsItem) ?? false }
    }

    private static func mentionsItem(_ value: JSONValue) -> Bool {
        switch value {
        case .object(let members):
            if members["$item"] != nil || members["$index"] != nil || members["$bindItem"] != nil { return true }
            return members.values.contains(where: mentionsItem)
        case .array(let items):
            return items.contains(where: mentionsItem)
        default:
            return false
        }
    }
}
