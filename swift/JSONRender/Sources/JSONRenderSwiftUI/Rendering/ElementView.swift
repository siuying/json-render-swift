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
        if let visible = session.visibleInstance(key: key, item: item, scope: scope, itemFilter: itemFilter, parent: parent) {
            let element = visible.element
            let itemScope = visible.itemScope
            let repeatScope = visible.repeatScope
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
            component(context, type: element.type)
        }
    }

    @ViewBuilder
    private func component(_ context: ComponentContext, type: String) -> some View {
        if let render = registry.renderer(for: type) {
            // Whether modifiers apply depends only on the registry and the type, never on
            // the props, so adding or removing a modifier keeps the subtree's identity.
            if registry.appliesStyleModifiers && !registry.selfStyledTypes.contains(type) {
                render(context).modifier(context.styleModifier())
            } else {
                render(context)
            }
        } else {
            UnknownComponentView(type: type)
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
    @Environment(\.jsonRenderListRows) private var listRows
    /// The path of the element whose children these are.
    let parent: InstancePath
    /// Called when the last planned child appears, with its identity and the number of planned
    /// children (see ``endReached(_:)``).
    var lastChildAppeared: (@MainActor (_ last: InstancePath.Step, _ count: Int) -> Void)?

    @Environment(FormSession.self) private var session

    /// Whether the element lists no children (hidden, missing or not-yet-streamed children
    /// and empty repeated arrays are not accounted for).
    public var isEmpty: Bool { keys.isEmpty }

    public var body: some View {
        if !keys.isEmpty {
            if let node = session.planNode(at: parent) {
                if let listRows {
                    ListChildren(node: node, parent: parent, rows: listRows)
                } else if let lastChildAppeared {
                    ForEach(node.children) { child in
                        ElementView(child: child, parent: parent)
                            .onAppear {
                                guard !node.isCut, let last = node.lastRow, last.id == child.id else { return }
                                lastChildAppeared(last.id, node.rowCount)
                            }
                    }
                } else {
                    ForEach(node.children) { child in
                        ElementView(child: child, parent: parent)
                    }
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

/// What a planned instance renders with now, when it is visible.
struct VisibleInstance {
    let element: Element
    /// Where its repeat item is now.
    let itemScope: RenderPlan.ItemScope?
    /// That scope with the item read from state (observed).
    let repeatScope: RepeatScope?
}

extension FormSession {
    /// The element of a planned instance and its current repeat scope, when it renders: its key
    /// exists, it is not a cycle, it is visible (and its item passes its `repeat` parent's
    /// filter). Inside a repeat the scope comes from the current plan, never a stale position (a
    /// removed row can still be evaluated once before its container drops it; it renders
    /// nothing then). Reads state through the store, so only the item's changes re-render it.
    /// - Parameter readsItem: read the item even when no condition needs it (to resolve props);
    ///   a container checking its rows passes `false`, so editing an item doesn't re-render it.
    func visibleInstance(
        key: String, item: ItemIdentity?, scope: RenderPlan.ItemScope?, itemFilter: JSONValue?, parent: InstancePath,
        readsItem: Bool = true
    ) -> VisibleInstance? {
        let currentScope = scope == nil ? .some(nil) : itemScope(at: parent.appending(key, item: item))
        guard case .some(let itemScope) = currentScope, !parent.contains(key: key),
              let element = spec?.elements[key] else { return nil }
        let condition = ElementVisibility.condition(of: element, inRepeat: itemScope != nil)
        let needsItem = readsItem || Visibility.usesItemScope(condition) || itemFilter != nil
        let repeatScope = itemScope.map {
            needsItem ? $0.repeatScope(in: store) : RepeatScope(item: nil, index: $0.index, basePath: $0.basePath)
        }
        guard Visibility.evaluate(condition, state: store, scope: repeatScope),
              itemFilter.map({ Visibility.evaluate($0, state: store, scope: repeatScope) }) ?? true
        else { return nil }
        return VisibleInstance(element: element, itemScope: itemScope, repeatScope: repeatScope)
    }
}

/// The children of a `List` or of a `Section` in one: each visible child but a `Section` is a
/// row of exactly one view, so the list knows its row count without creating the rows and
/// creates them lazily. Hidden rows are left out here rather than drawn empty.
private struct ListChildren: View {
    let node: PlanNode
    let parent: InstancePath
    let rows: ListRows

    @Environment(FormSession.self) private var session

    var body: some View {
        let visible = node.children.filter {
            session.visibleInstance(
                key: $0.key, item: $0.item, scope: $0.scope, itemFilter: $0.itemFilter, parent: parent, readsItem: false
            ) != nil
        }
        let isSection = { (child: PlannedChild) in session.spec?.elements[child.key]?.type == "Section" }
        // `endReached` follows the last item row (rows from a repeat; a loading or footer row
        // doesn't count): here, or in the last Section that has item rows.
        let endsHere = rows.endReachedContainer == parent
        let itemRows = visible.filter { $0.item != nil && !isSection($0) }
        let lastSection = endsHere && itemRows.isEmpty
            ? visible.last { isSection($0) && session.planNode(at: parent.appending($0.key, item: $0.item))?.lastRow?.item != nil }
            : nil
        let last = endsHere ? itemRows.last ?? (lastSection == nil ? visible.last : nil) : nil
        let count = itemRows.isEmpty ? visible.count : itemRows.count
        if visible.contains(where: isSection) {
            ForEach(visible) { child in
                if isSection(child) {
                    ElementView(child: child, parent: parent)
                        .environment(\.jsonRenderListRows, rows.endingIn(
                            child.id == lastSection?.id ? parent.appending(child.key, item: child.item) : nil
                        ))
                } else {
                    row(child, isLast: child.id == last?.id, count: count)
                }
            }
        } else {
            ForEach(visible) { child in
                row(child, isLast: child.id == last?.id, count: count)
            }
        }
    }

    private func row(_ child: PlannedChild, isLast: Bool, count: Int) -> some View {
        ListRow(child: child, parent: parent, rows: rows)
            .onAppear {
                guard isLast, !node.isCut else { return }
                rows.lastRowAppeared?(child.id, count)
            }
    }
}

/// One `List` row: the element in a single container, with the row's tap, selection and swipe
/// behaviour; its descendants are not rows.
private struct ListRow: View {
    let child: PlannedChild
    let parent: InstancePath
    let rows: ListRows

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ElementView(child: child, parent: parent)
        }
        .environment(\.jsonRenderListRows, nil)
        .modifier(ListRowModifier(rows: rows, key: child.key, item: child.item, parent: parent, scope: child.scope))
    }
}
