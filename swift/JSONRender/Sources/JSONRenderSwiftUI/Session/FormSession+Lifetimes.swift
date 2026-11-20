import Foundation

extension FormSession {
    // MARK: Lifetimes

    /// The lifetime of the instance at `path` (``InstanceLifetime``): its live lifetime, started
    /// with the instance's current lineage the first time it is asked for. A path inside a repeat
    /// item that is not planned gets an ended lifetime, so a view rendering a removed row once more
    /// can't start one. Reading it observes whether it is live, so a view rendering the instance
    /// re-renders (and picks up a new lifetime) when it ends.
    func lifetime(at path: InstancePath) -> InstanceLifetime {
        let lifetime: InstanceLifetime
        if let existing = localValues.existing(at: path) {
            lifetime = existing
        } else {
            let plan = renderPlan
            let instance = plan.instance(at: path)
            if !path.items.isEmpty, instance == nil { return .ended(at: path) }
            lifetime = localValues.lifetime(at: path, lineage: instance.map { plan.lineage(of: $0) } ?? [])
        }
        _ = lifetime.isLive
        return lifetime
    }

    /// The origin of an action chain for the instance whose lifetime is `lifetime`: its item, where
    /// the current plan has it, while the lifetime lives; the item's last snapshot after.
    func origin(for lifetime: InstanceLifetime) -> ActionOrigin {
        ActionOrigin(lifetime: lifetime, store: store) { [weak self] in
            guard let self, let instance = renderPlan.instance(at: lifetime.path) else { return nil }
            return renderPlan.instances[instance].scope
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
    /// such an array. Writes inside items (typing) only compare pointers.
    func endLifetimesOfMovedItems(_ change: StateStore.Change) {
        let watched = localValues.watchedArrays
        guard !watched.isEmpty else { return }
        let written = change.pointers.map { PointerPath(JSONPointer.canonical($0, in: change.oldState)) }
        var moved: [String: Int] = [:]
        for (array, last) in watched {
            if let first = firstMovedItem(of: array, through: last, written: written, change: change) { moved[array] = first }
        }
        guard !moved.isEmpty else { return }
        let plan = renderPlanCache
        lifetimesEnded(localValues.itemsMoved(moved) { Self.lastScope(at: $0, in: plan, state: change.oldState) })
    }

    /// The first index, up to `last`, at which `change` may have moved an item of the array at
    /// `array`; `nil` when it moved none of them. A change that rewrote the array (or an ancestor)
    /// may have moved every item once the array lost items (which one went can't be told from the
    /// values), else every item from the first that differs. A write inside an item, or past the
    /// end, moves none.
    private func firstMovedItem(of array: String, through last: Int, written: [PointerPath], change: StateStore.Change) -> Int? {
        let location = PointerPath(array)
        var first: Int?
        for pointer in written where pointer.relation(to: location) == .whole {
            guard let old = change.oldState.value(at: array)?.arrayValue,
                  let new = change.newState.value(at: array)?.arrayValue, new.count >= old.count else { return 0 }
            for index in 0..<min(last + 1, old.count, first ?? .max) {
                #if DEBUG
                localValues.lifetimeChecks += 1
                #endif
                if old[index] != new[index] {
                    first = index
                    break
                }
            }
        }
        return first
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
