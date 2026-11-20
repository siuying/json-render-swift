import Foundation

/// The issued fields of one plan, by the pointer they bind, for finding the fields a write can
/// affect without walking them all (``FormSession/validateAfterChange(_:)``).
struct FieldIndex {
    /// One field: an element outside a repeat (all its planned instances), or one instance inside
    /// one.
    struct Entry {
        /// The field without a lifetime (attached when it is used).
        let field: FormField
        /// Its planned instances, in render order (one inside a repeat).
        let instances: [Int]
    }

    let revision: Int
    /// In render order (by first instance).
    private(set) var entries: [Entry] = []
    /// Entries by bound pointer (``PointerIndex``).
    private(set) var byPath = PointerIndex<Int>()
    /// Entries outside a repeat, by the pointer their validation state is keyed by.
    private(set) var byPointer: [String: [Int]] = [:]
    /// The entry of each field instance inside a repeat.
    private(set) var byInstance: [Int: Int] = [:]

    init(plan: RenderPlan, spec: Spec, revision: Int) {
        self.revision = revision
        var plain: [String: Int] = [:]
        var instances: [[Int]] = []
        for instance in plan.fieldInstances {
            let planned = plan.instances[instance]
            guard let element = spec.elements[planned.key] else { continue }
            if let itemScope = planned.scope {
                guard let field = FormField(key: planned.key, element: element, instance: plan.path(to: instance), itemScope: itemScope)
                else { continue }
                byInstance[instance] = entries.count
                entries.append(Entry(field: field, instances: []))
                instances.append([instance])
            } else if let entry = plain[planned.key] {
                instances[entry].append(instance)
            } else if let field = FormField(key: planned.key, element: element) {
                plain[planned.key] = entries.count
                byPointer[field.path, default: []].append(entries.count)
                entries.append(Entry(field: field, instances: []))
                instances.append([instance])
            }
        }
        for (offset, entry) in entries.enumerated() {
            entries[offset] = Entry(field: entry.field, instances: instances[offset])
            byPath.insert(offset, at: entry.field.path)
        }
    }
}

/// A state reader that records the pointers read through it.
private final class ReadRecorder {
    var pointers: [String] = []
}

private struct RecordingState: StateReading {
    let state: JSONValue
    let recorder: ReadRecorder

    func value(at pointer: String) -> JSONValue? {
        recorder.pointers.append(pointer)
        return state.value(at: pointer)
    }
}

extension FormSession {
    // MARK: Validation after a state change

    /// The current plan's ``FieldIndex``.
    var fieldIndex: FieldIndex? {
        guard let spec else { return nil }
        let plan = renderPlan
        if let cached = fieldIndexCache, cached.revision == planRevision { return cached }
        let index = FieldIndex(plan: plan, spec: spec, revision: planRevision)
        fieldIndexCache = index
        return index
    }

    /// Runs `field`'s validation, recording the state pointers it read (its value, check args,
    /// `enabled`, its item) as what its result depends on.
    func runValidation(_ field: FormField) -> ValidationResult {
        let recorder = ReadRecorder()
        let state = RecordingState(state: store.peek(at: "") ?? .object([:]), recorder: recorder)
        let result = Validation.run(
            field.config,
            value: state.value(at: field.path),
            state: state,
            customFunctions: validators,
            valuePointer: field.path,
            scope: field.itemScope?.repeatScope(in: state)
        )
        recordDependencies(of: field.validationKey, recorder.pointers)
        return result
    }

    private func recordDependencies(of key: FieldValidation.Key, _ pointers: [String]) {
        for node in validationDependencyNodes[key] ?? [] { validationDependencies.remove(key, from: node) }
        validationDependencyNodes[key] = Set(pointers).map { validationDependencies.insert(key, at: $0) }
    }

    /// Forgets what the validation of records other than `kept` depended on.
    func pruneValidationDependencies(keeping kept: Set<FieldValidation.Key>) {
        for (key, nodes) in validationDependencyNodes where !kept.contains(key) {
            for node in nodes { validationDependencies.remove(key, from: node) }
            validationDependencyNodes[key] = nil
            hiddenStaleFields.remove(key)
        }
    }

    /// Re-validates, after `change`, the visible fields whose result it can change, as if every
    /// visible field were looked at: each validated field whose recorded dependencies a write can
    /// affect (so a field whose checks read another pointer re-validates when that pointer
    /// changes), and each `validateOn: change` field whose value changed. A validated field that
    /// is hidden when its dependencies change is validated once it shows again. After the
    /// ``validators`` changed, every validated field is looked at once.
    ///
    /// The cost follows the fields bound to, or depending on, the written pointers (``PointerIndex``),
    /// not the number of fields.
    func validateAfterChange(_ change: StateStore.Change) {
        guard let index = fieldIndex, var mounts = mountResolver() else { return }
        var candidates: Set<Int> = []
        if validatorsChanged {
            validatorsChanged = false
            candidates = Set(index.entries.indices)
        } else {
            candidates = index.byPath.related(to: change.pointers)
            for key in validationDependencies.related(to: change.pointers).union(hiddenStaleFields) {
                candidates.formUnion(entries(for: key, in: index))
            }
        }
        #if DEBUG
        fieldsConsidered += candidates.count
        #endif
        for entry in candidates.sorted() {
            let entry = index.entries[entry]
            var field = entry.field
            guard let instance = entry.instances.first(where: { mounts.isMounted($0) }) else {
                if let key = key(of: entry), validation.isValidated(key) { hiddenStaleFields.insert(key) }
                continue
            }
            field.lifetime = lifetime(at: mounts.plan.path(to: instance)).id
            hiddenStaleFields.remove(field.validationKey)
            let valueChanged = change.oldState.value(at: field.path) != change.newState.value(at: field.path)
            if validation.field(for: field).validated || (field.validateOn == .change && valueChanged) {
                validate(field)
            }
        }
        #if DEBUG
        fieldMountChecks += mounts.evaluated
        #endif
    }

    /// The validation key of an entry as it is issued now (inside a repeat, its instance's
    /// lifetime, when one is live).
    private func key(of entry: FieldIndex.Entry) -> FieldValidation.Key? {
        guard entry.field.isRepeated else { return entry.field.validationKey }
        guard let instance = entry.field.instance, let lifetime = localValues.existing(at: instance) else { return nil }
        return .lifetime(lifetime.id)
    }

    /// The entries whose validation state is keyed by `key`.
    private func entries(for key: FieldValidation.Key, in index: FieldIndex) -> [Int] {
        switch key {
        case .pointer(let path):
            return index.byPointer[path] ?? []
        case .lifetime(let id):
            guard let lifetime = localValues.live(id), let instance = renderPlan.instance(at: lifetime.path) else { return [] }
            return index.byInstance[instance].map { [$0] } ?? []
        case .instance(let path):
            guard let instance = renderPlan.instance(at: path) else { return [] }
            return index.byInstance[instance].map { [$0] } ?? []
        }
    }
}
