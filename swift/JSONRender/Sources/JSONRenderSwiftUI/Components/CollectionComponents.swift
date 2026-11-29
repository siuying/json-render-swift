import SwiftUI

/// `List` — `style` (automatic, plain, inset, grouped), `selection` (bindable); emits `press`,
/// `longPress`, `delete`, `refresh` and `endReached` (when its last visible row appears, the last row of its
/// last `Section` when it ends with one).
///
/// Each child is a row, except `Section` children, whose children are rows under a header.
/// Rows are tappable when the list declares `press` or `selection`: a tap stores the row's
/// selection value (its repeat key value, its index without a key, or the element key of a
/// static row) and dispatches `press` with the row's `$item` / `$index`. At most one row is
/// highlighted for the stored value (``FormSession/selectedListRow(list:value:tapped:)``). `longPress`
/// runs when a row is held down; `delete` adds a swipe action, before the trailing buttons of the
/// row element's `SwipeActions` children; `refresh` adds pull to refresh (each also offered as an
/// accessibility action); a `ContextMenu` child of the row element is the whole row's menu;
/// `endReached` runs when the last row appears (see ``ElementChildren``).
///
/// In the sidebar of a `NavigationSplitView` a list with `selection` selects natively
/// (`List(selection:)`): the platform highlights the row and, on a compact width, shows the detail;
/// selecting a row stores its value and dispatches `press` for it.
struct ListComponent: View {
    let context: ComponentContext
    @State private var memory = ListSelectionMemory()
    @Environment(\.jsonRenderInSidebar) private var inSidebar

    enum Style: String, CaseIterable {
        case automatic, plain, inset, grouped
    }

    nonisolated static let contract = ComponentContract(
        props: ["style": Style.names, "selection": []],
        events: ["press", "longPress", "delete", "refresh", "endReached"],
        acceptsChildren: true,
        bindable: ["selection"]
    )

    var body: some View {
        let rows = rows
        Group {
            if let selection = rows.nativeSelection {
                List(selection: selection) {
                    context.children
                }
            } else {
                List {
                    context.children
                }
            }
        }
        .environment(\.jsonRenderListRows, rows)
        .modifier(ListStyleModifier(style: context.props.enum("style", as: Style.self) ?? .automatic))
        .modifier(ListRefreshModifier(context: context))
    }
}

/// What rows of a `List` do: applied by ``ElementChildren`` to each row (a visible planned child
/// of the list, or of a `Section` in it).
@MainActor
struct ListRows {
    /// The list's context: rows dispatch its events.
    let list: ComponentContext
    let selection: Binding<JSONValue?>?
    let pressable: Bool
    /// The list declares `longPress`: holding a row dispatches it.
    var longPressable = false
    let deletable: Bool
    /// The one row highlighted for the stored selection.
    var selectedRow: InstancePath?
    /// Remembers the row the user tapped, to tell rows with the same selection value apart.
    var memory: ListSelectionMemory?
    /// The container (the list, or its last `Section`) whose last visible row runs the list's
    /// `endReached`; `nil` when the list doesn't declare it.
    var endReachedContainer: InstancePath?
    /// Whether every row of the list is planned (``FormSession/collectionIsComplete(_:)``), as the
    /// list worked it out for its sections.
    var endIsComplete = true
    /// Called when the last visible row appears, with that row's lifetime as of the render that
    /// made it the end (``FormSession/containerEndReached(key:container:row:)``).
    var lastRowAppeared: (@MainActor (_ row: InstanceLifetime) -> Void)?
    /// In a sidebar: the native selection, rows tagged with their own path (their planned identity)
    /// instead of being buttons (``nativeSelection(writing:)``).
    var nativeSelection: Binding<InstancePath?>?

    /// The value a row stores in `selection`: its item's repeat key value, its index when the
    /// item has no key, or its element key outside a repeat.
    func selectionValue(key: String, item: ItemIdentity?, parent: InstancePath, scope: RenderPlan.ItemScope?) -> JSONValue {
        let repeatKey = parent.steps.last.flatMap { list.session.spec?.elements[$0.key]?.repeat?.key }
        return Self.selectionValue(item: item, key: key, scope: scope, repeatKey: repeatKey, store: list.session.store)
    }

    static func selectionValue(
        item: ItemIdentity?, key: String, scope: RenderPlan.ItemScope?, repeatKey: String?, store: StateStore
    ) -> JSONValue {
        switch item {
        case .key(let identity, _)?:
            guard let scope, let repeatKey,
                  let value = store.value(at: RepeatConfig.join(scope.basePath, JSONPointer.escape(repeatKey)))
            else { return .string(identity) }
            return value
        case .index?:
            return .number(Double(scope?.index ?? 0))
        case nil:
            return .string(key)
        }
    }

    /// These rows with `endReached` following the last visible row of `container` (`nil`: none),
    /// of a list that is `complete`.
    func endingIn(_ container: InstancePath?, complete: Bool) -> ListRows {
        var copy = self
        copy.endReachedContainer = container
        copy.endIsComplete = complete
        return copy
    }

    func tap(row: InstanceLifetime, value: JSONValue) {
        guard row.isLive else { return }
        memory?.tapped = row
        selection?.wrappedValue = value
        dispatch("press", row: row)
    }

    func delete(row: InstanceLifetime) {
        dispatch("delete", row: row)
    }

    func longPress(row: InstanceLifetime) {
        guard row.isLive else { return }
        dispatch("longPress", row: row)
    }

    /// The native selection of a sidebar list, by row path: reads the row `selection` selects
    /// (``FormSession/selectedListRow(list:value:tapped:)``: the one the rows highlight) and, when
    /// the platform selects a row, looks the path up among the list's planned rows
    /// (``FormSession/listRow(at:of:)``), writes that row's value, remembers it as the tapped row
    /// (so rows sharing a value stay apart) and dispatches `press` for it. A path that is not a row
    /// of the list now writes nothing; deselecting writes `null`.
    func nativeSelection(writing selection: Binding<JSONValue?>) -> Binding<InstancePath?> {
        let rows = self
        let session = list.session
        let listPath = list.path
        return Binding(
            get: {
                guard let value = selection.wrappedValue, value != .null else { return nil }
                return session.selectedListRow(list: listPath, value: value, tapped: rows.memory?.tappedPath(in: session))
            },
            set: { path in
                guard let path else {
                    selection.wrappedValue = .null
                    return
                }
                guard let row = session.listRow(at: path, of: listPath) else { return }
                let lifetime = session.lifetime(at: path)
                guard lifetime.isLive else { return }
                rows.memory?.tapped = lifetime
                selection.wrappedValue = rows.selectionValue(key: row.key, item: row.item, parent: row.parent, scope: row.scope)
                // The selected row's press, as a tap on it dispatches it.
                rows.press(row: lifetime)
            }
        )
    }

    /// Dispatches `press` for a row selected natively.
    func press(row: InstanceLifetime) {
        guard row.isLive else { return }
        dispatch("press", row: row)
    }

    /// Dispatches the list's bindings for `event` with the row's `$item` / `$index` (nothing once
    /// the row's instance ended).
    private func dispatch(_ event: String, row: InstanceLifetime) {
        guard list.element.on[event] != nil else { return }
        let session = list.session
        let key = list.key
        list.startChain { await session.emit(event, from: key, origin: row) }
    }
}

extension EnvironmentValues {
    /// Set inside a rendered `List` for its rows (cleared inside each row).
    @Entry var jsonRenderListRows: ListRows?
    /// Whether the enclosing `List` row is the one highlighted for the list's selection.
    @Entry var jsonRenderListRowIsSelected = false
    /// Set inside a `List` row (a `NavigationLink` row shows a disclosure indicator).
    @Entry var jsonRenderInListRow = false
    /// Inside a `List` row: the row element's path (the row attaches that element's context menu).
    @Entry var jsonRenderListRowPath: InstancePath?
    /// Set inside the sidebar column of a `NavigationSplitView`: a `List` there selects natively.
    @Entry var jsonRenderInSidebar = false
}

/// Makes a rendered element a `List` row: tappable, highlighted when selected, held down
/// (`longPress`), with the row element's `ContextMenu` around the whole row and its swipe buttons
/// (`SwipeActions` children, after the list's Delete on the trailing edge).
struct ListRowModifier: ViewModifier {
    let rows: ListRows
    let key: String
    let item: ItemIdentity?
    let parent: InstancePath
    let scope: RenderPlan.ItemScope?
    @Environment(\.jsonRenderTheme) private var theme
    @State private var gate = LongPressGate()

    func body(content: Content) -> some View {
        let path = parent.appending(key, item: item)
        let row = rows.list.session.lifetime(at: path)
        let value = rows.selectionValue(key: key, item: item, parent: parent, scope: scope)
        let selected = rows.selectedRow == path
        let attachments = InteractionAttachments(at: path, session: rows.list.session)
        if rows.nativeSelection != nil {
            content
                .environment(\.jsonRenderListRowIsSelected, selected)
                .longPressAction(rows.longPressable) { rows.longPress(row: row) }
                .modifier(RowSwipeActions(rows: rows, row: row, path: path, attachments: attachments))
                .modifier(ContextMenuAttachment(menu: attachments.contextMenu, parent: path))
        } else {
            tappableRow(content, row: row, value: value, selected: selected)
                .modifier(RowSwipeActions(rows: rows, row: row, path: path, attachments: attachments))
                .modifier(ContextMenuAttachment(menu: attachments.contextMenu, parent: path))
        }
    }

    private func tappableRow(_ content: Content, row: InstanceLifetime, value: JSONValue, selected: Bool) -> some View {
        // One view either way, so the list's row count stays static.
        ZStack(alignment: .leading) {
            if rows.pressable {
                Button {
                    guard !gate.absorbsTap() else { return }
                    rows.tap(row: row, value: value)
                } label: {
                    content.frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                        .environment(\.jsonRenderListRowIsSelected, selected)
                }
                .buttonStyle(.plain)
            } else {
                content.environment(\.jsonRenderListRowIsSelected, selected)
            }
        }
        .longPressAction(rows.longPressable, gate: gate) { rows.longPress(row: row) }
        .listRowBackground(selected ? theme.colors[.accent].opacity(0.18) : nil)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A row's swipe buttons: on the trailing edge the list's Delete (when it declares `delete`)
/// followed by the row's trailing `SwipeActions` buttons, on the leading edge its leading ones. The
/// first button of an edge is outermost and runs on a full swipe, unless the edge's group sets
/// `allowsFullSwipe` to false. Both edges are always attached (empty when unused), so the row's
/// structure stays the same.
///
/// The group's buttons are plain SwiftUI `Button`s (``AttachedButton``) rather than rendered elements:
/// on iOS a swipe action runs only for a `Button` the list can read directly, not one wrapped in an
/// element's modifiers.
private struct RowSwipeActions: ViewModifier {
    let rows: ListRows
    let row: InstanceLifetime
    let path: InstancePath
    let attachments: InteractionAttachments
    @Environment(\.jsonRenderTheme) private var theme
    @Environment(\.jsonRenderDialogRoot) private var dialogRoot

    func body(content: Content) -> some View {
        let session = rows.list.session
        let trailing = attachments.trailing.map { AttachedButton.items(of: $0.child, in: path, session: session, dialogRoot: dialogRoot) } ?? []
        let leading = attachments.leading.map { AttachedButton.items(of: $0.child, in: path, session: session, dialogRoot: dialogRoot) } ?? []
        content
            .swipeActions(edge: .trailing, allowsFullSwipe: attachments.trailing?.allowsFullSwipe ?? true) {
                if rows.deletable {
                    Button("Delete", systemImage: "trash", role: .destructive) {
                        rows.delete(row: row)
                    }
                }
                ForEach(trailing) { $0.view(theme: theme) }
            }
            .swipeActions(edge: .leading, allowsFullSwipe: attachments.leading?.allowsFullSwipe ?? true) {
                ForEach(leading) { $0.view(theme: theme) }
            }
    }
}

extension ListComponent {
    /// What the list's rows do.
    var rows: ListRows {
        let element = context.element
        let selectable = element.props["selection"] != nil
        let selection = selectable ? context.binding("selection", emitsChange: false) : nil
        var rows = ListRows(
            list: context,
            selection: selection,
            pressable: selectable || element.on["press"] != nil,
            longPressable: element.on["longPress"] != nil,
            deletable: element.on["delete"] != nil,
            memory: memory
        )
        if inSidebar, let selection {
            rows.nativeSelection = rows.nativeSelection(writing: selection)
        }
        if let value = selection?.wrappedValue {
            rows.selectedRow = context.session.selectedListRow(list: context.path, value: value, tapped: memory.tappedPath(in: context.session))

        }
        if element.on["endReached"] != nil {
            let context = context
            rows.endReachedContainer = context.path
            rows.lastRowAppeared = { row in
                context.session.containerEndReached(key: context.key, container: context.lifetime, row: row)
            }
        }
        return rows
    }
}

private struct ListStyleModifier: ViewModifier {
    let style: ListComponent.Style

    func body(content: Content) -> some View {
        switch style {
        case .automatic: content.listStyle(.automatic)
        case .plain: content.listStyle(.plain)
        case .inset: content.listStyle(.inset)
        case .grouped:
            #if os(iOS)
            content.listStyle(.insetGrouped)
            #else
            content.listStyle(.inset)
            #endif
        }
    }
}

/// Pull to refresh (and a "Refresh" accessibility action) when the list declares `refresh`;
/// the refresh indicator stays until the action chain finishes.
private struct ListRefreshModifier: ViewModifier {
    let context: ComponentContext

    func body(content: Content) -> some View {
        if context.element.on["refresh"] != nil {
            let context = context
            let refresh: @MainActor () async -> Void = {
                await DialogOrigin.$current.withValue(context.dialogRoot) {
                    await context.session.emit("refresh", from: context.key, origin: context.lifetime)
                }
            }
            content
                .refreshable { await refresh() }
                .accessibilityAction(named: Text("Refresh")) { Task { await refresh() } }
        } else {
            content
        }
    }
}

/// `LazyVStack` — `spacing`, `alignment` (leading/center/trailing); emits `endReached`. Rows
/// are created as they scroll into view (inside a `ScrollView`).
struct LazyVStackComponent: View {
    let context: ComponentContext
    @Environment(\.jsonRenderTheme) private var theme

    nonisolated static let contract = ComponentContract(
        props: ["spacing": SpacingToken.names, "alignment": HorizontalAlignmentToken.names],
        events: ["endReached"],
        acceptsChildren: true
    )

    var body: some View {
        LazyVStack(
            alignment: context.props.enum("alignment", as: HorizontalAlignmentToken.self)?.alignment ?? .center,
            spacing: context.props.spacing("spacing", theme: theme)
        ) {
            context.children.endReached(context)
        }
    }
}

/// `LazyHStack` — `spacing`, `alignment` (top/center/bottom); emits `endReached`. Items are
/// created as they scroll into view (inside a horizontal `ScrollView`).
struct LazyHStackComponent: View {
    let context: ComponentContext
    @Environment(\.jsonRenderTheme) private var theme

    nonisolated static let contract = ComponentContract(
        props: ["spacing": SpacingToken.names, "alignment": VerticalAlignmentToken.names],
        events: ["endReached"],
        acceptsChildren: true
    )

    var body: some View {
        LazyHStack(
            alignment: context.props.enum("alignment", as: VerticalAlignmentToken.self)?.alignment ?? .center,
            spacing: context.props.spacing("spacing", theme: theme)
        ) {
            context.children.endReached(context)
        }
    }
}

/// `LazyVGrid` — `columns` (fixed count, 1–6) or `minColumnWidth` (adaptive), `spacing`
/// (between rows and columns), `alignment`; emits `endReached`. Cells are created as they
/// scroll into view (inside a `ScrollView`).
struct LazyVGridComponent: View {
    let context: ComponentContext
    @Environment(\.jsonRenderTheme) private var theme

    nonisolated static let contract = ComponentContract(
        props: [
            "columns": [], "minColumnWidth": [], "spacing": SpacingToken.names,
            "alignment": HorizontalAlignmentToken.names,
        ],
        events: ["endReached"],
        acceptsChildren: true
    )

    /// The grid's columns: a fixed count, else adaptive to `minColumnWidth`, else 2.
    static func columns(count: Int?, minWidth: Double?, spacing: CGFloat?) -> [GridItem] {
        if let count {
            return Array(repeating: GridItem(.flexible(), spacing: spacing), count: min(max(count, 1), 6))
        }
        if let minWidth {
            return [GridItem(.adaptive(minimum: CGFloat(min(max(minWidth, 20), 1_000))), spacing: spacing)]
        }
        return Array(repeating: GridItem(.flexible(), spacing: spacing), count: 2)
    }

    var body: some View {
        let props = context.props
        let spacing = props.spacing("spacing", theme: theme)
        LazyVGrid(
            columns: Self.columns(count: props.int("columns"), minWidth: props.double("minColumnWidth"), spacing: spacing),
            alignment: props.enum("alignment", as: HorizontalAlignmentToken.self)?.alignment ?? .center,
            spacing: spacing
        ) {
            context.children.endReached(context)
        }
    }
}

extension ElementChildren {
    /// Runs the container's `endReached` bindings when its last planned child appears: once per
    /// distinct last child (a new item at the end re-arms it), never while the children are cut
    /// off by the render limits, and superseding a chain still running from an earlier run.
    func endReached(_ container: ComponentContext) -> ElementChildren {
        guard container.element.on["endReached"] != nil else { return self }
        var copy = self
        let session = container.session
        let key = container.key
        let lifetime = container.lifetime
        copy.lastChildAppeared = { row in
            session.containerEndReached(key: key, container: lifetime, row: row)
        }
        return copy
    }
}
