import Foundation
import Observation

/// Validation state of one field, keyed by its bound state pointer
/// (mirrors `FieldValidationState` in the React/RN `ValidationProvider`).
@MainActor
@Observable
public final class FieldValidation {
    /// What a field's validation state is keyed by: its bound pointer outside a repeat, its
    /// instance inside one.
    enum Key: Hashable, Sendable {
        case pointer(String)
        case instance(InstancePath)
    }

    /// The bound state pointer (for a field inside a repeat, where its item was when it was
    /// last validated or planned).
    public internal(set) var path: String
    /// The user has interacted with (focused and left) the field.
    public internal(set) var touched = false
    /// Validation has run at least once since the last reset.
    public internal(set) var validated = false
    public internal(set) var result: ValidationResult?

    init(path: String) {
        self.path = path
    }

    /// Errors to display: empty until the field has been validated.
    public var errors: [String] {
        validated ? result?.errors ?? [] : []
    }

    public var isValid: Bool { result?.valid ?? true }

    func record(_ result: ValidationResult) {
        touched = true
        validated = true
        if self.result != result { self.result = result }
    }

    func reset() {
        touched = false
        validated = false
        result = nil
    }
}

/// Per-field validation states. Each field is its own observable object, so a
/// change to one field's errors only re-renders that field.
@MainActor
public final class ValidationStore {
    private var fields: [FieldValidation.Key: FieldValidation] = [:]

    init() {}

    /// The state of the fields bound to `path` outside a repeat (created on first access).
    public func field(_ path: String) -> FieldValidation {
        state(for: .pointer(path), path: path)
    }

    /// The state of `field`: shared by every field bound to its pointer outside a repeat, its
    /// own inside one (created on first access).
    public func field(for field: FormField) -> FieldValidation {
        let state = state(for: field.validationKey, path: field.path)
        if state.path != field.path { state.path = field.path }
        return state
    }

    private func state(for key: FieldValidation.Key, path: String) -> FieldValidation {
        if let field = fields[key] { return field }
        let field = FieldValidation(path: path)
        fields[key] = field
        return field
    }

    /// Keys of the fields that carry any state (touched, validated or a result).
    var keysWithState: [FieldValidation.Key] {
        fields.compactMap { $0.value.touched || $0.value.validated || $0.value.result != nil ? $0.key : nil }
    }

    /// Clears the state of `key`; drops it altogether for a repeated field's instance.
    func reset(_ key: FieldValidation.Key) {
        guard let field = fields[key] else { return }
        field.reset()
        if case .instance = key { fields[key] = nil }
    }

    /// Drops the state of repeated fields' instances `shouldRemove` returns `true` for.
    func removeInstances(where shouldRemove: (InstancePath) -> Bool) {
        for key in Array(fields.keys) {
            guard case .instance(let path) = key, shouldRemove(path) else { continue }
            fields[key]?.reset()
            fields[key] = nil
        }
    }

    /// Clears validation for fields at or below `path` (all fields when `nil`).
    func reset(under path: String? = nil) {
        let prefix = path.map { JSONPointer.segments($0) }
        for field in fields.values {
            if let prefix, !JSONPointer.segments(field.path).starts(with: prefix) { continue }
            field.reset()
        }
    }

    /// Records kept (for tests and diagnostics).
    var count: Int { fields.count }
}
