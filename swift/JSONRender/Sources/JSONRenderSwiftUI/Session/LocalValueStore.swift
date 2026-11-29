import Observation

/// The lifetime of one planned element instance, and the token everything that acts for the
/// instance later holds.
///
/// A lifetime is the instance *for one item*: it starts when a view (or the session) first asks for
/// a planned ``InstancePath`` and records which logical repeat items the instance renders in
/// (``ItemAnchor``: each item's array by its logical location, the array's key field and the
/// item's identity). It ends, for good, as soon as the session can no longer tie the instance to
/// those items with certainty:
/// - its path leaves the plan (item removed, element removed or cut off, a new root);
/// - a re-plan gives the path another lineage: the repeat re-pointed at another array or key
///   field, an enclosing item that is another item now;
/// - an item on its path that is or ever was ambiguous during the lifetime (identified by position,
///   by a key another planned item shares, or in an array the plan only partly looked at) may have
///   moved: its array lost items, or an item at or before it changed other than by a write inside
///   it (``ItemPosition``). An item that turns ambiguous in a change that may have moved it ends
///   too: the occurrence it is identified by may now be another item's.
///
/// A path whose lifetime ended gets a new lifetime with a new ``id`` (ids are never reused).
/// Unbound input values live in the lifetime; bindings of every kind, events, blur validation,
/// validation records, action chains, watcher and container chains act through it and stop once it
/// ended, so a retained handle, a late callback or a running chain never acts on another item.
@MainActor
@Observable
final class InstanceLifetime {
    private static var nextID: UInt64 = 0
    /// The id of the last lifetime made: every lifetime made later has a greater id.
    static var lastID: UInt64 { nextID }

    /// Unique per lifetime: never reused, so a retained token can't match a later lifetime.
    @ObservationIgnored let id: UInt64
    @ObservationIgnored let path: InstancePath
    /// The logical items the instance renders in, outermost first.
    @ObservationIgnored let identity: [ItemAnchor.Identity]
    /// Where each item on the instance's logical path is (``ItemAnchor/positions``, flattened).
    @ObservationIgnored private(set) var positions: [ItemPosition]
    /// Per position: whether that item was ever ambiguous during this lifetime.
    @ObservationIgnored private(set) var wasAmbiguous: [Bool]
    /// Values of the instance's unbound input props. Observed separately, so typing in one unbound
    /// field does not re-render the others.
    private(set) var props: [String: JSONValue] = [:]
    /// `false` once the lifetime ended: reads find nothing and writes are dropped. Observed by the
    /// views that render the instance, so they pick up a new lifetime.
    private(set) var isLive = true
    /// Inside a repeat, where the instance's item was and its value just before the lifetime
    /// ended; `nil` while live and outside a repeat.
    @ObservationIgnored private(set) var lastScope: RepeatScope?
    /// The state commit whose reconciliation ended the lifetime; `nil` while live, or when
    /// something other than a state change ended it (a spec update, a re-plan for the limits).
    @ObservationIgnored private(set) var endedBy: StateStore.Commit?

    init(path: InstancePath, lineage: [ItemAnchor] = []) {
        Self.nextID &+= 1
        id = Self.nextID
        self.path = path
        identity = lineage.map(\.identity)
        positions = lineage.flatMap(\.positions)
        wasAmbiguous = positions.map(\.isAmbiguous)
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

    /// Writes an unbound value; returns `false` (writing nothing) once the lifetime ended.
    @discardableResult
    func set(_ value: JSONValue, for prop: String) -> Bool {
        guard isLive else { return false }
        props[prop] = value
        return true
    }

    /// Whether the instance, as a new plan has it (`lineage`), still renders this lifetime's items:
    /// the same logical items; every item that is or ever was ambiguous at the same index; and none
    /// that just turned ambiguous in an array `moved` (first possibly moved index, by array) at or
    /// before it. Records the new positions when it does.
    fileprivate func adopt(_ lineage: [ItemAnchor], moved: [String: Int]) -> Bool {
        guard lineage.count == identity.count, zip(lineage, identity).allSatisfy({ $0.identity == $1 }) else { return false }
        let next = lineage.flatMap(\.positions)
        guard next.count == positions.count else { return false }
        var ambiguous = wasAmbiguous
        for index in next.indices {
            let old = positions[index]
            if next[index].isAmbiguous, !ambiguous[index], let first = moved[old.array], first <= old.index { return false }
            ambiguous[index] = ambiguous[index] || next[index].isAmbiguous
            if ambiguous[index], next[index].index != old.index { return false }
        }
        positions = next
        wasAmbiguous = ambiguous
        return true
    }

    /// The positions of items that are or were ambiguous: a move there ends the lifetime.
    fileprivate var sensitivePositions: some Sequence<ItemPosition> {
        zip(positions, wasAmbiguous).lazy.filter(\.1).map(\.0)
    }

    /// Ends the lifetime; views still showing it re-render and pick up a new one.
    fileprivate func end(lastScope: RepeatScope?, by commit: StateStore.Commit?) {
        self.lastScope = lastScope
        endedBy = commit
        isLive = false
        props = [:]
    }
}

/// The live lifetimes of planned instances, by ``InstancePath`` and by ``InstanceLifetime/id``,
/// with their unbound input values (props without `$bindState`).
///
/// Keeping values out of the views means a rebuilt view finds its value again: when a style
/// modifier is added or removed, when a subtree moves, or when a container recreates the rows
/// it shows. The session ends lifetimes as described in ``InstanceLifetime``. Hidden elements keep
/// theirs, as their bound values in state are kept.
@MainActor
final class LocalValueStore {
    private var instances: [InstancePath: InstanceLifetime] = [:]
    private var byID: [UInt64: InstanceLifetime] = [:]
    /// An array an item on a live lifetime's logical path is in.
    struct WatchedArray {
        /// The highest index of such an item: a change that rewrites the array is checked item by
        /// item up to it (``itemsMoved(_:lastScope:)``).
        var last: Int
        /// The items the array is inside of, outermost first (``ItemPosition``), so a change that
        /// moves a keyed one can find the array where its item is now.
        let enclosing: [ItemPosition]
    }

    /// The arrays on live lifetimes' logical paths, by canonical pointer.
    private(set) var watchedArrays: [String: WatchedArray] = [:]
    /// ``watchedArrays``' pointers, to find the ones a write can affect (``PointerIndex``).
    private(set) var watchedIndex = PointerIndex<String>()
    /// Arrays whose items may have moved since the last revalidation, with the first index that
    /// may have.
    private var moved: [String: Int] = [:]
    /// The state commit the session is reconciling with: lifetimes ended meanwhile record it
    /// (``InstanceLifetime/endedBy``).
    var endingCommit: StateStore.Commit?
    #if DEBUG
    /// Lifetimes and array items that revalidation and change checks looked at (instrumentation for
    /// the scaling tests).
    var lifetimeChecks = 0
    /// Watched arrays a state change compared with its writes (instrumentation for the scaling
    /// tests).
    var arraysConsidered = 0
    #endif

    /// The live lifetime at `path`, if one started.
    func existing(at path: InstancePath) -> InstanceLifetime? {
        instances[path]
    }

    /// The live lifetime at `path`, starting one for an instance rendering in `lineage` when none is
    /// live. Reading through it observes the instance's values from the first read, so its first
    /// write re-renders.
    func lifetime(at path: InstancePath, lineage: @autoclosure () -> [ItemAnchor]) -> InstanceLifetime {
        if let lifetime = instances[path] { return lifetime }
        let lifetime = InstanceLifetime(path: path, lineage: lineage())
        instances[path] = lifetime
        byID[lifetime.id] = lifetime
        watch(lifetime)
        return lifetime
    }

    /// The lifetime with token `id`, while it lives.
    func live(_ id: UInt64) -> InstanceLifetime? {
        byID[id]
    }

    /// The value written to `prop` of the live instance at `path`, if any.
    func value(_ prop: String, at path: InstancePath) -> JSONValue? {
        instances[path]?.value(prop)
    }

    /// Ends the lifetimes `shouldEnd` returns `true` for, recording where each one's item last was
    /// (`lastScope`); returns their ids.
    @discardableResult
    func end(where shouldEnd: (InstanceLifetime) -> Bool, lastScope: (InstancePath) -> RepeatScope? = { _ in nil }) -> [UInt64] {
        var ended: [UInt64] = []
        for (path, lifetime) in instances {
            #if DEBUG
            lifetimeChecks += 1
            #endif
            guard shouldEnd(lifetime) else { continue }
            lifetime.end(lastScope: lastScope(path), by: endingCommit)
            instances[path] = nil
            byID[lifetime.id] = nil
            ended.append(lifetime.id)
        }
        if !ended.isEmpty { indexWatchedArrays() }
        return ended
    }

    /// Ends every lifetime whose instance `lineage` no longer has (`nil`: not planned) or renders
    /// other items in, and records the new positions of the others; returns the ended ids.
    func revalidate(lineage: (InstancePath) -> [ItemAnchor]?, lastScope: (InstancePath) -> RepeatScope?) -> [UInt64] {
        let moved = moved
        self.moved = [:]
        let ended = end(where: { lifetime in
            guard let lineage = lineage(lifetime.path) else { return true }
            return !lifetime.adopt(lineage, moved: moved)
        }, lastScope: lastScope)
        indexWatchedArrays()
        return ended
    }

    /// A state change may have moved the items of `moved` (array → first index that may have
    /// moved): ends the lifetimes with an item that is or was ambiguous there, and remembers the
    /// move for the next revalidation. Returns the ended ids.
    func itemsMoved(_ moved: [String: Int], lastScope: (InstancePath) -> RepeatScope?) -> [UInt64] {
        self.moved.merge(moved, uniquingKeysWith: min)
        return end(where: { lifetime in
            lifetime.sensitivePositions.contains { position in moved[position.array].map { $0 <= position.index } ?? false }
        }, lastScope: lastScope)
    }

    /// A write replaced the items at `slots` (array → indices): ends the lifetimes with an item
    /// there. Returns the ended ids.
    func itemsReplaced(_ slots: [String: Set<Int>], lastScope: (InstancePath) -> RepeatScope?) -> [UInt64] {
        end(where: { lifetime in
            lifetime.positions.contains { slots[$0.array]?.contains($0.index) == true }
        }, lastScope: lastScope)
    }

    /// The arrays at `pointers` were replaced wholesale: ends the lifetimes with an item in one of
    /// them (or in an array inside one). Returns the ended ids.
    func itemsUnder(_ pointers: [String], lastScope: (InstancePath) -> RepeatScope?) -> [UInt64] {
        let pointers = Set(pointers)
        // Each position's array and the arrays and objects it is inside of (its pointer's
        // prefixes), so the cost doesn't grow with the number of pointers.
        let isUnder = { (array: String) -> Bool in
            if pointers.contains(array) { return true }
            var prefix = array[...]
            while let slash = prefix.lastIndex(of: "/") {
                prefix = prefix[..<slash]
                if pointers.contains(String(prefix)) { return true }
            }
            return false
        }
        return end(where: { lifetime in
            lifetime.positions.contains { isUnder($0.array) }
        }, lastScope: lastScope)
    }

    private func indexWatchedArrays() {
        watchedArrays = [:]
        watchedIndex = PointerIndex()
        for lifetime in instances.values { watch(lifetime) }
    }

    private func watch(_ lifetime: InstanceLifetime) {
        for (offset, position) in lifetime.positions.enumerated() {
            if let known = watchedArrays[position.array] {
                if position.index > known.last { watchedArrays[position.array]?.last = position.index }
            } else {
                watchedArrays[position.array] = WatchedArray(last: position.index, enclosing: Array(lifetime.positions[..<offset]))
                watchedIndex.insert(position.array, at: position.array)
            }
        }
    }

    /// Live lifetimes (for tests and diagnostics).
    var count: Int { instances.count }

    /// The live lifetimes (for tests and diagnostics).
    var all: [InstanceLifetime] { Array(instances.values) }
}
