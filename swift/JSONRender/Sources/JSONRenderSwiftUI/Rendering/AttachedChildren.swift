import SwiftUI

/// Which of a container's planned children render in its layout.
enum ChildSelection: Sendable {
    /// Every child but attachments (``PlannedChild/isAttachment(in:screenSemantics:)``).
    case inPlace
    /// A `NavigationStack`'s root content: in-place children that are not path entries.
    case rootContent

    @MainActor func children(of node: PlanNode, spec: Spec?, screenSemantics: Bool) -> [PlannedChild] {
        node.children.filter { child in
            guard !child.isAttachment(in: spec, screenSemantics: screenSemantics) else { return false }
            return self == .inPlace || child.item == nil
        }
    }
}

extension PlannedChild {
    /// Whether the child is attached to its parent rather than laid out in it: a `Sheet` (a
    /// presentation of the parent) or a `ToolbarItem` (part of the toolbar of the parent's screen),
    /// with `screenSemantics` only (a screen registry renders it, or the session has them,
    /// ``FormSession/hasScreenSemantics``). Otherwise those names are ordinary element types, laid
    /// out in place like any child.
    func isAttachment(in spec: Spec?, screenSemantics: Bool) -> Bool {
        guard screenSemantics, let type = spec?.elements[key]?.type else { return false }
        return NavigationElements.attachmentTypes.contains(type)
    }
}

/// Attaches an element's `Sheet` children (presentations, anchored in its background),
/// `ToolbarItem` children (its screen's toolbar) and first `ContextMenu` child (its context menu,
/// unless the element is a `List` row: the row attaches it) to the element's view. `SwipeActions`
/// children are attached only by a `List` row (``ListRowModifier``). Applied only to elements
/// whose `children` name such an element, so it doesn't change the identity of any other element;
/// an element gaining its first attachment while streaming rebuilds its subtree once (values live in
/// state and in the session, so only focus and scroll position reset). A `NavigationStack` and a
/// `Sheet` put their toolbar items inside the navigation they create themselves.
struct AttachedChildren: ViewModifier {
    let parent: InstancePath
    let toolbar: Bool
    @Environment(FormSession.self) private var session

    @MainActor
    static func modifier(for context: ComponentContext, screenSemantics: Bool) -> AttachedChildren? {
        guard screenSemantics, let spec = context.session.storedSpecValue, context.rendersChildren,
              context.element.children.contains(where: { spec.elements[$0].map { NavigationElements.attachmentTypes.contains($0.type) } ?? false })
        else { return nil }
        let ownToolbar: Set<String> = [NavigationElements.stack, NavigationElements.sheet]
        return AttachedChildren(parent: context.path, toolbar: !ownToolbar.contains(context.element.type))
    }

    @Environment(\.jsonRenderListRowPath) private var listRowPath

    func body(content: Content) -> some View {
        let node = session.planNode(at: parent)
        let spec = session.spec
        let sheets = node?.children.filter { spec?.elements[$0.key]?.type == NavigationElements.sheet } ?? []
        let items = toolbar ? (node?.children.filter { spec?.elements[$0.key]?.type == NavigationElements.toolbarItem } ?? []) : []
        // A List row's own menu is attached by the row, around its whole content.
        let menu = listRowPath == parent ? nil : node?.children.first { spec?.elements[$0.key]?.type == NavigationElements.contextMenu }
        content
            .background {
                ForEach(sheets) { sheet in
                    ElementView(child: sheet, parent: parent)
                }
            }
            .toolbar {
                ToolbarItems(items: items, parent: parent, spec: spec)
            }
            .modifier(ContextMenuAttachment(menu: menu, parent: parent))
    }
}

/// `menu` (a planned `ContextMenu` child of the element at `parent`) as the view's context menu,
/// or the view unchanged. Its buttons (``AttachedButton``) are also the view's accessibility
/// actions, so assistive clients reach them as named actions without opening the menu.
struct ContextMenuAttachment: ViewModifier {
    let menu: PlannedChild?
    let parent: InstancePath
    @Environment(FormSession.self) private var session
    @Environment(\.jsonRenderTheme) private var theme
    @Environment(\.jsonRenderDialogRoot) private var dialogRoot

    func body(content: Content) -> some View {
        if let menu {
            let items = AttachedButton.items(of: menu, in: parent, session: session, dialogRoot: dialogRoot)
            content
                .contextMenu {
                    ForEach(items) { $0.view(theme: theme) }
                }
                .accessibilityActions {
                    ForEach(items.filter { $0.context != nil }) { $0.view(theme: theme) }
                }
        } else {
            content
        }
    }
}

/// `ToolbarItem` children as toolbar content, each at its `placement`.
struct ToolbarItems: ToolbarContent {
    let items: [PlannedChild]
    let parent: InstancePath
    let spec: Spec?

    var body: some ToolbarContent {
        ForEach(items) { item in
            ToolbarItem(placement: ToolbarItemComponent.placement(spec?.elements[item.key]?.props["placement"]?.stringValue)) {
                ElementView(child: item, parent: parent)
            }
        }
    }
}

/// Resets what a container passes to its descendants for the content of a new screen (a pushed
/// destination, a sheet, a tab): it is not inside the presenting `Form` or `List`.
struct ScreenEnvironment: ViewModifier {
    func body(content: Content) -> some View {
        content
            .environment(\.jsonRenderInsideForm, false)
            .environment(\.jsonRenderListRows, nil)
            .environment(\.jsonRenderInListRow, false)
            .environment(\.jsonRenderListRowPath, nil)
    }
}
