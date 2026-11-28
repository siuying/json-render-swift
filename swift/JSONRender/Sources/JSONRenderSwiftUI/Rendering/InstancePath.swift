/// Identifies one rendered place of an element: the element keys from the root down to it.
///
/// An element listed by several parents renders once per place, each with its own path. The
/// path does not depend on the view tree, so per-instance data the session keeps under it
/// (unbound input values, ``LocalValueStore``) survives any rebuild of the views: a style
/// modifier appearing, a subtree moving between lazy containers, a screen being pushed again.
///
/// A child of a `repeat` element renders once per item of a state array; its ``Step`` carries
/// the item's ``ItemIdentity``, so values and validation stay with the item when items are
/// inserted, removed or reordered. Navigation uses the same steps: a pushed screen is an item of
/// its stack's path (its step carries the entry's identity), and a sheet's content is planned
/// under the sheet's own path while it is presented.
struct InstancePath: Hashable, Sendable, CustomStringConvertible {
    /// One level of the path.
    struct Step: Hashable, Sendable, CustomStringConvertible {
        /// The element key.
        let key: String
        /// The identity of the repeat item this step renders, on the children of a `repeat`
        /// element; `nil` elsewhere.
        let item: ItemIdentity?

        init(key: String, item: ItemIdentity? = nil) {
            self.key = key
            self.item = item
        }

        var description: String {
            item.map { "\(key)[\($0)]" } ?? key
        }
    }

    /// The tree a path belongs to. Everything renders in ``main``, pushed screens and sheets
    /// included: their item steps and sheet steps keep the same element on two screens apart.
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
    func appending(_ key: String, item: ItemIdentity? = nil) -> InstancePath {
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

    /// The repeat items along the path, outermost first (empty outside a repeat).
    var items: [ItemIdentity] { steps.compactMap(\.item) }

    var description: String {
        steps.map(\.description).joined(separator: "/")
    }
}

extension InstancePath: ExpressibleByArrayLiteral {
    /// A path of plain element keys, from the root.
    init(arrayLiteral keys: String...) {
        self.init(keys: keys)
    }
}

/// The identity of one item of a `repeat` among the items of its array.
///
/// With `repeat.key`, an item is identified by its key field converted like JavaScript
/// `String(value)` (so `1` and `"1"` are the same key); only strings, numbers and booleans are
/// keys. Items without a usable key (no `repeat.key`, a missing, `null`, object or array field)
/// are identified by their index. Items that repeat an earlier item's key are told apart by how
/// many items before them have that key, so every item renders, but those duplicates follow
/// their order rather than their data when the array is reordered.
enum ItemIdentity: Hashable, Sendable, CustomStringConvertible {
    /// The item's key; `occurrence` counts the earlier items with the same key.
    case key(String, occurrence: Int)
    /// The item's index in the array.
    case index(Int)

    var description: String {
        switch self {
        case .key(let key, 0): key
        case .key(let key, let occurrence): "\(key) (\(occurrence + 1))"
        case .index(let index): "#\(index)"
        }
    }
}
