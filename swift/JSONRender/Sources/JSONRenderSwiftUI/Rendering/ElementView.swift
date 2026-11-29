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
    @Environment(\.jsonRenderDialogRoot) private var dialogRoot
    @Environment(\.jsonRenderListRowPath) private var listRowPath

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
                itemScope: itemScope,
                dialogRoot: dialogRoot
            )
            if registry.appliesStyleModifiers {
                // Always applied (neutral without motion props), so they never change identity.
                // The lifecycle trigger is applied only with lifecycle bindings (``LifecycleTrigger``).
                let motion = ElementMotion(props: context.props.values)
                let _ = element.props["transition"].map { _ in
                    session.noteRenderedTransition(motion.transition != nil, at: context.path)
                }
                component(context, type: element.type)
                    .modifier(ElementMotionModifier(motion: motion))
                    .modifier(TransitionFallback(watch: session.transitionWatch(of: context.path)))
                    .modifier(ElementTransition(motion: motion))
                    .modifier(OptionalLifecycleTrigger(trigger: context.lifecycleTrigger()))
            } else {
                component(context, type: element.type)
            }
        }
    }

    @ViewBuilder
    private func component(_ context: ComponentContext, type: String) -> some View {
        if let render = registry.renderer(for: type) {
            // Whether modifiers apply depends only on the registry and the type, never on
            // the props, so adding or removing a modifier keeps the subtree's identity.
            if registry.appliesStyleModifiers && !registry.selfStyledTypes.contains(type) {
                attached(render(context).modifier(context.styleModifier()), context)
            } else {
                attached(render(context), context)
            }
        } else {
            UnknownComponentView(type: type)
        }
    }

    /// `view` with the element's sheets and toolbar items attached (``AttachedChildren``), and in
    /// a screen registry its context menu (``ContextMenuAttachment``).
    @ViewBuilder
    private func attached(_ view: some View, _ context: ComponentContext) -> some View {
        if registry.hasScreenSemantics && ContextMenuAttachment.applies(to: context, isRow: listRowPath == context.path) {
            presentations(view, context)
                .modifier(ContextMenuAttachment(parent: context.path))
        } else {
            presentations(view, context)
        }
    }

    @ViewBuilder
    private func presentations(_ view: some View, _ context: ComponentContext) -> some View {
        if let attachments = AttachedChildren.modifier(for: context, screenSemantics: registry.hasScreenSemantics || session.hasScreenSemantics) {
            view.modifier(attachments)
        } else {
            view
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
    /// Which planned children render here: by default every child but the ones attached to the
    /// element instead of laid out (``PlannedChild/isAttachment(in:)``).
    var selection: ChildSelection = .inPlace
    /// Called when the last visible row appears, with that row's lifetime as of the render that
    /// made it the end (see ``endReached(_:)``).
    var lastChildAppeared: (@MainActor (_ row: InstanceLifetime) -> Void)?

    @Environment(FormSession.self) private var session
    @Environment(\.jsonRenderRegistry) private var registry

    /// Whether the element lists no children (hidden, missing or not-yet-streamed children
    /// and empty repeated arrays are not accounted for).
    public var isEmpty: Bool { keys.isEmpty }

    public var body: some View {
        if !keys.isEmpty {
            if let node = session.planNode(at: parent) {
                let children = selection.children(of: node, spec: session.spec, screenSemantics: registry.hasScreenSemantics || session.hasScreenSemantics)
                if let listRows {
                    ListChildren(node: node, parent: parent, rows: listRows)
                } else if let lastChildAppeared {
                    // A hidden or filtered row renders nothing and never appears: follow the last
                    // row that does.
                    let last = session.lastVisibleRow(of: node, parent: parent)?.id
                    let complete = session.collectionIsComplete(parent)
                    ForEach(children) { child in
                        let isLast = complete && child.id == last
                        // The end row's lifetime as of this render: a callback from a row that has
                        // since been retired or stopped being the end runs nothing.
                        let row = isLast ? session.lifetime(at: parent.appending(child.key, item: child.item)) : nil
                        ElementView(child: child, parent: parent)
                            .modifier(EndReachedTrigger(end: row?.id) {
                                if let row { lastChildAppeared(row) }
                            })
                    }
                } else {
                    ForEach(children) { child in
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

/// Runs `reached` when its row is the end of its container while on screen: when it appears as
/// the end, or becomes the end while shown (a later row hidden or removed, or another lifetime at
/// the same place). `end` is the end row's lifetime id while this row is the end, else `nil`. The
/// session decides whether that end is new (``FormSession/containerEndReached(key:container:row:)``).
struct EndReachedTrigger: ViewModifier {
    let end: UInt64?
    let reached: @MainActor () -> Void
    @State private var isShown = false

    func body(content: Content) -> some View {
        content
            .onAppear {
                isShown = true
                if end != nil { reached() }
            }
            .onDisappear { isShown = false }
            .onChange(of: end) {
                if end != nil && isShown { reached() }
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

extension FormSession {
    /// The row `endReached` waits for among a container's planned children: the last visible
    /// repeat item, or the last visible child when none of the children come from a repeat.
    /// Checks children from the end, so usually only the last one.
    func lastVisibleRow(of node: PlanNode, parent: InstancePath) -> PlannedChild? {
        let hasItems = node.children.contains { $0.item != nil }
        let spec = spec
        return node.children.last { child in
            (!hasItems || child.item != nil) && !child.isAttachment(in: spec, screenSemantics: hasScreenSemantics) && visibleInstance(
                key: child.key, item: child.item, scope: child.scope, itemFilter: child.itemFilter, parent: parent,
                readsItem: false
            ) != nil
        }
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

extension FormSession {
    /// What the instance at `path` watches for ``TransitionFallback``: its planned children with a
    /// `transition` prop that render now. Reads nothing, and so observes nothing, unless the plan
    /// lists such a child under it (``transitionParents``); then it checks only those children,
    /// within the render limits, without reading their items. Whether a child has a transition
    /// is resolved only when it enters (with its item, when the expression reads it) or leaves
    /// (as it last rendered).
    func transitionWatch(of path: InstancePath) -> TransitionWatch {
        guard transitionParents.contains(path), let spec = storedSpecValue, let node = planNode(at: path) else { return .none }
        var shown: Set<InstancePath.Step> = []
        var planned: [InstancePath.Step: PlannedChild] = [:]
        for child in node.children where spec.elements[child.key]?.props["transition"] != nil {
            #if DEBUG
            transitionMembershipChecks += 1
            #endif
            if visibleInstance(key: child.key, item: child.item, scope: child.scope, itemFilter: child.itemFilter,
                               parent: path, readsItem: false) != nil {
                shown.insert(child.id)
                planned[child.id] = child
            }
        }
        return TransitionWatch(
            shown: shown,
            entersWithTransition: { [weak self] id in
                guard let self, let child = planned[id] else { return false }
                return self.resolvesTransition(of: child.key, item: child.item, scope: child.scope,
                                               itemFilter: child.itemFilter, parent: path)
            },
            leavesWithTransition: { [weak self] id in
                self?.renderedTransitions[path]?.removeValue(forKey: id) ?? false
            }
        )
    }

    /// The root's watch (``JSONRenderView``), when it has a `transition` prop: shown while it
    /// renders.
    func rootTransitionWatch() -> TransitionWatch {
        guard let spec = storedSpecValue, let root = spec.root, spec.elements[root]?.props["transition"] != nil
        else { return .none }
        let shown = visibleInstance(key: root, item: nil, scope: nil, itemFilter: nil, parent: .empty, readsItem: false) != nil
        return TransitionWatch(
            shown: shown ? [InstancePath.Step(key: root)] : [],
            entersWithTransition: { [weak self] _ in
                self?.resolvesTransition(of: root, item: nil, scope: nil, itemFilter: nil, parent: .empty) ?? false
            },
            leavesWithTransition: { [weak self] id in
                self?.renderedTransitions[.empty]?.removeValue(forKey: id) ?? false
            }
        )
    }

    /// Records whether the instance at `path` (an element with a `transition` prop) rendered
    /// with a transition, for its parent to read when it leaves.
    func noteRenderedTransition(_ hasTransition: Bool, at path: InstancePath) {
        guard let step = path.steps.last else { return }
        let parent = InstancePath(scope: path.scope, steps: Array(path.steps.dropLast()))
        guard parent == .empty || transitionParents.contains(parent) else { return }
        renderedTransitions[parent, default: [:]][step] = hasTransition
    }

    /// Whether the child's `transition` resolves to a token now; a literal token needs no state,
    /// an expression reading `$item` or `$index` reads the item.
    private func resolvesTransition(
        of key: String, item: ItemIdentity?, scope: RenderPlan.ItemScope?, itemFilter: JSONValue?, parent: InstancePath
    ) -> Bool {
        guard let raw = storedSpecValue?.elements[key]?.props["transition"] else { return false }
        if case .string(let token) = raw { return TransitionToken(rawValue: token) != nil }
        guard let visible = visibleInstance(key: key, item: item, scope: scope, itemFilter: itemFilter, parent: parent,
                                            readsItem: Self.readsItem(raw)) else { return false }
        let resolved = Expressions.resolveProps(["transition": raw], state: store, scope: visible.repeatScope)
        return ElementMotion(props: resolved).transition != nil
    }

    /// Whether an expression reads the repeat item (`$item`, `$index`, `$bindItem` anywhere).
    static func readsItem(_ value: JSONValue) -> Bool {
        switch value {
        case .object(let members):
            if members["$item"] != nil || members["$index"] != nil || members["$bindItem"] != nil { return true }
            return members.values.contains(where: readsItem)
        case .array(let items):
            return items.contains(where: readsItem)
        case .string(let string):
            return string.contains("${")
        default:
            return false
        }
    }
}
