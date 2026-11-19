import SwiftUI

/// Renders one planned element instance: evaluates visibility, resolves props (inside a
/// `repeat`, against its item) and hands a ``ComponentContext`` to the registered component,
/// then applies the screen style modifiers when the registry asks for them. Renders nothing for
/// missing keys (partially streamed specs), hidden elements, items filtered out by their
/// `repeat` element's `visible`, and reference cycles.
///
/// Its inputs are plain values, compared on each update of its container, so a container whose
/// item list changed re-renders only the rows whose inputs changed.
struct ElementView: View, Equatable {
    let key: String
    /// The path of the parent instance (empty for the root).
    let parent: InstancePath
    /// On the children of a `repeat` element: the item they render.
    var item: ItemIdentity?
    /// The repeat item the element resolves in, where it was at the last re-plan.
    var scope: RenderPlan.ItemScope?
    /// The item filter of the `repeat` parent.
    var itemFilter: JSONValue?

    @Environment(FormSession.self) private var session
    @Environment(\.jsonRenderRegistry) private var registry

    init(key: String, parent: InstancePath) {
        self.key = key
        self.parent = parent
    }

    init(child: PlannedChild, parent: InstancePath) {
        key = child.key
        self.parent = parent
        item = child.item
        scope = child.scope
        itemFilter = child.itemFilter
    }

    nonisolated static func == (lhs: ElementView, rhs: ElementView) -> Bool {
        lhs.key == rhs.key && lhs.parent == rhs.parent && lhs.item == rhs.item && lhs.scope == rhs.scope
            && lhs.itemFilter == rhs.itemFilter
    }

    var body: some View {
        // Inside a repeat, where the item is now: a row whose item moved or left resolves
        // against the current plan, never a stale position (a removed row can still be
        // evaluated once before its container drops it; it renders nothing then).
        let currentScope = scope == nil ? .some(nil) : session.itemScope(at: parent.appending(key, item: item))
        // The item is read through the store, so only this item's changes re-render the row.
        let repeatScope = currentScope??.repeatScope(in: session.store)
        if case .some(let itemScope) = currentScope,
           !parent.contains(key: key),
           let element = session.spec?.elements[key],
           Visibility.evaluate(ElementVisibility.condition(of: element, inRepeat: itemScope != nil), state: session.store, scope: repeatScope),
           itemFilter.map({ Visibility.evaluate($0, state: session.store, scope: repeatScope) }) ?? true
        {
            let context = ComponentContext(
                key: key,
                element: element,
                props: Props(Expressions.resolveProps(element.props, state: session.store, scope: repeatScope)),
                session: session,
                bindings: Expressions.bindings(in: element.props, scope: repeatScope),
                path: parent.appending(key, item: item),
                rendersChildren: registry.rendersChildren(of: element.type),
                itemScope: itemScope
            )
            if let render = registry.renderer(for: element.type) {
                // Whether modifiers apply depends only on the registry and the type, never on
                // the props, so adding or removing a modifier keeps the subtree's identity.
                if registry.appliesStyleModifiers && !registry.selfStyledTypes.contains(element.type) {
                    render(context).modifier(context.styleModifier())
                } else {
                    render(context)
                }
            } else {
                UnknownComponentView(type: element.type)
            }
        }
    }
}

/// An element's children, in order: the child instances the session's ``RenderPlan`` lists for
/// it (for a `repeat` element, its children once per item, identified by the item). Missing,
/// repeated and cyclic keys render nothing. Children past the session's ``RenderLimits`` render
/// as one placeholder; the plan never looks past them, so a huge `children` list or state array
/// costs no more than the limits allow.
///
/// It observes only this container's planned children: inserting, removing or moving an item
/// re-renders this container (and the rows whose inputs changed), while editing an item's data
/// re-renders only that item's rows.
public struct ElementChildren: View {
    let keys: [String]
    /// The path of the element whose children these are.
    let parent: InstancePath

    @Environment(FormSession.self) private var session

    /// Whether the element lists no children (hidden, missing or not-yet-streamed children
    /// and empty repeated arrays are not accounted for).
    public var isEmpty: Bool { keys.isEmpty }

    public var body: some View {
        if !keys.isEmpty {
            if let node = session.planNode(at: parent) {
                ForEach(node.children) { child in
                    ElementView(child: child, parent: parent)
                }
                if node.isCut {
                    RenderLimitPlaceholder()
                }
            } else {
                // Not planned yet: re-render once a re-plan might list it.
                let _ = session.planRevision
            }
        }
    }
}

/// Placeholder for component types missing from the registry (DEBUG builds only).
struct UnknownComponentView: View {
    let type: String

    var body: some View {
        #if DEBUG
        Label("Unknown component “\(type)”", systemImage: "questionmark.square.dashed")
            .font(.caption)
            .foregroundStyle(.secondary)
        #endif
    }
}
