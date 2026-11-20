import Foundation
import Observation

/// Anything expressions, visibility conditions and validation args can read state from.
public protocol StateReading {
    /// Value at a JSON Pointer, or `nil` when absent (`undefined`).
    func value(at pointer: String) -> JSONValue?
}

extension JSONValue: StateReading {}

/// Observable JSON state model addressed by JSON Pointers.
///
/// Observation is fine-grained: views that read ``value(at:)`` are only
/// invalidated when that pointer (or one of its ancestors/descendants) changes,
/// so typing in one field does not re-render unrelated fields. Reading
/// ``state`` observes the whole document.
@MainActor
@Observable
public final class StateStore {
    /// A single state change: the pointers written and the full document before/after.
    /// Compare `oldState`/`newState` to find affected locations (pointers may be aliases
    /// such as `/items/-`).
    public struct Change: Sendable {
        public let pointers: [String]
        public let oldState: JSONValue
        public let newState: JSONValue
    }

    @ObservationIgnored private var storage: JSONValue
    @ObservationIgnored private var slots: [String: Slot] = [:]
    /// The observed pointers, to find the slots a write can change (``PointerIndex``).
    @ObservationIgnored private var slotIndex = PointerIndex<String>()
    #if DEBUG
    /// Observed slots re-read after writes (instrumentation for the scaling tests).
    @ObservationIgnored var slotsRefreshed = 0
    #endif
    @ObservationIgnored private var observers: [UUID: @MainActor (Change) -> Void] = [:]

    public init(initialState: JSONValue = .object([:])) {
        storage = initialState.objectValue != nil ? initialState : .object([:])
    }

    /// The whole state document. Reading it observes every change.
    public var state: JSONValue {
        access(keyPath: \.state)
        return storage
    }

    /// Reads a value and observes only that pointer.
    public func value(at pointer: String) -> JSONValue? {
        slot(for: pointer).value
    }

    /// Reads a value without registering an observation dependency.
    public func peek(at pointer: String) -> JSONValue? {
        storage.value(at: pointer)
    }

    /// Writes `value` at `pointer` (`nil` removes it). No-op when the value is unchanged.
    public func set(_ value: JSONValue?, at pointer: String) {
        update([(pointer, value)])
    }

    /// Applies several writes with a single change notification. A write that changes nothing, or
    /// that is refused (at the root, or more than 10,000 items past an array's end), is left out;
    /// when every write is, nothing is notified.
    public func update(_ writes: [(pointer: String, value: JSONValue?)]) {
        var next = storage
        var changed: [String] = []
        var refreshed: [String] = []
        for write in writes where next.value(at: write.pointer) != write.value {
            // Refused, or no change after all (`nil` written over an array's `null`). Parts the
            // write didn't touch share storage, so the comparison is quick.
            guard let updated = JSONPointer.updating(write.value, at: write.pointer, in: next), updated != next else { continue }
            refreshed += Self.grownArrays(by: write.pointer, from: next, to: updated)
            next = updated
            changed.append(write.pointer)
        }
        guard !changed.isEmpty else { return }
        commit(next, changed: changed, refreshing: changed + refreshed)
    }

    /// The arrays a write at `pointer` grew (padding with `null`s, appending, or creating them on
    /// the way): every slot inside them may have changed, not only the written one.
    private static func grownArrays(by pointer: String, from old: JSONValue, to new: JSONValue) -> [String] {
        let tokens = JSONPointer.segments(pointer)
        var grown: [String] = []
        for depth in 0..<tokens.count {
            let prefix = JSONPointer.pointer(Array(tokens[..<depth]))
            guard let items = new.value(at: prefix)?.arrayValue else { continue }
            if old.value(at: prefix)?.arrayValue?.count != items.count { grown.append(prefix) }
        }
        return grown
    }

    /// Replaces the whole document (e.g. when a new spec is loaded).
    public func replace(with state: JSONValue) {
        let next = state.objectValue != nil ? state : .object([:])
        guard next != storage else { return }
        commit(next, changed: [""], refreshing: [""])
    }

    /// Registers a change observer; returns a token for ``removeObserver(_:)``.
    @discardableResult
    public func addObserver(_ observer: @escaping @MainActor (Change) -> Void) -> UUID {
        let id = UUID()
        observers[id] = observer
        return id
    }

    public func removeObserver(_ id: UUID) {
        observers[id] = nil
    }

    // MARK: Private

    private func commit(_ next: JSONValue, changed pointers: [String], refreshing refreshed: [String]) {
        let old = storage
        withMutation(keyPath: \.state) { storage = next }
        // Re-read the observed pointers the writes can affect: at, above or below a written
        // location or an array a write grew, comparing tokens as the indices they read
        // (``PointerIndex``), so `/items/-` (append) and `/items/00` (alias of `/items/0`) reach
        // `/items/0`. Unchanged slots are not invalidated.
        for pointer in slotIndex.related(to: refreshed) {
            guard let slot = slots[pointer] else { continue }
            #if DEBUG
            slotsRefreshed += 1
            #endif
            let value = next.value(at: pointer)
            if slot.value != value { slot.value = value }
        }
        let change = Change(pointers: pointers, oldState: old, newState: next)
        for observer in observers.values { observer(change) }
    }

    private func slot(for pointer: String) -> Slot {
        if let slot = slots[pointer] { return slot }
        let slot = Slot(value: storage.value(at: pointer))
        slots[pointer] = slot
        slotIndex.insert(pointer, at: pointer)
        return slot
    }

    @Observable
    final class Slot {
        var value: JSONValue?
        init(value: JSONValue?) { self.value = value }
    }
}

extension StateStore: @MainActor StateReading {}
