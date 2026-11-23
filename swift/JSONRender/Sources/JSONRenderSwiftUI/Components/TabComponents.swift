import SwiftUI

/// `TabView` — `selection` (bindable: the `value` of the selected `Tab`). Each `Tab` child is a
/// tab; other children are ignored. Every tab stays planned, so a tab's unbound values, errors and
/// running chains survive switching tabs, though SwiftUI only shows one. A tab bar on iOS, the
/// platform's tab style on macOS. Selecting a tab (tapping it, or the `selectTab` action) writes
/// `selection`.
struct TabViewComponent: View {
    let context: ComponentContext

    nonisolated static let contract = ComponentContract(props: ["selection": []], acceptsChildren: true, bindable: ["selection"])

    var body: some View {
        let session = context.session
        let path = context.path
        let selection = context.binding("selection", emitsChange: false)
        // Observed, so the tab view follows its selection; which tab it names is the session's call.
        let _ = selection.wrappedValue
        // The session decides which tabs show without observing state: observe the visibility of
        // every planned tab, so a tab that appears (or goes) re-renders the tab view.
        let _ = observeTabVisibility()
        let shown = session.shownTabs(at: path)
        let tabs = shown.visible.compactMap(entry)
        let values = tabs.map(\.value)
        let current = shown.shown.flatMap { step in tabs.first { $0.child.id == step } }.map { JS.toString($0.value) } ?? ""
        TabView(selection: Binding<String>(
            get: { current },
            set: { new in
                // Only a tab that shows can be selected (the same tabs the session shows).
                guard let value = values.first(where: { JS.toString($0) == new }) else { return }
                selection.wrappedValue = value
            }
        )) {
            ForEach(tabs, id: \.child.id) { tab in
                Tab(value: JS.toString(tab.value)) {
                    ElementView(child: tab.child, parent: path)
                        .modifier(ScreenEnvironment())
                        .environment(session)
                } label: {
                    if let systemImage = tab.props.string("systemImage") {
                        Label(tab.props.string("title") ?? "", systemImage: systemImage)
                    } else {
                        Text(tab.props.string("title") ?? "")
                    }
                }
                .badge(tab.badge)
            }
        }
    }

    /// One visible `Tab` child with its resolved props.
    private struct TabEntry {
        let child: PlannedChild
        let props: Props
        let value: JSONValue

        var badge: Text? {
            switch props["badge"] {
            case .number(let count)?: count == 0 ? nil : Text(JS.toString(.number(count)))
            case .string(let label)?: label.isEmpty ? nil : Text(label)
            default: nil
            }
        }
    }

    /// Reads the visibility of every planned `Tab` child, hidden ones included, observing what it
    /// depends on.
    private func observeTabVisibility() -> Int {
        let session = context.session
        let path = context.path
        let spec = session.spec
        var visible = 0
        for child in session.planNode(at: path)?.children ?? [] where spec?.elements[child.key]?.type == NavigationElements.tab {
            if session.visibleInstance(
                key: child.key, item: child.item, scope: child.scope, itemFilter: child.itemFilter, parent: path, readsItem: false
            ) != nil { visible += 1 }
        }
        return visible
    }

    /// The tab the session shows at `step`, with its props resolved (observing what they read).
    private func entry(_ step: InstancePath.Step) -> TabEntry? {
        let session = context.session
        let path = context.path
        guard let child = session.planNode(at: path)?.children.first(where: { $0.id == step }),
              let visible = session.visibleInstance(
                  key: child.key, item: child.item, scope: child.scope, itemFilter: child.itemFilter, parent: path
              ), visible.element.type == NavigationElements.tab else { return nil }
        let props = Props(Expressions.resolveProps(visible.element.props, state: session.store, scope: visible.repeatScope))
        return TabEntry(child: child, props: props, value: NavigationElements.tabValue(key: child.key, element: visible.element))
    }
}

/// `Tab` — `title`, `systemImage`, `badge` (a count or short text), `value` (what `selection`
/// stores; the element key by default). One tab of its `TabView`; its children are the tab's
/// content, usually a `NavigationStack` with its own path.
struct TabComponent: View {
    let context: ComponentContext

    nonisolated static let contract = ComponentContract(
        props: ["title": [], "systemImage": [], "badge": [], "value": []],
        acceptsChildren: true
    )

    var body: some View {
        context.children
    }
}
