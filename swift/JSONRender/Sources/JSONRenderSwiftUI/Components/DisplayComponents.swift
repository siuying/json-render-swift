import SwiftUI

/// Text styles (`Text.style`, and `Markdown`, `Label` and `Icon` sizes).
enum TextStyleToken: String, CaseIterable {
    case largeTitle, title, title2, headline, subheadline, body, callout, caption, footnote

    var font: Font {
        switch self {
        case .largeTitle: .largeTitle
        case .title: .title
        case .title2: .title2
        case .headline: .headline
        case .subheadline: .subheadline
        case .body: .body
        case .callout: .callout
        case .caption: .caption
        case .footnote: .footnote
        }
    }
}

/// Forms `Text.color` values.
private enum TextColor: String, CaseIterable {
    case primary, secondary, accent, red, orange, green, blue

    var style: AnyShapeStyle {
        switch self {
        case .primary: AnyShapeStyle(.primary)
        case .secondary: AnyShapeStyle(.secondary)
        case .accent: AnyShapeStyle(.tint)
        case .red: AnyShapeStyle(.red)
        case .orange: AnyShapeStyle(.orange)
        case .green: AnyShapeStyle(.green)
        case .blue: AnyShapeStyle(.blue)
        }
    }
}

/// Screen `Text.weight` values.
private enum FontWeightToken: String, CaseIterable {
    case regular, medium, semibold, bold

    var weight: Font.Weight {
        switch self {
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        }
    }
}

/// `Text` — `content`, `style`, plus `color` (forms; `.primary` when unset) or `weight`,
/// `alignment`, `lineLimit`, `contentTransition` (screens, where the text inherits the foreground style, e.g. from a
/// `foreground` modifier).
struct TextComponent: View {
    let context: ComponentContext
    let variant: CatalogVariant

    nonisolated static let formsContract = ComponentContract(props: [
        "content": [], "style": TextStyleToken.names, "color": TextColor.names,
    ])
    nonisolated static let screenContract = formsContract.removing("color").adding([
        "weight": FontWeightToken.names, "alignment": HorizontalAlignmentToken.names, "lineLimit": [],
        "contentTransition": ["numericText"],
    ])

    var body: some View {
        let props = context.props
        let text = Text(props.string("content") ?? "").font(props.enum("style", as: TextStyleToken.self)?.font)
        switch variant {
        case .forms:
            text.foregroundStyle((props.enum("color", as: TextColor.self) ?? .primary).style)
        case .screen:
            text
                .fontWeight(props.enum("weight", as: FontWeightToken.self)?.weight)
                .modifier(TextLayout(
                    alignment: props.enum("alignment", as: HorizontalAlignmentToken.self)?.textAlignment,
                    lineLimit: props.int("lineLimit")
                ))
                .modifier(Self.numericTransition(props))
        }
    }
}

extension TextComponent {
    /// `contentTransition`, with the content's number when it resolves to one (a `$state` bound
    /// to a number); only read when the prop is set.
    static func numericTransition(_ props: Props) -> NumericTextTransition {
        guard props.string("contentTransition") == "numericText" else { return NumericTextTransition(isEnabled: false, value: nil) }
        if case .number(let value)? = props.values["content"], value.isFinite {
            return NumericTextTransition(isEnabled: true, value: value)
        }
        return NumericTextTransition(isEnabled: true, value: nil)
    }
}

/// Text alignment and line limit, applied only when set so inherited values are kept.
private struct TextLayout: ViewModifier {
    let alignment: TextAlignment?
    let lineLimit: Int?

    func body(content: Content) -> some View {
        let lineLimit = lineLimit.flatMap { $0 > 0 ? $0 : nil }
        switch (alignment, lineLimit) {
        case let (alignment?, lineLimit?): content.multilineTextAlignment(alignment).lineLimit(lineLimit)
        case let (alignment?, nil): content.multilineTextAlignment(alignment)
        case let (nil, lineLimit?): content.lineLimit(lineLimit)
        case (nil, nil): content
        }
    }
}

/// `LabeledContent` — `label`, `value`.
struct LabeledContentComponent: View {
    let context: ComponentContext

    nonisolated static let contract = ComponentContract(props: ["label": [], "value": []])

    var body: some View {
        LabeledContent(context.props.string("label") ?? "", value: context.props.string("value") ?? "")
    }
}

/// `Divider`.
struct DividerComponent: View {
    nonisolated static let contract = ComponentContract(props: [:])

    var body: some View { Divider() }
}

/// `Button` — `label`, `systemImage`, `role`, `style`, `disabled`, plus `fullWidth` and `tint` (a
/// colour token: the button's tint, a swipe button's background) in screens; emits `press`, and in
/// screens `longPress` (held down; the tap that ends the hold runs nothing). Disabled with a
/// spinner while one of its `press` host actions is running.
struct ButtonComponent: View {
    let context: ComponentContext
    let variant: CatalogVariant
    @Environment(\.jsonRenderTheme) private var theme
    @State private var gate = LongPressGate()

    nonisolated static let formsContract = ComponentContract(
        props: ["label": [], "systemImage": [], "role": Role.names, "style": Style.names, "disabled": []],
        events: ["press"]
    )
    nonisolated static let screenContract = ComponentContract(
        props: formsContract.adding(["fullWidth": [], "tint": ColorToken.names]).props,
        events: formsContract.events.union(["longPress"])
    )

    private enum Role: String, CaseIterable {
        case cancel, destructive
    }

    enum Style: String, CaseIterable {
        case automatic, borderedProminent, bordered, borderless, plain
    }

    var body: some View {
        let props = context.props
        let label = props.string("label") ?? ""
        Button(role: role) {
            guard !gate.absorbsTap() else { return }
            context.emit("press")
        } label: {
            let content = HStack(spacing: 8) {
                if isRunning { ProgressView() }
                if let systemImage = props.string("systemImage") {
                    Label(label, systemImage: systemImage)
                } else {
                    Text(label)
                }
            }
            switch variant {
            case .forms: content
            case .screen: content.frame(maxWidth: props.bool("fullWidth") == true ? .infinity : nil)
            }
        }
        .modifier(ButtonStyleModifier(style: props.enum("style")))
        .modifier(OptionalTint(color: variant == .screen ? props.enum("tint", as: ColorToken.self).map { theme.colors[$0] } : nil))
        .disabled(props.bool("disabled") == true || isRunning)
        .longPressAction(variant == .screen && context.element.on["longPress"] != nil, gate: gate) {
            context.emit("longPress")
        }
    }

    private var role: ButtonRole? {
        switch context.props.enum("role", as: Role.self) {
        case .cancel?: .cancel
        case .destructive?: .destructive
        case nil: nil
        }
    }

    private var isRunning: Bool {
        Self.isRunning(context.element, in: context.session)
    }

    /// Whether one of the button's `press` host actions is running (it is disabled meanwhile).
    @MainActor
    static func isRunning(_ element: Element, in session: FormSession) -> Bool {
        let actions = element.on["press"]?.map(\.action) ?? []
        return actions.contains { session.runningActions.contains($0) }
    }
}

private struct ButtonStyleModifier: ViewModifier {
    let style: ButtonComponent.Style?

    func body(content: Content) -> some View {
        switch style {
        case .borderedProminent?: content.buttonStyle(.borderedProminent)
        case .bordered?: content.buttonStyle(.bordered)
        case .borderless?: content.buttonStyle(.borderless)
        case .plain?: content.buttonStyle(.plain)
        case .automatic?, nil: content.buttonStyle(.automatic)
        }
    }
}
