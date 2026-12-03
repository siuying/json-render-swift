import Foundation
import Observation
import SwiftUI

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
        /// The commit that made the change.
        var commit = Commit(serial: 0, depth: 0)
    }

    /// Identifies one commit of a store: a serial number that grows with every commit, and how
    /// many commits were still notifying when it was made (an observer writing state during a
    /// notification makes a commit one level deeper). So a caller can tell the commits it made
    /// itself from those its writes caused observers to make.
    struct Commit: Hashable, Sendable {
        let serial: UInt64
        let depth: Int
    }

    @ObservationIgnored private var storage: JSONValue
    @ObservationIgnored private var slots: [String: Slot] = [:]
    /// The observed pointers, to find the slots a write can change (``PointerIndex``).
    @ObservationIgnored private var slotIndex = PointerIndex<String>()
    #if DEBUG
    /// Observed slots re-read after writes (instrumentation for the scaling tests).
    @ObservationIgnored var slotsRefreshed = 0
    #endif
    /// Host observers, in registration order.
    @ObservationIgnored private var observers: [(id: UUID, observer: @MainActor (Change) -> Void)] = []
    /// Runs for every commit before any observer: the session's own reconciliation (identity,
    /// plan, validation, watchers), so observers always see a session that is current.
    @ObservationIgnored var sessionHook: (@MainActor (Change) -> Void)?
    /// The serial of the last commit (``Commit``).
    @ObservationIgnored private(set) var lastSerial: UInt64 = 0
    /// How many commits are notifying now.
    @ObservationIgnored private(set) var commitDepth = 0
    /// `false` inside ``withoutAnimation(_:)``. Task-local, so the chains a write starts there
    /// (watchers, an input's `change` action) inherit it and their writes don't animate either.
    @TaskLocal nonisolated static var animatesWrites = true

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
    ///
    /// Observers run synchronously after every change, in the order they were registered, and
    /// after the ``FormSession`` owning the store has reconciled with the change (item identity,
    /// the render plan, validation), so a binding or handle used from an observer acts on the
    /// items where they are now. A write from an observer is a change of its own, notified (to the
    /// session first) before the observers after it see the first one.
    @discardableResult
    public func addObserver(_ observer: @escaping @MainActor (Change) -> Void) -> UUID {
        let id = UUID()
        observers.append((id, observer))
        return id
    }

    public func removeObserver(_ id: UUID) {
        observers.removeAll { $0.id == id }
    }

    // MARK: Private

    /// Runs `body` with its commits unmarked, so they don't animate (seeding state from the spec,
    /// continuous input such as typing), and so do the action and watcher chains it starts.
    func withoutAnimation<T>(_ body: () throws -> T) rethrows -> T {
        try Self.$animatesWrites.withValue(false) { try body() }
    }

    /// A commit, its session reconciliation and its observers run in a transaction marked as a
    /// state change (``Transaction/jsonRenderStateChange``), so elements with an `animation`
    /// animate what it changes. An enclosing transaction (the host's `withAnimation`) is kept.
    private func commit(_ next: JSONValue, changed pointers: [String], refreshing refreshed: [String]) {
        if !Self.animatesWrites {
            // Cleared, not just left unset: the write may run inside a marked transaction (an
            // observer of another commit).
            withTransaction(\.jsonRenderStateChange, false) {
                withTransaction(\.jsonRenderContinuousInput, true) {
                    apply(next, changed: pointers, refreshing: refreshed)
                }
            }
        } else {
            withTransaction(\.jsonRenderStateChange, true) {
                apply(next, changed: pointers, refreshing: refreshed)
            }
        }
    }

    private func apply(_ next: JSONValue, changed pointers: [String], refreshing refreshed: [String]) {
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
        lastSerial &+= 1
        let change = Change(pointers: pointers, oldState: old, newState: next, commit: Commit(serial: lastSerial, depth: commitDepth))
        commitDepth += 1
        defer { commitDepth -= 1 }
        sessionHook?(change)
        for entry in observers { entry.observer(change) }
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
