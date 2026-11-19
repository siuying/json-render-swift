/// Identifies one rendered place of an element: the element keys from the root down to it.
///
/// An element listed by several parents renders once per place, each with its own path. The
/// path does not depend on the view tree, so per-instance data the session keeps under it
/// (unbound input values, ``LocalValueStore``) survives any rebuild of the views: a style
/// modifier appearing, a subtree moving between lazy containers, a screen being pushed again.
///
/// The structure leaves room for what later milestones render: a child repeated over a state
/// array adds its item's identity to its ``Step``, and a navigation route or a presentation
/// renders its elements under its own ``Scope``.
struct InstancePath: Hashable, Sendable, CustomStringConvertible {
    /// One level of the path.
    struct Step: Hashable, Sendable {
        /// The element key.
        let key: String
        /// The identity of the repeat item this step renders (its key, or its index when the
        /// items have no key); `nil` outside a repeat.
        let item: String?

        init(key: String, item: String? = nil) {
            self.key = key
            self.item = item
        }
    }

    /// The tree a path belongs to. Everything renders in ``main`` today; routes and
    /// presentations will each get their own scope, so the same element shown on two screens
    /// keeps separate instance data.
    struct Scope: Hashable, Sendable {
        let rawValue: String
        static let main = Scope(rawValue: "")
    }

    let scope: Scope
    private(set) var steps: [Step]

    init(scope: Scope, steps: [Step]) {
        self.scope = scope
        self.steps = steps
    }

    /// The empty path of the main tree (the parent of the root element).
    static let empty = InstancePath(scope: .main, steps: [])

    /// A path of plain element keys, from the root.
    init(keys: [String]) {
        self.init(scope: .main, steps: keys.map { Step(key: $0) })
    }

    /// The path of the child `key` of the element at this path.
    func appending(_ key: String, item: String? = nil) -> InstancePath {
        var copy = self
        copy.steps.append(Step(key: key, item: item))
        return copy
    }

    /// Number of levels (the root element is level 1).
    var count: Int { steps.count }

    /// The element keys from the root.
    var keys: [String] { steps.map(\.key) }

    /// Whether `key` already renders on this path (a reference cycle).
    func contains(key: String) -> Bool {
        steps.contains { $0.key == key }
    }

    var description: String {
        steps.map { step in step.item.map { "\(step.key)[\($0)]" } ?? step.key }.joined(separator: "/")
    }
}

extension InstancePath: ExpressibleByArrayLiteral {
    /// A path of plain element keys, from the root.
    init(arrayLiteral keys: String...) {
        self.init(keys: keys)
    }
}
