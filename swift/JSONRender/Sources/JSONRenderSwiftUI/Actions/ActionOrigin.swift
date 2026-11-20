/// What an action chain's `$item`, `$index` and item pointers resolve against at one binding.
struct ActionTarget {
    var scope: RepeatScope?
    /// The chain's item is gone (or another item took its place): ``scope`` holds the item's last
    /// index and value but no base path, so item pointers resolve to absent, and the state
    /// built-ins that address the item by position are refused.
    var isDetached = false
}

/// The repeat item an action chain acts for: an element instance's item (events, container
/// events) or a watcher's.
///
/// A chain resolves its item at each binding, after the binding's confirmation and after the
/// previous binding's handler returned, so it acts on the item where it is then, never where it
/// was when the chain started. Once the item is gone the origin is detached for good: later
/// bindings see the item's last value and index (so `[removeState, save]` saves the removed
/// item's data), and positional mutations are refused.
///
/// An item identified by a unique key is the same item wherever it moves. An item identified by
/// its position (no usable key) or by a duplicated key is only taken to be the same while its
/// value is unchanged since the chain last resolved it (or since the chain's own state built-ins
/// wrote it); if someone else changed it during a suspension, the origin detaches.
@MainActor
final class ActionOrigin {
    struct Location {
        let scope: RenderPlan.ItemScope
        /// The item's identity is not backed by a unique key.
        let isAmbiguous: Bool
    }

    private let store: StateStore
    /// Where the item is now; `nil` once it is gone.
    private let locate: () -> Location?
    /// Where the item was when it went away, when known (``InstanceLifetime/lastScope``).
    private let lastKnown: () -> RepeatScope?
    private var snapshot: RepeatScope?
    private var detached = false

    init(store: StateStore, locate: @escaping () -> Location?, lastKnown: @escaping () -> RepeatScope? = { nil }) {
        self.store = store
        self.locate = locate
        self.lastKnown = lastKnown
        refresh()
    }

    /// The item now, or its last snapshot once it is gone.
    func target() -> ActionTarget {
        if !detached, let location = locate() {
            let item = store.peek(at: location.scope.basePath)
            if !location.isAmbiguous || snapshot == nil || snapshot?.item == item {
                snapshot = RepeatScope(item: item, index: location.scope.index, basePath: location.scope.basePath)
                return ActionTarget(scope: snapshot)
            }
        }
        if !detached {
            detached = true
            if let last = lastKnown() { snapshot = last }
        }
        return ActionTarget(scope: snapshot.map { RepeatScope(item: $0.item, index: $0.index, basePath: nil) }, isDetached: true)
    }

    /// Takes the item's current value as its own (after a state built-in of the chain wrote it).
    func refresh() {
        guard !detached, let location = locate() else { return }
        let scope = location.scope
        snapshot = RepeatScope(item: store.peek(at: scope.basePath), index: scope.index, basePath: scope.basePath)
    }
}

extension ActionBinding {
    /// Whether the binding's params address its repeat item by position: `$index` or `$bindItem`
    /// anywhere, or a top-level `$item` (which resolves to the item's pointer for actions).
    var addressesItemPosition: Bool {
        params.values.contains { value in value["$item"] != nil || Self.mentionsPosition(value) }
    }

    private static func mentionsPosition(_ value: JSONValue) -> Bool {
        switch value {
        case .object(let members):
            if members["$index"] != nil || members["$bindItem"] != nil { return true }
            return members.values.contains(where: mentionsPosition)
        case .array(let items):
            return items.contains(where: mentionsPosition)
        default:
            return false
        }
    }
}
