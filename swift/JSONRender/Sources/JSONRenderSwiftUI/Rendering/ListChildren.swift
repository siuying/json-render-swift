import SwiftUI

/// The children of a `List` or of a `Section` in one: each visible child but a `Section` is a
/// row of exactly one view, so the list knows its row count without creating the rows and
/// creates them lazily. Hidden rows are left out here rather than drawn empty.
struct ListChildren: View {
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
