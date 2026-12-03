import SwiftUI

/// Everything a component renderer needs to draw one element.
///
/// Props are already resolved against state (and, inside a `repeat`, the element's item).
/// Inputs read and write their value through ``binding(_:emitsChange:finishesEditing:)``, which
/// targets the `$bindState` pointer, the item field of a `$bindItem` prop, or, when the prop is
/// not bound, a value the session keeps for this element instance, so it survives the views
/// being rebuilt.
@MainActor
public struct ComponentContext {
    /// Element key in the spec.
    public let key: String
    public let element: Element
    /// Resolved props.
    public let props: Props
    public let session: FormSession
    /// Prop name → bound state pointer (`$bindState`, or `$bindItem` resolved against the item
    /// where it was when the element rendered).
    public let bindings: [String: String]

    /// Where this instance of the element renders (the keys from the root to it).
    let path: InstancePath
    /// Whether the registry rendering this element renders its children.
    let rendersChildren: Bool
    /// The repeat item the element renders in, where it was when the element rendered.
    let itemScope: RenderPlan.ItemScope?
    /// Props bound with `$bindItem` → their path in the item.
    let itemBindings: [String: String]
    /// The instance's lifetime, as of this render (``InstanceLifetime``): bindings of every kind,
    /// blur validation and events act for this instance's item only, and do nothing once the
    /// lifetime ended, never acting for a later instance at the same path.
    let lifetime: InstanceLifetime
    /// The ``JSONRenderView`` this instance shows in: the chains it starts ask for their dialogs
    /// there (``DialogOrigin``).
    let dialogRoot: PolicyRegistrationID?

    init(
        key: String, element: Element, props: Props, session: FormSession, bindings: [String: String],
        path: InstancePath? = nil, rendersChildren: Bool = true, itemScope: RenderPlan.ItemScope? = nil,
        dialogRoot: PolicyRegistrationID? = nil
    ) {
        self.key = key
        self.element = element
        self.props = props
        self.session = session
        self.bindings = bindings
        self.path = path ?? [key]
        self.rendersChildren = rendersChildren
        self.itemScope = itemScope
        itemBindings = itemScope == nil ? [:] : element.props.compactMapValues { $0["$bindItem"]?.stringValue }
        lifetime = session.lifetime(at: self.path)
        self.dialogRoot = dialogRoot
    }

    /// Runs `chain` (started by this instance's view) in a task that asks for dialogs in this view.
    func startChain(_ chain: @escaping @MainActor () async -> Void) {
        let root = dialogRoot
        Task { await DialogOrigin.$current.withValue(root) { await chain() } }
    }

    /// The element's child elements, rendered in order (a `repeat` element's once per item).
    /// Missing keys are skipped. Empty for components registered as not accepting children, and
    /// for children the session does not plan (so nothing renders that validation, `submit` and
    /// `watch` don't cover).
    public var children: ElementChildren {
        // The plan is exact per path (a node exists only where a policy reaches); this check
        // keeps a container whose type no live policy renders from listing its keys at all.
        let type = element.type
        let renders = rendersChildren && session.childPolicies.contains { $0.rendersChildren(type) }
        return ElementChildren(keys: renders ? element.children : [], parent: path)
    }

    /// The validation field this element represents, if it has `checks` and a binding. It holds
    /// this instance's lifetime, so it validates and marks nothing once the lifetime ended; inside a
    /// repeat item or a `Sheet` it is this instance's own field (``FormField``).
    public var field: FormField? {
        var field = itemScope != nil || session.isInsidePresentation(path)
            ? FormField(key: key, element: element, instance: path, itemScope: itemScope)
            : FormField(key: key, element: element)
        field?.lifetime = lifetime.id
        return field
    }

    /// Errors to show under the field (empty until validated).
    public var errors: [String] {
        guard let field else { return [] }
        return session.validation.field(for: field).errors
    }

    /// Two-way binding for a value prop.
    ///
    /// A `$bindItem` prop writes to its item wherever the item is when the binding is used, so a
    /// binding kept across a reorder still edits its own item. A binding of any kind (`$bindState`,
    /// `$bindItem` or unbound) whose instance's lifetime ended (its item removed, even if an item
    /// with the same key came back; its element removed) writes nothing, and then neither validates
    /// nor dispatches `change`; it reads its prop's resolved value (a `$bindState` one, state).
    /// - Parameters:
    ///   - emitsChange: dispatch the element's `change` event after each write.
    ///   - finishesEditing: treat each write as the end of editing (validates
    ///     `validateOn: "blur"` fields); use for controls without a focus state.
    public func binding(_ prop: String, emitsChange: Bool = true, finishesEditing: Bool = false) -> Binding<JSONValue?> {
        binding(prop, emitsChange: emitsChange, finishesEditing: finishesEditing, animates: true)
    }

    /// ``binding(_:emitsChange:finishesEditing:)`` that can opt out of animation.
    ///
    /// - Parameter animates: `false` for continuous input (typing, dragging): the write, the
    ///   validation it runs and the `change` action and watchers it starts don't animate inside an
    ///   element with `animation`, so the screen follows the input without lag.
    public func binding(
        _ prop: String, emitsChange: Bool = true, finishesEditing: Bool = false, animates: Bool
    ) -> Binding<JSONValue?> {
        let renderedPointer = bindings[prop]
        let session = session
        let props = props
        let path = path
        let itemPath = itemBindings[prop]
        let lifetime = lifetime
        /// Where the bound value is now: `nil` when unbound or when its instance ended.
        let pointer: () -> String? = {
            guard let itemPath else { return renderedPointer }
            guard lifetime.isLive, case .some(let scope?) = session.itemScope(at: path) else { return nil }
            return itemPath.isEmpty ? scope.basePath : RepeatConfig.join(scope.basePath, itemPath)
        }
        // Unbound: this instance's own values, for its lifetime.
        let local = renderedPointer == nil ? lifetime : nil
        return Binding(
            get: {
                if let local { return local.value(prop) ?? props[prop] }
                return pointer().map { session.store.value(at: $0) } ?? props[prop]
            },
            set: { newValue in
                let write = {
                    guard lifetime.isLive else { return }
                    if let local {
                        guard local.set(newValue ?? .null, for: prop) else { return }
                        session.localValueDidChange(prop)
                    } else if let pointer = pointer() {
                        session.write(as: lifetime) { session.store.set(newValue, at: pointer) }
                    } else {
                        return
                    }
                    if finishesEditing { didFinishEditing() }
                    if emitsChange { emit("change") }
                }
                // The `change` chain and the watchers start inside, so they inherit the policy.
                if animates { write() } else { session.store.withoutAnimation(write) }
            }
        )
    }

    /// Dispatches the element's bindings for `event` (e.g. `"press"`, `"submit"`). Inside a
    /// `repeat`, `$item` and `$index` params resolve at each binding, after its confirmation,
    /// against where this instance's item is then; nothing is dispatched once the instance's
    /// lifetime ended, inside a repeat or not.

    public func emit(_ event: String, datum: JSONValue? = nil) {
        guard element.on[event] != nil else { return }
        let session = session
        let key = key
        let lifetime = lifetime
        startChain { await session.emit(event, from: key, origin: lifetime, datum: datum) }
    }

    /// Call when editing ends (focus leaves the field). Ignored once the instance ended.
    public func didFinishEditing() {
        guard lifetime.isLive, let field else { return }
        session.fieldDidBlur(field)
    }

    /// The repeat scope of the element, with its item read from state (observed).
    var repeatScope: RepeatScope? {
        itemScope?.repeatScope(in: session.store)
    }
}
