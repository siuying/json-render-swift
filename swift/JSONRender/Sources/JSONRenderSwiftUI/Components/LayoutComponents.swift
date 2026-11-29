import SwiftUI

/// `ScrollView` — `axis` (vertical/horizontal), `spacing`, `showsIndicators`. Children are
/// stacked along the axis.
struct ScrollViewComponent: View {
    let context: ComponentContext
    @Environment(\.jsonRenderTheme) private var theme

    private enum Axis: String, CaseIterable {
        case vertical, horizontal
    }

    nonisolated static let contract = ComponentContract(
        props: ["axis": Axis.names, "spacing": SpacingToken.names, "showsIndicators": []],
        acceptsChildren: true
    )

    var body: some View {
        let props = context.props
        let spacing = props.spacing("spacing", theme: theme)
        let horizontal = props.enum("axis", as: Axis.self) == .horizontal
        ScrollView(horizontal ? .horizontal : .vertical, showsIndicators: props.bool("showsIndicators") ?? true) {
            if horizontal {
                HStack(alignment: .top, spacing: spacing) { context.children }
            } else {
                VStack(spacing: spacing) { context.children }
            }
        }
    }
}

/// `ZStack` — `alignment`. The first child is at the back.
struct ZStackComponent: View {
    let context: ComponentContext

    nonisolated static let contract = ComponentContract(props: ["alignment": AlignmentToken.names], acceptsChildren: true)

    var body: some View {
        ZStack(alignment: context.props.enum("alignment", as: AlignmentToken.self)?.alignment ?? .center) {
            context.children
        }
    }
}

/// `Grid` — `horizontalSpacing`, `verticalSpacing`, `alignment`. `GridRow` children line their
/// cells up in columns; any other child spans the full width.
struct GridComponent: View {
    let context: ComponentContext
    @Environment(\.jsonRenderTheme) private var theme

    nonisolated static let contract = ComponentContract(
        props: [
            "horizontalSpacing": SpacingToken.names, "verticalSpacing": SpacingToken.names,
            "alignment": AlignmentToken.names,
        ],
        acceptsChildren: true
    )

    var body: some View {
        let props = context.props
        Grid(
            alignment: props.enum("alignment", as: AlignmentToken.self)?.alignment ?? .center,
            horizontalSpacing: props.spacing("horizontalSpacing", theme: theme),
            verticalSpacing: props.spacing("verticalSpacing", theme: theme)
        ) {
            context.children
        }
    }
}

/// `GridRow` — `alignment` (top/center/bottom). Each child is a cell. Outside a `Grid` it lays
/// its cells out like an `HStack`.
struct GridRowComponent: View {
    let context: ComponentContext

    nonisolated static let contract = ComponentContract(
        props: ["alignment": VerticalAlignmentToken.names], acceptsChildren: true
    )

    var body: some View {
        GridRow(alignment: context.props.enum("alignment", as: VerticalAlignmentToken.self)?.alignment) {
            context.children
        }
    }
}

/// `Spacer` — `minLength`.
struct SpacerComponent: View {
    let context: ComponentContext
    @Environment(\.jsonRenderTheme) private var theme

    nonisolated static let contract = ComponentContract(props: ["minLength": SpacingToken.names])

    var body: some View {
        Spacer(minLength: context.props.spacing("minLength", theme: theme).map { max(0, $0) })
    }
}

/// `Card` — `spacing`, `alignment`; emits `press` and `longPress` (held down). Its children stack vertically and fill the
/// available width on a rounded surface. It applies the style modifiers itself, with md
/// padding, a `surface` background and an `lg` corner radius by default, so that with `press`
/// the whole card, padding included, is one tappable button.
struct CardComponent: View {
    let context: ComponentContext
    @Environment(\.jsonRenderTheme) private var theme
    @State private var gate = LongPressGate()

    nonisolated static let contract = ComponentContract(
        props: ["spacing": SpacingToken.names, "alignment": HorizontalAlignmentToken.names],
        events: ["press", "longPress"],
        acceptsChildren: true
    )

    /// Style modifier values the card uses when the element leaves them unset.
    nonisolated static let styleDefaults: [String: JSONValue] = ["padding": "md", "background": "surface", "cornerRadius": "lg"]

    var body: some View {
        let props = context.props
        let alignment = props.enum("alignment", as: HorizontalAlignmentToken.self) ?? .leading
        let content = VStack(alignment: alignment.alignment, spacing: props.spacing("spacing", theme: theme) ?? theme.spacing[.sm]) {
            context.children
        }
        .frame(maxWidth: .infinity, alignment: Alignment(horizontal: alignment.alignment, vertical: .center))
        .modifier(context.styleModifier(defaults: Self.styleDefaults))

        let longPress = context.element.on["longPress"] != nil
        if context.element.on["press"] != nil {
            Button {
                guard !gate.absorbsTap() else { return }
                context.emit("press")
            } label: {
                content.contentShape(.rect)
            }
            .buttonStyle(.plain)
            .longPressAction(longPress, gate: gate) { context.emit("longPress") }
        } else if longPress {
            // One accessibility element, like a tappable card, so the action has a node to live on.
            content
                .contentShape(.rect)
                .accessibilityElement(children: .combine)
                .modifier(LongPressAction(gate: nil) { context.emit("longPress") })
        } else {
            content
        }
    }
}

/// `DisclosureGroup` — `label`, `isExpanded` (bindable). Collapsed unless `isExpanded` is true.
struct DisclosureGroupComponent: View {
    let context: ComponentContext

    nonisolated static let contract = ComponentContract(
        props: ["label": [], "isExpanded": []], acceptsChildren: true, bindable: ["isExpanded"]
    )

    var body: some View {
        let value = context.binding("isExpanded", emitsChange: false)
        DisclosureGroup(
            context.props.string("label") ?? "",
            isExpanded: Binding(get: { value.wrappedValue == .bool(true) }, set: { value.wrappedValue = .bool($0) })
        ) {
            context.children
        }
    }
}
