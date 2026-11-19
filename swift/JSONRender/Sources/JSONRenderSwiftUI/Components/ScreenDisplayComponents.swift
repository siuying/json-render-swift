import SwiftUI

/// `Markdown` — `content`, `style`. Inline Markdown (emphasis, code, strikethrough, links) with
/// line breaks kept. Tapping a link runs the spec's `openURL` action, so a host `openURL`
/// handler or ``FormSession/urlOpener`` decides what opens.
struct MarkdownComponent: View {
    let context: ComponentContext

    nonisolated static let contract = ComponentContract(props: ["content": [], "style": TextStyleToken.names])

    var body: some View {
        Text(Self.attributed(context.props.string("content") ?? ""))
            .font(context.props.enum("style", as: TextStyleToken.self)?.font)
            .environment(\.openURL, Self.linkAction(session: context.session))
    }

    /// Opens tapped links through the session's `openURL` action instead of the system.
    static func linkAction(session: FormSession) -> OpenURLAction {
        OpenURLAction { url in
            Task { await session.perform("openURL", params: ["url": .string(url.absoluteString)]) }
            return .handled
        }
    }

    /// Parsed inline Markdown; text that fails to parse is shown verbatim.
    static func attributed(_ markdown: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: markdown, options: options)) ?? AttributedString(markdown)
    }
}

/// `Label` — `title`, `systemImage`, `style`.
struct LabelComponent: View {
    let context: ComponentContext

    nonisolated static let contract = ComponentContract(props: ["title": [], "systemImage": [], "style": TextStyleToken.names])

    var body: some View {
        let props = context.props
        Label {
            Text(props.string("title") ?? "")
        } icon: {
            SymbolImage(name: props.string("systemImage"))
        }
        .font(props.enum("style", as: TextStyleToken.self)?.font)
    }
}

/// `Icon` — `name` (SF Symbol), `style`.
struct IconComponent: View {
    let context: ComponentContext

    nonisolated static let contract = ComponentContract(props: ["name": [], "style": TextStyleToken.names])

    var body: some View {
        SymbolImage(name: context.props.string("name"))
            .font(context.props.enum("style", as: TextStyleToken.self)?.font)
    }
}

/// `Badge` — `label`, `tone` (colour token, default accent): a small tinted capsule.
struct BadgeComponent: View {
    let context: ComponentContext
    @Environment(\.jsonRenderTheme) private var theme

    nonisolated static let contract = ComponentContract(props: ["label": [], "tone": ColorToken.names])

    var body: some View {
        let tone = theme.colors[context.props.enum("tone", as: ColorToken.self) ?? .accent]
        Text(context.props.string("label") ?? "")
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, theme.spacing[.sm])
            .padding(.vertical, theme.spacing[.xs] / 2)
            .foregroundStyle(tone)
            .background(tone.opacity(0.15), in: Capsule())
    }
}

/// `ProgressView` — `value`, `total` (default 1), `label`, `style` (linear/circular). Without a
/// value it is indeterminate.
struct ProgressViewComponent: View {
    let context: ComponentContext

    private enum Style: String, CaseIterable {
        case linear, circular
    }

    nonisolated static let contract = ComponentContract(props: ["value": [], "total": [], "label": [], "style": Style.names])

    var body: some View {
        let props = context.props
        let label = props.string("label")
        let total = props.double("total").flatMap { $0 > 0 ? $0 : nil } ?? 1
        Group {
            if let value = props.double("value") {
                ProgressView(value: min(max(value, 0), total), total: total) {
                    if let label { Text(label) }
                }
            } else {
                ProgressView {
                    if let label { Text(label) }
                }
            }
        }
        .modifier(ProgressStyleModifier(style: props.enum("style", as: Style.self)))
    }

    private struct ProgressStyleModifier: ViewModifier {
        let style: Style?

        func body(content: Content) -> some View {
            switch style {
            case .linear?: content.progressViewStyle(.linear)
            case .circular?: content.progressViewStyle(.circular)
            case nil: content
            }
        }
    }
}
