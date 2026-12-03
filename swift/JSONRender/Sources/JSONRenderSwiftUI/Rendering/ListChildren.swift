import SwiftUI

/// The children of a `List` or of a `Section` in one: each visible child but a `Section` is a
/// row of exactly one view, so the list knows its row count without creating the rows and
/// creates them lazily. Hidden rows are left out here rather than drawn empty.
struct ListChildren: View {
    let node: PlanNode
    let parent: InstancePath
    let rows: ListRows

    @Environment(FormSession.self) private var session
    @Environment(\.jsonRenderRegistry) private var registry

    /// A visible child, identified by its full path: a `List` flattens the rows of its sections,
    /// so rows of two sections with the same key and item (the same template over arrays sharing
    /// keys) must not share an identity. In a natively selecting list the path is also the row's
    /// tag (macOS lists select by the identity of the `ForEach` element).
    private struct Entry: Identifiable {
        let child: PlannedChild
        let id: InstancePath
    }

    var body: some View {
        let spec = session.spec
        let visible = node.children.filter {
            !$0.isAttachment(in: spec, screenSemantics: registry.hasScreenSemantics || session.hasScreenSemantics) && session.visibleInstance(
                key: $0.key, item: $0.item, scope: $0.scope, itemFilter: $0.itemFilter, parent: parent, readsItem: false
            ) != nil
        }
        let entries = visible.map { Entry(child: $0, id: parent.appending($0.key, item: $0.item)) }
        let isSection = { (child: PlannedChild) in session.spec?.elements[child.key]?.type == "Section" }
        // `endReached` follows the last item row (rows from a repeat; a loading or footer row
        // doesn't count): here, or in the last Section that has item rows; and only while every
        // row of the list, every Section's included, is planned (observed, so a limit change that
        // completes the list re-arms a last row that stays on screen).
        let endsHere = rows.endReachedContainer == parent
        let complete = parent == rows.list.path ? session.collectionIsComplete(parent) : rows.endIsComplete
        let itemRows = visible.filter { $0.item != nil && !isSection($0) }
        let lastSection = endsHere && itemRows.isEmpty
            ? visible.last { section in
                let path = parent.appending(section.key, item: section.item)
                guard isSection(section), let node = session.planNode(at: path) else { return false }
                return session.lastVisibleRow(of: node, parent: path)?.item != nil
            }
            : nil
        let last = endsHere ? itemRows.last ?? (lastSection == nil ? visible.last : nil) : nil
        if visible.contains(where: isSection) {
            ForEach(entries) { entry in
                let child = entry.child
                if isSection(child) {
                    ElementView(child: child, parent: parent)
                        .environment(\.jsonRenderListRows, rows.endingIn(
                            child.id == lastSection?.id ? parent.appending(child.key, item: child.item) : nil,
                            complete: complete
                        ))
                } else if rows.nativeSelection != nil {
                    // A row beside sections is tagged too.
                    row(child, isLast: complete && child.id == last?.id)
                        .tag(Optional(entry.id))
                } else {
                    row(child, isLast: complete && child.id == last?.id)
                }
            }
        } else if rows.nativeSelection != nil {
            ForEach(entries) { entry in
                row(entry.child, isLast: complete && entry.child.id == last?.id)
                    .tag(Optional(entry.id))
            }
        } else {
            ForEach(entries) { entry in
                row(entry.child, isLast: complete && entry.child.id == last?.id)
            }
        }
    }

    private func row(_ child: PlannedChild, isLast: Bool) -> some View {
        let isLast = isLast && !node.isCut
        // The end row's lifetime as of this render: a callback from a row that has since been
        // retired or stopped being the end runs nothing.
        let row = isLast ? session.lifetime(at: parent.appending(child.key, item: child.item)) : nil
        return ListRow(child: child, parent: parent, rows: rows)
            .modifier(EndReachedTrigger(end: row?.id) {
                if let row { rows.lastRowAppeared?(row) }
            })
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
                .environment(\.jsonRenderListRowPath, parent.appending(child.key, item: child.item))
        }
        .environment(\.jsonRenderListRows, nil)
        .environment(\.jsonRenderInListRow, true)
        .modifier(ListRowModifier(rows: rows, key: child.key, item: child.item, parent: parent, scope: child.scope))
    }
}
