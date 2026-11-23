import Observation

/// The row of a `List` the user last tapped.
@MainActor
@Observable
final class ListSelectionMemory {
    /// The tapped row's lifetime: a later row at the same path is not the row the user tapped.
    var tapped: InstanceLifetime?

    /// The tapped row's path while its lifetime lives.
    var tappedPath: InstancePath? {
        guard let tapped, tapped.isLive else { return nil }
        return tapped.path
    }

    /// The tapped row's path while its lifetime lives in `session`: a list view given another
    /// session (SwiftUI keeps its state) forgets the row tapped in the previous one.
    func tappedPath(in session: FormSession) -> InstancePath? {
        guard let tapped, tapped.isLive, session.localValues.live(tapped.id) === tapped else { return nil }
        return tapped.path
    }
}


extension FormSession {
    /// The planned row of the `List` at `list` whose path is `path`: a visible child of the list
    /// (not a `Section`) or of one of its visible `Section`s; `nil` for anything else.
    func listRow(at path: InstancePath, of list: InstancePath) -> (key: String, item: ItemIdentity?, parent: InstancePath, scope: RenderPlan.ItemScope?)? {
        guard path.count > list.count, let step = path.steps.last else { return nil }
        let parent = InstancePath(scope: path.scope, steps: Array(path.steps.dropLast()))
        guard parent == list || (parent.count == list.count + 1 && Array(parent.steps.prefix(list.count)) == list.steps
                                    && spec?.elements[parent.steps.last?.key ?? ""]?.type == "Section"),
              spec?.elements[step.key]?.type != "Section",
              let child = planNode(at: parent)?.children.first(where: { $0.id == step }),
              visibleInstance(key: child.key, item: child.item, scope: child.scope, itemFilter: child.itemFilter, parent: parent, readsItem: false) != nil
        else { return nil }
        return (child.key, child.item, parent, child.scope)
    }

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
