import SwiftUI

/// Everything a component renderer needs to draw one element.
///
/// Props are already resolved against state. Inputs read and write their value through
/// ``binding(_:emitsChange:finishesEditing:)``, which targets the `$bindState` pointer
/// (or, when the prop is not bound, a value the session keeps for this element instance, so it
/// survives the views being rebuilt).
@MainActor
public struct ComponentContext {
    /// Element key in the spec.
    public let key: String
    public let element: Element
    /// Resolved props.
    public let props: Props
    public let session: FormSession
    /// Prop name → bound state pointer (`$bindState`).
    public let bindings: [String: String]

    /// Where this instance of the element renders (the keys from the root to it).
    let path: InstancePath
    /// Whether the registry rendering this element renders its children.
    let rendersChildren: Bool

    init(
        key: String, element: Element, props: Props, session: FormSession, bindings: [String: String],
        path: InstancePath? = nil, rendersChildren: Bool = true
    ) {
        self.key = key
        self.element = element
        self.props = props
        self.session = session
        self.bindings = bindings
        self.path = path ?? [key]
        self.rendersChildren = rendersChildren
    }

    /// The element's child elements, rendered in order. Missing keys are skipped. Empty for
    /// components registered as not accepting children, and for children the session does not
    /// plan (so nothing renders that validation, `submit` and `watch` don't cover).
    public var children: ElementChildren {
        let renders = rendersChildren && session.childPolicy.rendersChildren(element.type)
        return ElementChildren(keys: renders ? element.children : [], parent: path)
    }

    /// The validation field this element represents, if it has `checks` and a binding.
    public var field: FormField? {
        FormField(key: key, element: element)
    }

    /// Errors to show under the field (empty until validated).
    public var errors: [String] {
        guard let field else { return [] }
        return session.validation.field(field.path).errors
    }

    /// Two-way binding for a value prop.
    /// - Parameters:
    ///   - emitsChange: dispatch the element's `change` event after each write.
    ///   - finishesEditing: treat each write as the end of editing (validates
    ///     `validateOn: "blur"` fields); use for controls without a focus state.
    public func binding(_ prop: String, emitsChange: Bool = true, finishesEditing: Bool = false) -> Binding<JSONValue?> {
        let pointer = bindings[prop]
        let session = session
        let props = props
        // Unbound: this instance's storage, for its lifetime (detached once it is evicted).
        let local = pointer == nil ? session.localValues.storage(at: path) : nil
        return Binding(
            get: {
                if let pointer { return session.store.value(at: pointer) }
                return local?.value(prop) ?? props[prop]
            },
            set: { newValue in
                if let pointer {
                    session.store.set(newValue, at: pointer)
                } else {
                    local?.set(newValue ?? .null, for: prop)
                }
                if finishesEditing { didFinishEditing() }
                if emitsChange { emit("change") }
            }
        )
    }

    /// Dispatches the element's bindings for `event` (e.g. `"press"`, `"submit"`).
    public func emit(_ event: String, datum: JSONValue? = nil) {
        guard element.on[event] != nil else { return }
        let session = session
        let key = key
        Task { await session.emit(event, from: key, datum: datum) }
    }

    /// Call when editing ends (focus leaves the field).
    public func didFinishEditing() {
        if let field { session.fieldDidBlur(field) }
    }
}
