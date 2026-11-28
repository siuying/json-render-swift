import Foundation

extension FormSession {
    // MARK: Lifetimes

    /// The lifetime of the instance at `path` (``InstanceLifetime``): its live lifetime, started
    /// with the instance's current lineage the first time it is asked for. A path that acts as an
    /// instance (``actsAsInstance(_:)``: inside a repeat item, a stack's route entries included, or
    /// a navigation boundary) and is not planned gets an ended lifetime, so a view rendering a
    /// removed row, a popped screen, a dismissed sheet or a removed tab once more can't start one. Reading it observes whether it is live, so a view rendering the instance
    /// re-renders (and picks up a new lifetime) when it ends.
    func lifetime(at path: InstancePath) -> InstanceLifetime {
        let lifetime: InstanceLifetime
        if let existing = localValues.existing(at: path) {
            lifetime = existing
        } else {
            let plan = renderPlan
            let instance = plan.instance(at: path)
            if instance == nil, actsAsInstance(path) { return .ended(at: path) }
            lifetime = localValues.lifetime(at: path, lineage: instance.map { plan.lineage(of: $0) } ?? [])
        }
        _ = lifetime.isLive
        return lifetime
    }

    /// Whether `path` is below a `Sheet` (whose children are planned only while it is presented);
    /// always `false` without screen semantics.
    func isInsidePresentation(_ path: InstancePath) -> Bool {
        guard hasScreenSemantics, let spec = storedSpecValue else { return false }
        return path.steps.dropLast().contains { spec.elements[$0.key]?.type == NavigationElements.sheet }
    }

    /// Whether the instance at `path` acts for itself: its chains (events, watchers, container
    /// chains) hold its lifetime (``ActionOrigin``) and halt once something else ends it. That is
    /// every instance inside a repeat item (a pushed screen is an item of its stack's path) or a
    /// navigation boundary: the content of a `Sheet`, a `Tab` and what it holds, a column of a
    /// `NavigationSplitView` and what it holds. Such a boundary's instance stays planned across a
    /// tab switch, a hidden column or a re-render, and leaves the plan (ending every lifetime in it)
    /// only when the spec or a dismissal removes it, so its chains halt then and only then. Without
    /// screen semantics only repeat items act for themselves: the navigation components' names are
    /// ordinary element types.
    func actsAsInstance(_ path: InstancePath) -> Bool {
        guard path.items.isEmpty else { return true }
        guard hasScreenSemantics, let spec = storedSpecValue else { return false }
        let types = path.steps.map { spec.elements[$0.key]?.type }
        for (index, type) in types.enumerated() {
            if type == NavigationElements.tab || type == NavigationElements.destination { return true }
            if type == NavigationElements.sheet, index < types.count - 1 { return true }
            if index > 0, types[index - 1] == NavigationElements.splitView { return true }
        }
        return false
    }

    /// The origin of an action chain for the instance whose lifetime is `lifetime`: its item, where
    /// the current plan has it, while the lifetime lives; the item's last snapshot after.
    func origin(for lifetime: InstanceLifetime) -> ActionOrigin {
        origin(for: [lifetime])
    }

    /// The origin of a chain for one logical item rendered by several placements (a watcher's):
    /// the item where the current plan has the first of their lifetimes that is still live.
    func origin(for lifetimes: [InstanceLifetime]) -> ActionOrigin {
        ActionOrigin(lifetimes: lifetimes, store: store) { [weak self] lifetime in
            guard let self, let instance = renderPlan.instance(at: lifetime.path) else { return nil }
            return .some(renderPlan.instances[instance].scope)
        }
    }

    /// After a re-plan: ends every lifetime the new plan doesn't tie to its items (see
    /// ``InstanceLifetime``), recording where its item was in `previous` with `previousState`.
    func reconcileLifetimes(previous: RenderPlan?, previousState: JSONValue) {
        let plan = renderPlan
        let ended = localValues.revalidate(
            lineage: { path in plan.instance(at: path).map { plan.lineage(of: $0) } },
            lastScope: { Self.lastScope(at: $0, in: previous, state: previousState) }
        )
        lifetimesEnded(ended)
    }

    /// Before a state change re-plans: works out which arrays on live lifetimes' logical paths the
    /// change may have moved items of, and ends the lifetimes with an item there that is or was
    /// ambiguous (see ``InstanceLifetime``), recording their items' last positions in the plan and
    /// state before the change. The next re-plan also ends lifetimes whose item turned ambiguous in
    /// such an array. A write that replaces or clears an item's slot (`/rows/3` itself) ends every
    /// lifetime of that item, keyed or not, unless one of the item's own handles made it (an
    /// in-place edit: ``write(as:_:)``). Writes inside items (typing) only compare pointers.
    ///
    /// A batch (``StateStore/update(_:)``) with more than one write that can move or replace items
    /// (a write at or above a watched array, or of one of its slots) is not attributed write by
    /// write: every lifetime with an item in an array those writes touched, or inside one, ends.
    func endLifetimesOfMovedItems(_ change: StateStore.Change) {
        let watched = localValues.watchedArrays
        guard !watched.isEmpty else { return }
        let canonical = change.pointers.map { JSONPointer.canonical($0, in: change.oldState) }
        let written = canonical.map(PointerPath.init)
        // Only the arrays at, above or below a written location.
        let related = localValues.watchedIndex.related(to: canonical)
        let plan = renderPlanCache
        let lastScope = { Self.lastScope(at: $0, in: plan, state: change.oldState) }
        if written.count > 1 {
            var touched: Set<String> = []
            var moving = 0
            for pointer in written {
                let arrays = related.filter { array in
                    switch pointer.relation(to: PointerPath(array)) {
                    case .whole, .slot: true
                    case .item, .unrelated: false
                    }
                }
                if !arrays.isEmpty { moving += 1 }
                touched.formUnion(arrays)
            }
            if moving > 1 {
                lifetimesEnded(localValues.itemsUnder(Array(touched), lastScope: lastScope))
                return
            }
        }
        var moved: [String: Int] = [:]
        var slots: [String: Set<Int>] = [:]
        var keys = KeyIndex(state: change.newState)
        for array in related {
            guard let watch = watched[array] else { continue }
            #if DEBUG
            localValues.arraysConsidered += 1
            #endif
            if let first = firstMovedItem(of: array, watch: watch, written: written, change: change, keys: &keys) { moved[array] = first }
            let location = PointerPath(array)
            for pointer in written {
                guard case .slot(let index) = pointer.relation(to: location), index <= watch.last,
                      !isOwnWrite(change, at: array, index: index) else { continue }
                slots[array, default: []].insert(index)
            }
        }
        guard !moved.isEmpty || !slots.isEmpty else { return }
        if !slots.isEmpty { lifetimesEnded(localValues.itemsReplaced(slots, lastScope: lastScope)) }
        if !moved.isEmpty { lifetimesEnded(localValues.itemsMoved(moved, lastScope: lastScope)) }
    }

    /// Runs `body` (state writes) as a write by a handle of the instance whose lifetime is `lifetime`:
    /// a write that replaces the slot of one of that instance's own items is an in-place edit of
    /// the item, not a replacement (``endLifetimesOfMovedItems(_:)``).
    ///
    /// Only the commits `body` makes itself are the handle's writes: a commit a state observer
    /// makes while one of them is being notified is one level deeper and never inherits the writer,
    /// so an observer replacing the item's slot replaces the item.
    func write(as lifetime: InstanceLifetime?, _ body: () -> Void) {
        let previous = writer
        writer = lifetime?.isLive == true ? lifetime.map { ($0, store.commitDepth) } : nil
        defer { writer = previous }
        body()
    }

    /// Whether `change` is the writer's own write of the slot `index` of the array at `array`: made
    /// by the writer itself (not by an observer during its notification) to one of its own items.
    private func isOwnWrite(_ change: StateStore.Change, at array: String, index: Int) -> Bool {
        guard let writer, change.commit.depth == writer.depth else { return false }
        return writer.lifetime.positions.contains { $0.array == array && $0.index == index }
    }

    /// The first index, up to `watch.last`, at which `change` may have moved an item of the array
    /// at `array`; `nil` when it moved none of them. A change that rewrote the array (or an
    /// ancestor) may have moved every item once the array lost items (which one went can't be told
    /// from the values), else every item from the first that differs from the array where it is
    /// now: inside the same keyed items it was inside of, wherever they moved (``relocated(_:watch:keys:)``).
    /// A write inside an item, or past the end, moves none.
    private func firstMovedItem(
        of array: String, watch: LocalValueStore.WatchedArray, written: [PointerPath], change: StateStore.Change, keys: inout KeyIndex
    ) -> Int? {
        let location = PointerPath(array)
        guard written.contains(where: { $0.relation(to: location) == .whole }) else { return nil }
        guard let old = change.oldState.value(at: array)?.arrayValue, let now = relocated(array, watch: watch, keys: &keys),
              let new = change.newState.value(at: now)?.arrayValue, new.count >= old.count else { return 0 }
        for index in 0..<min(watch.last + 1, old.count) {
            #if DEBUG
            localValues.lifetimeChecks += 1
            #endif
            if old[index] != new[index] { return index }
        }
        return nil
    }

    /// Where the array at `array` is in the new state: each unambiguously keyed item it is inside
    /// of is looked up by its key where it is now (`nil` when it is gone or its key is no longer
    /// unique); items identified by position stay at their index.
    private func relocated(_ array: String, watch: LocalValueStore.WatchedArray, keys: inout KeyIndex) -> String? {
        var tokens = PointerPath(array).tokens
        for position in watch.enclosing {
            let depth = PointerPath(position.array).tokens.count
            guard depth < tokens.count else { return nil }
            guard let key = position.key, let field = position.keyField, !position.isAmbiguous else { continue }
            let parent = JSONPointer.pointer(Array(tokens[..<depth]))
            guard let index = keys.index(of: key, field: field, in: parent) else { return nil }
            tokens[depth] = String(index)
        }
        return JSONPointer.pointer(tokens)
    }

    /// Before a merge's state replaces the live state: ends the lifetimes of every item in the
    /// repeated arrays the stream won (``StateMerge``: `replaced`, live pointers), so nothing that
    /// acted for them (unbound values, validation records, bindings, chains) acts on what the
    /// stream put there.
    func endLifetimesOfStreamedArrays(_ replaced: [String]) {
        guard !replaced.isEmpty else { return }
        let plan = renderPlanCache
        let state = store.peek(at: "") ?? .object([:])
        lifetimesEnded(localValues.itemsUnder(replaced) { Self.lastScope(at: $0, in: plan, state: state) })
    }

    private func lifetimesEnded(_ ids: [UInt64]) {
        guard !ids.isEmpty else { return }
        let ended = Set(ids)
        validation.removeRecords { key in
            if case .lifetime(let id) = key { return ended.contains(id) }
            return false
        }
    }
}

/// The items of arrays in one state by key, built once per array and key field.
private struct KeyIndex {
    let state: JSONValue
    /// Per array and key field: each key's index, `nil` for a key several items have.
    private var indexes: [String: [String: Int?]] = [:]

    init(state: JSONValue) {
        self.state = state
    }

    /// The index of the one item of the array at `array` whose `field` is `key`.
    mutating func index(of key: String, field: String, in array: String) -> Int? {
        let id = field + "\u{0}" + array
        if indexes[id] == nil {
            var index: [String: Int?] = [:]
            let config = RepeatConfig(statePath: .null, key: field)
            for (offset, item) in (state.value(at: array)?.arrayValue ?? []).enumerated() {
                guard let itemKey = config.identityKey(of: item) else { continue }
                index[itemKey] = index[itemKey] == nil ? offset : .some(nil)
            }
            indexes[id] = index
        }
        return indexes[id]?[key] ?? nil
    }
}
