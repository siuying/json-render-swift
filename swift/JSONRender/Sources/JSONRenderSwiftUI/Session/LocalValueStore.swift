import Observation

/// Values of input props that are not bound to state (no `$bindState`), owned by the session and
/// keyed by element instance (``InstancePath``).
///
/// Keeping them out of the views means a rebuilt view finds its value again: when a style
/// modifier is added or removed, when a subtree moves, or when a container recreates the rows
/// it shows. The session drops the values of instances that leave the ``RenderPlan`` (removed
/// from the spec or cut off by the render limits) and all of them when a new root is loaded.
/// Hidden elements keep theirs, as their bound values in state are kept.
@MainActor
final class LocalValueStore {
    /// One instance's values, for that instance's lifetime: a binding captures it when it is
    /// created, so it keeps addressing that instance however long it is retained. Observed
    /// separately, so typing in one unbound field does not re-render the others.
    @Observable
    final class Values {
        private(set) var props: [String: JSONValue] = [:]
        /// `false` once the instance left the plan: reads find nothing and writes are dropped,
        /// so a retained binding (a recycled row, a dismissed presentation, a late callback)
        /// cannot write into a later instance at the same path.
        private(set) var isLive = true

        func value(_ prop: String) -> JSONValue? {
            isLive ? props[prop] : nil
        }

        func set(_ value: JSONValue, for prop: String) {
            guard isLive else { return }
            props[prop] = value
        }

        /// Ends the instance; views still showing it re-render and pick up a new storage.
        fileprivate func detach() {
            isLive = false
            props = [:]
        }
    }

    private var instances: [InstancePath: Values] = [:]

    /// The values of the live instance at `path`, created on first use (reading through it
    /// observes the instance's values from the first read, so its first write re-renders).
    func storage(at path: InstancePath) -> Values {
        if let values = instances[path] { return values }
        let values = Values()
        instances[path] = values
        return values
    }

    /// The value written to `prop` of the instance at `path`, if any (observed).
    func value(_ prop: String, at path: InstancePath) -> JSONValue? {
        storage(at: path).value(prop)
    }

    func set(_ value: JSONValue, for prop: String, at path: InstancePath) {
        storage(at: path).set(value, for: prop)
    }

    /// Ends the instances `shouldRemove` returns `true` for: their values are dropped and their
    /// storage detached.
    func removeAll(where shouldRemove: (InstancePath) -> Bool) {
        for (path, values) in instances where shouldRemove(path) {
            values.detach()
            instances[path] = nil
        }
    }

    /// Instances with storage (for tests and diagnostics).
    var count: Int { instances.count }
}
