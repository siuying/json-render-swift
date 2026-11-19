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
    /// One instance's values; observed separately, so typing in one unbound field does not
    /// re-render the others.
    @Observable
    final class Values {
        var props: [String: JSONValue] = [:]
    }

    private var instances: [InstancePath: Values] = [:]

    /// The value written to `prop` of the instance at `path`, if any (observed).
    func value(_ prop: String, at path: InstancePath) -> JSONValue? {
        if let values = instances[path] { return values.props[prop] }
        // Observe the instance's values from the first read, so its first write re-renders.
        let values = Values()
        instances[path] = values
        return values.props[prop]
    }

    func set(_ value: JSONValue, for prop: String, at path: InstancePath) {
        let values = instances[path] ?? Values()
        instances[path] = values
        values.props[prop] = value
    }

    /// Drops the values of the instances `shouldRemove` returns `true` for.
    func removeAll(where shouldRemove: (InstancePath) -> Bool) {
        for path in instances.keys where shouldRemove(path) {
            instances[path] = nil
        }
    }
}
