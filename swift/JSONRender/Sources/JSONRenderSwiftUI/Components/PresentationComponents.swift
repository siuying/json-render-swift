import SwiftUI

/// `Sheet` — `isPresented` (bindable), `item` (bindable: presented while not `null`), `title`,
/// `titleDisplayMode`, `detents` (medium, large; iOS), `style` (sheet, fullScreenCover on iOS,
/// popover). Presents its children as a screen of their own, with its title and its `ToolbarItem`
/// children in the toolbar. It is attached to its parent element rather than laid out: put it next
/// to the content that presents it. Its children are planned only while it is presented, so
/// dismissing it (a swipe, `dismiss`, a write to `isPresented`) ends what they held: unbound
/// values, errors and chains still running from them.
struct SheetComponent: View {
    let context: ComponentContext

    nonisolated static let contract = ComponentContract(
        props: [
            "isPresented": [], "item": [], "title": [], "titleDisplayMode": TitleDisplayMode.names,
            "detents": [], "style": Style.names,
        ],
        acceptsChildren: true,
        bindable: ["isPresented", "item"]
    )

    enum Style: String, CaseIterable {
        case sheet, fullScreenCover, popover
    }

    enum Detent: String, CaseIterable {
        case medium, large
    }

    var body: some View {
        let props = context.props
        let presented = NavigationElements.isPresented(props["isPresented"]) || NavigationElements.isPresented(props["item"])
        let context = context
        let isPresented = Binding<Bool>(
            get: { presented },
            set: { if !$0 { Self.dismiss(context) } }
        )
        let detents = (props.array("detents") ?? []).compactMap { $0.stringValue.flatMap(Detent.init(rawValue:)) }
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .modifier(PresentationModifier(
                style: props.enum("style", as: Style.self) ?? .sheet, isPresented: isPresented,
                content: SheetContent(context: context, title: ScreenTitle(props: props), detents: detents)
            ))
    }

    /// The system dismissed the sheet: writes `false` to a bound `isPresented` and `null` to a
    /// bound `item`, as the sheet's handle.
    static func dismiss(_ context: ComponentContext) {
        if context.element.props["isPresented"].map(isBinding) == true {
            context.binding("isPresented", emitsChange: false).wrappedValue = .bool(false)
        }
        if context.element.props["item"].map(isBinding) == true {
            context.binding("item", emitsChange: false).wrappedValue = .null
        }
    }

    private static func isBinding(_ value: JSONValue) -> Bool {
        value["$bindState"] != nil || value["$bindItem"] != nil
    }
}

/// The sheet's content: its in-place children in a navigation of their own (unless one of them is
/// a `NavigationStack`), with its title, toolbar and detents.
private struct SheetContent: View {
    let context: ComponentContext
    let title: ScreenTitle
    let detents: [SheetComponent.Detent]

    var body: some View {
        let session = context.session
        let path = context.path
        let spec = session.spec
        let children = session.planNode(at: path).map { ChildSelection.inPlace.children(of: $0, spec: spec) } ?? []
        let ownsNavigation = children.contains { spec?.elements[$0.key]?.type == NavigationElements.stack }
        let items = session.planNode(at: path)?.children.filter { spec?.elements[$0.key]?.type == NavigationElements.toolbarItem } ?? []
        let content = ElementChildren(keys: context.children.keys, parent: path)
            .modifier(title)
            .toolbar { ToolbarItems(items: items, parent: path, spec: spec) }
        Group {
            if ownsNavigation {
                content
            } else {
                NavigationStack { content }
            }
        }
        .modifier(ScreenEnvironment())
        .modifier(DetentsModifier(detents: detents))
        .environment(session)
    }
}

private struct PresentationModifier<Presented: View>: ViewModifier {
    let style: SheetComponent.Style
    let isPresented: Binding<Bool>
    let content: Presented

    func body(content anchor: Content) -> some View {
        switch style {
        case .sheet:
            anchor.sheet(isPresented: isPresented) { content }
        case .fullScreenCover:
            #if os(iOS)
            anchor.fullScreenCover(isPresented: isPresented) { content }
            #else
            anchor.sheet(isPresented: isPresented) { content }
            #endif
        case .popover:
            anchor.popover(isPresented: isPresented) { content }
        }
    }
}

private struct DetentsModifier: ViewModifier {
    let detents: [SheetComponent.Detent]

    func body(content: Content) -> some View {
        #if os(iOS)
        if detents.isEmpty {
            content
        } else {
            content.presentationDetents(Set(detents.map { $0 == .medium ? PresentationDetent.medium : .large }))
        }
        #else
        content
        #endif
    }
}

/// `ToolbarItem` — `placement` (automatic, leading, trailing, principal, bottom, cancellation,
/// confirmation). Its children (a `Button` or a `Menu`) go in the toolbar of the screen its parent
/// is on, at `placement`, rather than in the parent's layout.
struct ToolbarItemComponent: View {
    let context: ComponentContext

    nonisolated static let contract = ComponentContract(props: ["placement": Placement.names], acceptsChildren: true)

    enum Placement: String, CaseIterable {
        case automatic, leading, trailing, principal, bottom, cancellation, confirmation
    }

    var body: some View {
        HStack(spacing: 8) { context.children }
    }

    /// The SwiftUI placement for a `placement` value.
    static func placement(_ value: String?) -> ToolbarItemPlacement {
        switch value.flatMap(Placement.init(rawValue:)) {
        case .leading?:
            #if os(iOS)
            .topBarLeading
            #else
            .navigation
            #endif
        case .trailing?:
            #if os(iOS)
            .topBarTrailing
            #else
            .primaryAction
            #endif
        case .principal?: .principal
        case .bottom?:
            #if os(iOS)
            .bottomBar
            #else
            .automatic
            #endif
        case .cancellation?: .cancellationAction
        case .confirmation?: .confirmationAction
        case .automatic?, nil: .automatic
        }
    }
}

/// `Menu` — `label`, `systemImage`. A button that shows its children (`Button`s, `Divider`s) as a
/// menu, e.g. in a `ToolbarItem`.
struct MenuComponent: View {
    let context: ComponentContext

    nonisolated static let contract = ComponentContract(props: ["label": [], "systemImage": []], acceptsChildren: true)

    var body: some View {
        let label = context.props.string("label") ?? ""
        Menu {
            context.children
        } label: {
            if let systemImage = context.props.string("systemImage") {
                Label(label, systemImage: systemImage)
            } else {
                Text(label)
            }
        }
    }
}
