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
/// menu, and the first swipe group for each edge.
struct InteractionAttachments {
    var contextMenu: PlannedChild?
    var leading: SwipeGroup?
    var trailing: SwipeGroup?

    struct SwipeGroup {
        let child: PlannedChild
        /// The group's `allowsFullSwipe` (default `true`).
        let allowsFullSwipe: Bool
    }

    var isEmpty: Bool { contextMenu == nil && leading == nil && trailing == nil }

    /// The attachments planned under the instance at `path`. Reads the spec only (an edge or
    /// full-swipe flag set by an expression falls back to the default).
    @MainActor
    init(at path: InstancePath, session: FormSession) {
        guard let spec = session.spec, let node = session.planNode(at: path) else { return }
        for child in node.children {
            guard let element = spec.elements[child.key] else { continue }
            switch element.type {
            case NavigationElements.contextMenu where contextMenu == nil:
                contextMenu = child
            case NavigationElements.swipeActions:
                let group = SwipeGroup(child: child, allowsFullSwipe: element.props["allowsFullSwipe"]?.boolValue ?? true)
                if element.props["edge"]?.stringValue == SwipeActionsComponent.Edge.leading.rawValue {
                    if leading == nil { leading = group }
                } else if trailing == nil {
                    trailing = group
                }
            default:
                continue
            }
        }
    }

    init() {}
}

/// Remembers that a long press fired, so the tap a `Button` reports when the finger lifts after it
/// runs nothing. A tap more than ``window`` after the long press is a new tap (the finger left the
/// button after the long press and no tap was reported).
@MainActor
final class LongPressGate {
    private var firedAt: Date?
    static let window: TimeInterval = 10

    func fired() { firedAt = Date() }

    /// Whether a tap now is the release of a long press (and so runs nothing); clears the gate.
    func absorbsTap() -> Bool {
        defer { firedAt = nil }
        guard let firedAt else { return false }
        return Date().timeIntervalSince(firedAt) < Self.window
    }
}

/// Runs `perform` when the view is held down (half a second), with a light haptic, and offers it
/// as a "Long press" accessibility action. Recognised beside the view's own gestures, so a button
/// keeps its tap; the button asks `gate` whether a tap is the end of a long press.
struct LongPressAction: ViewModifier {
    let gate: LongPressGate?
    let perform: @MainActor () -> Void
    @State private var count = 0

    func body(content: Content) -> some View {
        content
            .simultaneousGesture(LongPressGesture(minimumDuration: 0.5).onEnded { _ in
                gate?.fired()
                count += 1
                perform()
            })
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
/// a repeat, the row's item): a `Button` (label, symbol, role, tint, and the context its `press`
/// dispatches from) or a `Divider`. Shown as a plain SwiftUI `Button` rather than a rendered
/// element: menus and swipe actions read their buttons directly, and on iOS one wrapped in an
/// element's modifiers shows but doesn't run. Other types are left out.
struct AttachedButton: Identifiable {
    let id: InstancePath.Step
    /// `nil` for a divider.
    let context: ComponentContext?

    /// The visible items of `attachment`, planned under the instance at `parent`; none when the
    /// attachment itself is hidden.
    @MainActor
    static func items(of attachment: PlannedChild, in parent: InstancePath, session: FormSession, dialogRoot: PolicyRegistrationID?) -> [AttachedButton] {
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
                return AttachedButton(id: child.id, context: nil)
            case "Button":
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
                return AttachedButton(id: child.id, context: context)
            default:
                return nil
            }
        }
    }

    @MainActor @ViewBuilder
    func view(theme: JSONRenderTheme) -> some View {
        if let context {
            let props = context.props
            let label = props.string("label") ?? ""
            Button(role: props.string("role") == "destructive" ? .destructive : nil) {
                context.emit("press")
            } label: {
                if let systemImage = props.string("systemImage") {
                    Label(label, systemImage: systemImage)
                } else {
                    Text(label)
                }
            }
            .modifier(OptionalTint(color: props.enum("tint", as: ColorToken.self).map { theme.colors[$0] }))
            .disabled(props.bool("disabled") == true)
        } else {
            Divider()
        }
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
