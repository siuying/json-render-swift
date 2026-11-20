import Observation

/// The lifetime of one planned element instance: from when its ``InstancePath`` enters the
/// ``RenderPlan`` until a re-plan drops it (its repeat item removed, its element removed or cut
/// off, a new root). A path that leaves the plan and comes back (an item removed and re-added with
/// the same key) is a new lifetime.
///
/// Everything that acts for an instance after it rendered holds its lifetime rather than its path:
/// unbound input values live in it, a `$bindItem` binding writes only while it is live, blur
/// validation is dropped once it ended, and an event's action chain resolves its item against it
/// (``ActionOrigin``). So a retained binding, a late callback or a running chain can never act on
/// a later instance at the same path.
@MainActor
@Observable
final class InstanceLifetime {
    @ObservationIgnored let path: InstancePath
    /// Values of the instance's unbound input props. Observed separately, so typing in one unbound
    /// field does not re-render the others.
    private(set) var props: [String: JSONValue] = [:]
    /// `false` once the instance left the plan: reads find nothing and writes are dropped.
    private(set) var isLive = true
    /// Inside a repeat, where the instance's item was and its value just before the instance
    /// ended; `nil` while live and outside a repeat.
    @ObservationIgnored private(set) var lastScope: RepeatScope?

    init(path: InstancePath) {
        self.path = path
    }

    /// A lifetime that has already ended (for an instance that is not planned).
    static func ended(at path: InstancePath) -> InstanceLifetime {
        let lifetime = InstanceLifetime(path: path)
        lifetime.isLive = false
        return lifetime
    }

    func value(_ prop: String) -> JSONValue? {
        isLive ? props[prop] : nil
    }

    /// Writes an unbound value; returns `false` (writing nothing) once the instance ended.
    @discardableResult
    func set(_ value: JSONValue, for prop: String) -> Bool {
        guard isLive else { return false }
        props[prop] = value
        return true
    }

    /// Ends the instance; views still showing it re-render and pick up a new lifetime.
    fileprivate func end(lastScope: RepeatScope?) {
        self.lastScope = lastScope
        isLive = false
        props = [:]
    }
}

/// The lifetimes of the planned instances the views have asked for, keyed by ``InstancePath``,
/// with their unbound input values (props without `$bindState`).
///
/// Keeping values out of the views means a rebuilt view finds its value again: when a style
/// modifier is added or removed, when a subtree moves, or when a container recreates the rows
/// it shows. The session ends the lifetimes of instances that leave the ``RenderPlan`` (removed
/// from the spec, cut off by the render limits, or of a removed repeat item) and all of them when
/// a new root is loaded. Hidden elements keep theirs, as their bound values in state are kept.
@MainActor
final class LocalValueStore {
    private var instances: [InstancePath: InstanceLifetime] = [:]

    /// The lifetime of the instance at `path`, created on first use (reading through it observes
    /// the instance's values from the first read, so its first write re-renders). The session
    /// asks only for planned instances (``FormSession/lifetime(at:)``).
    func lifetime(at path: InstancePath) -> InstanceLifetime {
        if let lifetime = instances[path] { return lifetime }
        let lifetime = InstanceLifetime(path: path)
        instances[path] = lifetime
        return lifetime
    }

    /// The value written to `prop` of the instance at `path`, if any (observed).
    func value(_ prop: String, at path: InstancePath) -> JSONValue? {
        lifetime(at: path).value(prop)
    }

    func set(_ value: JSONValue, for prop: String, at path: InstancePath) {
        lifetime(at: path).set(value, for: prop)
    }

    /// Ends the lifetimes `shouldRemove` returns `true` for, recording where each one's item last
    /// was (`lastScope`).
    func removeAll(where shouldRemove: (InstancePath) -> Bool, lastScope: (InstancePath) -> RepeatScope? = { _ in nil }) {
        for (path, lifetime) in instances where shouldRemove(path) {
            lifetime.end(lastScope: lastScope(path))
            instances[path] = nil
        }
    }

    /// Instances with a lifetime (for tests and diagnostics).
    var count: Int { instances.count }
}
