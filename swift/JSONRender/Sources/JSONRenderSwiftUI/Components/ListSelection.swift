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
