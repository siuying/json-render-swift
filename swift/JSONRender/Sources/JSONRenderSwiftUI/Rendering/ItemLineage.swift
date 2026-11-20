/// One step of a logical state location: an object member, or an array item by its identity.
///
/// A logical location names *which* item a value belongs to, not where it is now: the item steps
/// carry the item's ``ItemIdentity`` in its array (under the key field that array is identified
/// by), so the location survives the item moving, and a different item at the same index is a
/// different location.
enum LogicalStep: Hashable, Sendable {
    case member(String)
    /// An array item; `keyedBy` is the key field of its array (`nil` when it is identified by its
    /// position).
    case item(ItemIdentity, keyedBy: String?)
}

/// Where an array item on an instance's logical path is in state, as of one plan.
struct ItemPosition: Hashable, Sendable {
    /// The canonical pointer of the item's array.
    let array: String
    let index: Int
    /// The item's key in its array (``RepeatConfig/identityKey(of:)``); `nil` when it is identified
    /// by its position.
    let key: String?
    /// The field the item's key is read from (`repeat.key`); `nil` when it is identified by its
    /// position.
    var keyField: String? = nil
    /// The item's identity is not backed by a unique key: it is identified by its position (no
    /// usable key, or an array no `repeat` identifies), shares its key with another planned item,
    /// or its array has items the plan never looked at (which could share its key).
    let isAmbiguous: Bool
}

/// One repeat item an instance renders in: which item it is (``Identity``) and where it, and every
/// array item on the way to it, is now (``positions``).
struct ItemAnchor: Hashable, Sendable {
    /// Which logical item this is. Two anchors with equal identities are the same item; anything
    /// else (another array, another key field, another key, another enclosing item) is not.
    struct Identity: Hashable, Sendable {
        /// The array's logical location from the state root. An item-relative source
        /// (`{ "$item": "rows" }`) and an absolute pointer that reaches the same array through the
        /// same enclosing item have the same location.
        let array: [LogicalStep]
        /// The `repeat.key` the array is expanded with.
        let keyField: String?
        let item: ItemIdentity
    }

    let identity: Identity
    /// The position of every item step of ``Identity/array``, then of the item itself.
    let positions: [ItemPosition]

    /// This item as a step of a nested logical location.
    var step: LogicalStep { .item(identity.item, keyedBy: identity.keyField) }
}
