import SwiftUI

/// `List` — `style` (automatic, plain, inset, grouped), `selection` (bindable); emits `press`,
/// `delete`, `refresh` and `endReached` (when its last visible row appears, the last row of its
/// last `Section` when it ends with one).
///
/// Each child is a row, except `Section` children, whose children are rows under a header.
/// Rows are tappable when the list declares `press` or `selection`: a tap stores the row's
/// selection value (its repeat key value, its index without a key, or the element key of a
/// static row) and dispatches `press` with the row's `$item` / `$index`. At most one row is
/// highlighted for the stored value (``FormSession/selectedListRow(list:value:tapped:)``). `delete` adds a
/// swipe action and `refresh` pull to refresh (both also offered as accessibility actions);
/// `endReached` runs when the last row appears (see ``ElementChildren``).
struct ListComponent: View {
    let context: ComponentContext
    @State private var memory = ListSelectionMemory()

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
    /// The one row highlighted for the stored selection.
    var selectedRow: InstancePath?
    /// Remembers the row the user tapped, to tell rows with the same selection value apart.
    var memory: ListSelectionMemory?
    /// The container (the list, or its last `Section`) whose last visible row runs the list's
    /// `endReached`; `nil` when the list doesn't declare it.
    var endReachedContainer: InstancePath?
    var lastRowAppeared: (@MainActor (_ last: InstancePath, _ count: Int) -> Void)?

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

    /// These rows with `endReached` following the last visible row of `container` (`nil`: none).
    func endingIn(_ container: InstancePath?) -> ListRows {
        var copy = self
        copy.endReachedContainer = container
        return copy
    }

    func tap(row: InstanceLifetime, value: JSONValue) {
        guard row.isLive else { return }
        memory?.tapped = row.path
        selection?.wrappedValue = value
        dispatch("press", row: row)
    }

    func delete(row: InstanceLifetime) {
        dispatch("delete", row: row)
    }

    /// Dispatches the list's bindings for `event` with the row's `$item` / `$index` (nothing once
    /// the row's instance ended).
    private func dispatch(_ event: String, row: InstanceLifetime) {
        guard list.element.on[event] != nil else { return }
        let session = list.session
        let key = list.key
        Task { await session.emit(event, from: key, origin: row) }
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
        let row = rows.list.session.lifetime(at: path)
        let value = rows.selectionValue(key: key, item: item, parent: parent, scope: scope)
        let selected = rows.selectedRow == path
        // One view either way, so the list's row count stays static.
        ZStack(alignment: .leading) {
            if rows.pressable {
                Button {
                    rows.tap(row: row, value: value)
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
                    rows.delete(row: row)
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
        let selection = selectable ? context.binding("selection", emitsChange: false) : nil
        var rows = ListRows(
            list: context,
            selection: selection,
            pressable: selectable || element.on["press"] != nil,
            deletable: element.on["delete"] != nil,
            memory: memory
        )
        if let value = selection?.wrappedValue {
            rows.selectedRow = context.session.selectedListRow(list: context.path, value: value, tapped: memory.tapped)
        }
        if element.on["endReached"] != nil {
            let context = context
            rows.endReachedContainer = context.path
            rows.lastRowAppeared = { last, count in
                context.session.containerEndReached(key: context.key, container: context.lifetime, last: last, count: count)
            }
        }
        return rows
    }
}

/// The row of a `List` the user last tapped.
@MainActor
@Observable
final class ListSelectionMemory {
    var tapped: InstancePath?
}

extension FormSession {
    /// The one row of the `List` at `list` that `value` selects, among its visible rows (its
    /// children and the children of its `Section`s): rows whose selection value equals `value`
    /// exactly (`1` is not `"1"`), else, when none does, rows whose value converts to the same
    /// string (`"7"` selects a row keyed `7`). Of several, the one the user last tapped
    /// (`tapped`), else the first in list order. `nil` for `null` or no match.
    func selectedListRow(list: InstancePath, value: JSONValue, tapped: InstancePath?) -> InstancePath? {
        guard value != .null, let node = planNode(at: list) else { return nil }
        let text = JS.toString(value)
        let repeatKey = { (parent: InstancePath) in parent.steps.last.flatMap { self.spec?.elements[$0.key]?.repeat?.key } }
        var exact: [InstancePath] = []
        var loose: [InstancePath] = []
        func consider(_ child: PlannedChild, in parent: InstancePath) {
            // Compare the row's identity as text first, so only candidates read state.
            let identity: String
            switch child.item {
            case .key(let key, _)?: identity = key
            case .index?: identity = String(child.scope?.index ?? 0)
            case nil: identity = child.key
            }
            guard identity == text, visibleInstance(
                key: child.key, item: child.item, scope: child.scope, itemFilter: child.itemFilter, parent: parent, readsItem: false
            ) != nil else { return }
            let path = parent.appending(child.key, item: child.item)
            let own = ListRows.selectionValue(item: child.item, key: child.key, scope: child.scope, repeatKey: repeatKey(parent), store: store)
            if own == value { exact.append(path) } else { loose.append(path) }
        }
        for child in node.children {
            if spec?.elements[child.key]?.type == "Section" {
                let section = list.appending(child.key, item: child.item)
                guard visibleInstance(
                    key: child.key, item: child.item, scope: child.scope, itemFilter: child.itemFilter, parent: list,
                    readsItem: false
                ) != nil else { continue }
                for row in planNode(at: section)?.children ?? [] { consider(row, in: section) }
            } else {
                consider(child, in: list)
            }
        }
        let candidates = exact.isEmpty ? loose : exact
        if let tapped, candidates.contains(tapped) { return tapped }
        return candidates.first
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
                await context.session.emit("refresh", from: context.key, origin: context.lifetime)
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
        copy.lastChildAppeared = { last, count in
            session.containerEndReached(key: key, container: lifetime, last: last, count: count)
        }
        return copy
    }
}
