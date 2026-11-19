import SwiftUI

/// `List` — `style` (automatic, plain, inset, grouped), `selection` (bindable); emits `press`,
/// `delete`, `refresh` and `endReached` (when its last visible row appears, the last row of its
/// last `Section` when it ends with one).
///
/// Each child is a row, except `Section` children, whose children are rows under a header.
/// Rows are tappable when the list declares `press` or `selection`: a tap stores the row's
/// selection value (its repeat key value, its index without a key, or the element key of a
/// static row) and dispatches `press` with the row's `$item` / `$index`. `delete` adds a
/// swipe action and `refresh` pull to refresh (both also offered as accessibility actions);
/// `endReached` runs when the last row appears (see ``ElementChildren``).
struct ListComponent: View {
    let context: ComponentContext

    enum Style: String, CaseIterable {
        case automatic, plain, inset, grouped
    }

    nonisolated static let contract = ComponentContract(
        props: ["style": Style.names, "selection": []],
        events: ["press", "delete", "refresh", "endReached"],
        acceptsChildren: true,
        bindable: ["selection"]
    )

    var body: some View {
        List {
            context.children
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
    let deletable: Bool
    /// The container (the list, or its last `Section`) whose last visible row runs the list's
    /// `endReached`; `nil` when the list doesn't declare it.
    var endReachedContainer: InstancePath?
    var lastRowAppeared: (@MainActor (_ last: InstancePath.Step, _ count: Int) -> Void)?

    /// The value a row stores in `selection`: its item's repeat key value, its index when the
    /// item has no key, or its element key outside a repeat.
    func selectionValue(key: String, item: ItemIdentity?, parent: InstancePath, scope: RenderPlan.ItemScope?) -> JSONValue {
        switch item {
        case .key(let identity, _)?:
            guard let scope, let parentKey = parent.steps.last?.key,
                  let repeatKey = list.session.spec?.elements[parentKey]?.repeat?.key,
                  let value = list.session.store.value(at: RepeatConfig.join(scope.basePath, JSONPointer.escape(repeatKey)))
            else { return .string(identity) }
            return value
        case .index?:
            return .number(Double(scope?.index ?? 0))
        case nil:
            return .string(key)
        }
    }

    /// These rows with `endReached` following the last visible row of `container` (`nil`: none).
    func endingIn(_ container: InstancePath?) -> ListRows {
        var copy = self
        copy.endReachedContainer = container
        return copy
    }

    func isSelected(_ value: JSONValue) -> Bool {
        guard let current = selection?.wrappedValue, current != .null else { return false }
        return JS.toString(current) == JS.toString(value)
    }

    func tap(row path: InstancePath, value: JSONValue, scope: RenderPlan.ItemScope?) {
        selection?.wrappedValue = value
        dispatch("press", row: path, scope: scope)
    }

    func delete(row path: InstancePath, scope: RenderPlan.ItemScope?) {
        dispatch("delete", row: path, scope: scope)
    }

    /// Dispatches the list's bindings for `event` with the row's `$item` / `$index`.
    private func dispatch(_ event: String, row path: InstancePath, scope: RenderPlan.ItemScope?) {
        guard list.element.on[event] != nil else { return }
        let session = list.session
        let key = list.key
        Task { await session.emit(event, from: key, at: path, itemScope: scope) }
    }
}

extension EnvironmentValues {
    /// Set inside a rendered `List` for its rows (cleared inside each row).
    @Entry var jsonRenderListRows: ListRows?
}

/// Makes a rendered element a `List` row: tappable, highlighted when selected, deletable.
struct ListRowModifier: ViewModifier {
    let rows: ListRows
    let key: String
    let item: ItemIdentity?
    let parent: InstancePath
    let scope: RenderPlan.ItemScope?
    @Environment(\.jsonRenderTheme) private var theme

    func body(content: Content) -> some View {
        let path = parent.appending(key, item: item)
        let value = rows.selectionValue(key: key, item: item, parent: parent, scope: scope)
        let selected = rows.isSelected(value)
        // One view either way, so the list's row count stays static.
        ZStack(alignment: .leading) {
            if rows.pressable {
                Button {
                    rows.tap(row: path, value: value, scope: scope)
                } label: {
                    content.frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                }
                .buttonStyle(.plain)
            } else {
                content
            }
        }
        .listRowBackground(selected ? theme.colors[.accent].opacity(0.18) : nil)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            if rows.deletable {
                Button("Delete", systemImage: "trash", role: .destructive) {
                    rows.delete(row: path, scope: scope)
                }
            }
        }
    }
}

extension ListComponent {
    /// What the list's rows do.
    var rows: ListRows {
        let element = context.element
        let selectable = element.props["selection"] != nil
        var rows = ListRows(
            list: context,
            selection: selectable ? context.binding("selection", emitsChange: false) : nil,
            pressable: selectable || element.on["press"] != nil,
            deletable: element.on["delete"] != nil
        )
        if element.on["endReached"] != nil {
            let context = context
            rows.endReachedContainer = context.path
            rows.lastRowAppeared = { last, count in
                context.session.containerEndReached(
                    key: context.key, at: context.path, itemScope: context.itemScope, last: last, count: count
                )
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
                await context.session.emit("refresh", from: context.key, at: context.path, itemScope: context.itemScope)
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
        let path = container.path
        let itemScope = container.itemScope
        copy.lastChildAppeared = { last, count in
            session.containerEndReached(key: key, at: path, itemScope: itemScope, last: last, count: count)
        }
        return copy
    }
}
