import SwiftUI

/// `ContextMenu` — no props. Attached to its parent element as the parent's `.contextMenu` (shown
/// when the parent is held down) instead of laid out in it; its children (`Button`s and `Divider`s)
/// are the menu's items. Planned like any child, so inside a `repeat` its buttons resolve `$item`
/// against the row's item and a `visible` rule hides an item. On a `List` row the row attaches it
/// (``ListRowModifier``), so the whole row is the menu's preview; elsewhere ``AttachedChildren``.
///
/// Its items render as plain buttons (``AttachedButton``); the component itself renders them only
/// where an element is laid out in place, which an attachment never is.
struct ContextMenuComponent: View {
    let context: ComponentContext

    nonisolated static let contract = ComponentContract(props: [:], acceptsChildren: true)

    var body: some View {
        context.children
    }
}

/// `SwipeActions` — `edge` (trailing, leading), `allowsFullSwipe`. A child of a `List` row's
/// element: its children (`Button`s, tinted with their `tint`) are the row's swipe buttons on
/// `edge`, the first one outermost (``ListRowModifier``, as ``AttachedButton``s). Never laid out in place, and shown nowhere
/// but on a `List` row.
struct SwipeActionsComponent: View {
    let context: ComponentContext

    nonisolated static let contract = ComponentContract(
        props: ["edge": Edge.names, "allowsFullSwipe": []],
        acceptsChildren: true
    )

    enum Edge: String, CaseIterable {
        case trailing, leading
    }

    var body: some View {
        context.children
    }
}

/// The `ContextMenu` and `SwipeActions` children an element has in the plan: the first context
/// menu, and the first visible swipe group for each edge.
struct InteractionAttachments {
    var contextMenu: PlannedChild?
    var leading: SwipeGroup?
    var trailing: SwipeGroup?

    struct SwipeGroup {
        let child: PlannedChild
        /// Whether a full swipe runs the edge's first button.
        let allowsFullSwipe: Bool
    }

    /// The attachments planned under the instance at `path`. A swipe group's `edge` and
    /// `allowsFullSwipe` resolve in the group's own scope (inside a repeat, the row's item), so a
    /// group bound to state lands where its state says. An `edge` that resolves to neither value
    /// puts the group on the trailing edge; an `allowsFullSwipe` written as an expression that
    /// doesn't resolve to a boolean, or an invalid edge, turns full swipe off.
    @MainActor
    init(at path: InstancePath, session: FormSession) {
        guard let spec = session.spec, let node = session.planNode(at: path) else { return }
        for child in node.children {
            guard let element = spec.elements[child.key] else { continue }
            switch element.type {
            case NavigationElements.contextMenu where contextMenu == nil:
                contextMenu = child
            case NavigationElements.swipeActions:
                guard let visible = session.visibleInstance(
                    key: child.key, item: child.item, scope: child.scope, itemFilter: child.itemFilter, parent: path
                ) else { continue }
                let (edge, group) = Self.swipeGroup(child, element: visible.element, scope: visible.repeatScope, store: session.store)
                switch edge {
                case .leading where leading == nil: leading = group
                case .trailing where trailing == nil: trailing = group
                default: continue
                }
            default:
                continue
            }
        }
    }

    init() {}

    /// The edge and full-swipe policy of a swipe group, resolved in `scope`.
    @MainActor
    static func swipeGroup(
        _ child: PlannedChild, element: Element, scope: RepeatScope?, store: StateStore
    ) -> (SwipeActionsComponent.Edge, SwipeGroup) {
        let resolved = Expressions.resolveProps(element.props, state: store, scope: scope)
        let isUnset = { (prop: String) in element.props[prop] == nil || element.props[prop] == .null }
        let edge: SwipeActionsComponent.Edge?
        if isUnset("edge") {
            edge = .trailing
        } else {
            edge = resolved["edge"]?.stringValue.flatMap(SwipeActionsComponent.Edge.init(rawValue:))
        }
        let fullSwipe: Bool
        if edge == nil {
            fullSwipe = false
        } else if isUnset("allowsFullSwipe") {
            fullSwipe = true
        } else {
            fullSwipe = resolved["allowsFullSwipe"]?.boolValue ?? false
        }
        return (edge ?? .trailing, SwipeGroup(child: child, allowsFullSwipe: fullSwipe))
    }
}

/// Tells a `Button` whether its tap ends a touch that was held long enough to run `longPress`, one
/// touch sequence at a time: a touch going down clears it, the long press marks it, and the touch
/// ending (lifted, dragged off or cancelled) clears it again shortly after the tap it ends.
@MainActor
final class LongPressGate {
    private(set) var held = false
    /// Counts touch sequences, so a late clear from an earlier sequence leaves a new one alone.
    private var sequence = 0

    func touchBegan() {
        sequence += 1
        held = false
    }

    func fired() { held = true }

    /// The touch ended or was cancelled: clears the mark once the tap it ends (if any) has asked,
    /// a moment later. Returns the ended sequence.
    @discardableResult
    func touchEnded() -> Int {
        let ended = sequence
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            self?.clear(ended: ended)
        }
        return ended
    }

    /// Clears the mark left by sequence `ended`, unless a newer touch has begun since.
    func clear(ended: Int) {
        guard sequence == ended else { return }
        held = false
    }

    /// Whether a tap now ends a held touch (and so runs nothing). Clears the mark.
    func absorbsTap() -> Bool {
        defer { held = false }
        return held
    }
}

/// Runs `perform` when the view is held down (half a second), with a light haptic, and offers it
/// as a "Long press" accessibility action. Recognised beside the view's own gestures, so a button
/// keeps its tap; the button asks `gate` whether a tap ends a held touch. The gesture is a long
/// press followed by the rest of the touch, so the gate follows each touch sequence from going down
/// to lifting, moving off or being cancelled.
struct LongPressAction: ViewModifier {
    let gate: LongPressGate?
    let perform: @MainActor () -> Void
    @State private var count = 0
    @State private var ownGate = LongPressGate()
    @GestureState private var touching = false

    func body(content: Content) -> some View {
        let gate = gate ?? ownGate
        content
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.5)
                    .sequenced(before: DragGesture(minimumDistance: 0))
                    .updating($touching) { _, state, _ in
                        guard !state else { return }
                        state = true
                        MainActor.assumeIsolated { gate.touchBegan() }
                    }
                    .onChanged { value in
                        guard case .second(true, _) = value, !gate.held else { return }
                        gate.fired()
                        count += 1
                        perform()
                    }
            )
            .onChange(of: touching) { _, touching in
                if !touching { gate.touchEnded() }
            }
            .sensoryFeedback(.impact(weight: .light), trigger: count)
            .accessibilityAction(named: Text("Long press")) { perform() }
    }
}

extension View {
    /// ``LongPressAction`` when `enabled`, else the view unchanged.
    @ViewBuilder
    func longPressAction(_ enabled: Bool, gate: LongPressGate? = nil, perform: @escaping @MainActor () -> Void) -> some View {
        if enabled {
            modifier(LongPressAction(gate: gate, perform: perform))
        } else {
            self
        }
    }
}

/// One visible child of a `ContextMenu` or `SwipeActions` element, resolved in its own scope (inside
/// a repeat, the row's item): a `Button`, a `Divider` or (in a context menu only) a `ShareLink`, drawn by
/// the registry's `ShareLink` renderer (``ShareItem``) and left out when the registry has none. Shown as a plain SwiftUI `Button` rather
/// than a rendered element: menus and swipe actions read their buttons directly, and on iOS one
/// wrapped in an element's modifiers shows but doesn't run. Other types are left out.
///
/// A button reads `label`, `systemImage`, `role` ("destructive"), `tint`, `disabled`,
/// `accessibilityLabel` and `accessibilityHidden`, and is disabled while one of its `press` host
/// actions runs, like any `Button`. Activating it (a tap, a menu pick or an accessibility action)
/// checks again that it is still visible, enabled and idle before dispatching `press`.
struct AttachedButton: Identifiable {
    let id: InstancePath.Step
    /// `nil` for a divider.
    let context: ComponentContext?
    /// The planned child and the attachment's path, to check the button again when activated.
    let child: PlannedChild
    let attachment: InstancePath
    /// Disabled by its `disabled` prop or a running `press` host action.
    let isDisabled: Bool

    /// The visible items of `attachment`, planned under the instance at `parent`; none when the
    /// attachment itself is hidden.
    @MainActor
    static func items(
        of attachment: PlannedChild, in parent: InstancePath, session: FormSession, dialogRoot: PolicyRegistrationID?,
        allowsShare: Bool = false
    ) -> [AttachedButton] {
        let path = parent.appending(attachment.key, item: attachment.item)
        guard session.visibleInstance(
            key: attachment.key, item: attachment.item, scope: attachment.scope, itemFilter: attachment.itemFilter, parent: parent
        ) != nil, let node = session.planNode(at: path) else { return [] }
        return node.children.compactMap { child in
            guard let visible = session.visibleInstance(
                key: child.key, item: child.item, scope: child.scope, itemFilter: child.itemFilter, parent: path
            ) else { return nil }
            let element = visible.element
            switch element.type {
            case "Divider":
                return AttachedButton(id: child.id, context: nil, child: child, attachment: path, isDisabled: false)
            case "Button",
                 "ShareLink" where allowsShare:
                let context = ComponentContext(
                    key: child.key,
                    element: element,
                    props: Props(Expressions.resolveProps(element.props, state: session.store, scope: visible.repeatScope)),
                    session: session,
                    bindings: [:],
                    path: path.appending(child.key, item: child.item),
                    rendersChildren: false,
                    itemScope: visible.itemScope,
                    dialogRoot: dialogRoot
                )
                let disabled = element.type == "Button"
                    && (context.props.bool("disabled") == true || ButtonComponent.isRunning(context.element, in: session))
                return AttachedButton(id: child.id, context: context, child: child, attachment: path, isDisabled: disabled)
            default:
                return nil
            }
        }
    }

    /// Whether the item is a `ShareLink`: the system share sheet, with no `press` to run.
    var isShare: Bool { context?.element.type == "ShareLink" }

    /// The text VoiceOver uses: `accessibilityLabel`, else `label`; `nil` for a divider, a share item
    /// (VoiceOver reaches it in the menu) or an item with `accessibilityHidden`.
    var accessibilityName: String? {
        guard !isShare, let props = context?.props, props.bool("accessibilityHidden") != true else { return nil }
        return props.string("accessibilityLabel") ?? props.string("label") ?? ""
    }

    /// Dispatches `press` when the button is still mounted (it, its group and every ancestor
    /// visible), enabled and not running, and, for an accessibility action, not
    /// `accessibilityHidden`. Its `press` host actions are reserved before the chain starts
    /// (``AttachedActivations``), so a second activation right after the first runs nothing.
    @MainActor
    func activate(fromAccessibility: Bool = false) {
        guard let context else { return }
        let session = context.session
        let path = attachment.appending(child.key, item: child.item)
        guard var mounts = session.mountResolver(), let instance = session.renderPlan.instance(at: path),
              mounts.isMounted(instance),
              let visible = session.visibleInstance(
                  key: child.key, item: child.item, scope: child.scope, itemFilter: child.itemFilter, parent: attachment
              ), visible.element.type == "Button" else { return }
        let props = Expressions.resolveProps(visible.element.props, state: session.store, scope: visible.repeatScope)
        guard props["disabled"]?.boolValue != true, !ButtonComponent.isRunning(visible.element, in: session) else { return }
        if fromAccessibility, props["accessibilityHidden"]?.boolValue == true { return }
        // Host actions only: they are what "running" means for a Button (built-ins finish at once).
        let actions = Set((visible.element.on["press"] ?? []).map(\.action).filter { session.actions.handler(for: $0) != nil })
        guard AttachedActivations.reserve(actions, in: session) else { return }
        let key = context.key
        let lifetime = session.lifetime(at: path)
        context.startChain {
            await session.emit("press", from: key, origin: lifetime)
            AttachedActivations.release(actions, in: session)
        }
    }

    @MainActor @ViewBuilder
    func view(theme: JSONRenderTheme, swipe: Bool = false, share: ShareItem = .none) -> some View {
        if let context, isShare {
            switch share {
            case .builtIn(let policy): ShareLinkComponent.view(props: context.props, policy: policy)
            case .host(let renderer): renderer(context)
            case .none: EmptyView()
            }
        } else if let context {
            let props = context.props
            let label = props.string("label") ?? ""
            Button(role: props.string("role") == "destructive" ? .destructive : nil) {
                activate()
            } label: {
                // A swipe button is exposed by the platform, named by its title: the title Text
                // carries the accessibility label (still a Text, which swipe actions read).
                let title = swipe ? props.string("accessibilityLabel").map { Text(label).accessibilityLabel(Text($0)) } ?? Text(label) : Text(label)
                if let systemImage = props.string("systemImage") {
                    Label { title } icon: { Image(systemName: systemImage) }
                } else {
                    title
                }
            }
            // Only modifiers menus and swipe actions read: anything else around the Button keeps
            // iOS from taking it as a menu item. A menu's accessibility comes from
            // ``accessibilityAction()``. The platform exposes every swipe button, so
            // `accessibilityHidden` can't hide one (the validator warns).
            .modifier(OptionalTint(color: props.enum("tint", as: ColorToken.self).map { theme.colors[$0] }))
            .disabled(isDisabled)
        } else {
            Divider()
        }
    }

    /// The item as an accessibility action: enabled buttons VoiceOver can see, named by their
    /// accessibility label.
    @MainActor @ViewBuilder
    func accessibilityAction() -> some View {
        if !isDisabled, let name = accessibilityName {
            Button(name) { activate(fromAccessibility: true) }
        }
    }
}

/// The element's first `ContextMenu` child as its context menu, and that menu's buttons as its
/// accessibility actions.
///
/// A `List` row (``ListRowModifier``) applies it always, with an empty menu while the row element has
/// none, so a menu streaming into a row doesn't rebuild the row. Elsewhere ``ElementView`` applies
/// it only to elements listing a `ContextMenu` child: on iOS the innermost context menu takes a long
/// press even when it is empty, so an empty one on every container would hide the menus around it.
/// Such an element is rebuilt once when its first menu streams in, as with a first `Sheet`.
struct ContextMenuAttachment: ViewModifier {
    let parent: InstancePath
    @Environment(FormSession.self) private var session
    @Environment(\.jsonRenderTheme) private var theme
    @Environment(\.jsonRenderDialogRoot) private var dialogRoot
    @Environment(\.jsonRenderSharePolicy) private var sharePolicy
    @Environment(\.jsonRenderRegistry) private var registry

    func body(content: Content) -> some View {
        let spec = session.spec
        let menu = session.planNode(at: parent)?.children.first { spec?.elements[$0.key]?.type == NavigationElements.contextMenu }
        let share = ShareItem(registry: registry, policy: sharePolicy)
        let items = menu.map {
            AttachedButton.items(of: $0, in: parent, session: session, dialogRoot: dialogRoot, allowsShare: share != nil)
        } ?? []
        let theme = theme
        content
            .contextMenu {
                ForEach(items) { $0.view(theme: theme, share: share ?? .none) }
            }
            .accessibilityActions {
                ForEach(items) { $0.accessibilityAction() }
            }
    }

    /// Whether ``ElementView`` attaches a menu to `context`'s element: a screen element that renders
    /// children and lists a `ContextMenu` child, and is not a `List` row's element.
    @MainActor
    static func applies(to context: ComponentContext, isRow: Bool) -> Bool {
        guard !isRow, context.rendersChildren, let spec = context.session.storedSpecValue else { return false }
        return context.element.children.contains { spec.elements[$0]?.type == NavigationElements.contextMenu }
    }
}

/// How a context menu draws its `ShareLink` items, by the registry it renders with: the built-in
/// renderer (with the share policy), the host's own renderer for `ShareLink`, or none (the type is
/// unregistered, so the items are left out).
enum ShareItem {
    case builtIn(JSONRenderSharePolicy)
    case host(ComponentRegistry.Renderer)
    case none

    /// `nil` when `registry` has no `ShareLink` renderer.
    init?(registry: ComponentRegistry, policy: JSONRenderSharePolicy) {
        guard let renderer = registry.renderer(for: "ShareLink") else { return nil }
        self = registry.contracts["ShareLink"] != nil ? .builtIn(policy) : .host(renderer)
    }
}

/// The `press` host actions of menu and swipe items whose chains are starting or running, per session:
/// reserved synchronously when an item is activated, released when its chain ends, so two
/// activations in a row can't both pass the busy check before either chain has started.
@MainActor
enum AttachedActivations {
    private static var reserved: [ObjectIdentifier: Set<String>] = [:]

    /// Reserves `actions` for `session`; `false` (reserving nothing) when one is reserved already.
    static func reserve(_ actions: Set<String>, in session: FormSession) -> Bool {
        let id = ObjectIdentifier(session)
        let current = reserved[id] ?? []
        guard current.isDisjoint(with: actions) else { return false }
        reserved[id] = current.union(actions)
        return true
    }

    static func release(_ actions: Set<String>, in session: FormSession) {
        let id = ObjectIdentifier(session)
        let remaining = (reserved[id] ?? []).subtracting(actions)
        reserved[id] = remaining.isEmpty ? nil : remaining
    }

    static func isReserved(_ action: String, in session: FormSession) -> Bool {
        reserved[ObjectIdentifier(session)]?.contains(action) ?? false
    }
}

/// `color` as the view's tint, or the view unchanged (keeping a tint the host set around it).
struct OptionalTint: ViewModifier {
    let color: Color?

    func body(content: Content) -> some View {
        if let color {
            content.tint(color)
        } else {
            content
        }
    }
}
