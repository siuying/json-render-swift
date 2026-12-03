import SwiftUI

/// `Markdown` — `content`, `style`. Inline Markdown (emphasis, code, strikethrough, links) with
/// line breaks kept. A tapped link goes through the environment's ``JSONRenderURLPolicy``
/// (`http`, `https` and `mailto` by default); an allowed link runs the spec's `openURL` action,
/// so a host `openURL` handler or ``FormSession/urlOpener`` decides what opens. The system never
/// opens a link directly.
struct MarkdownComponent: View {
    let context: ComponentContext

    nonisolated static let contract = ComponentContract(props: ["content": [], "style": TextStyleToken.names])

    var body: some View {
        Text(Self.attributed(context.props.string("content") ?? ""))
            .font(context.props.enum("style", as: TextStyleToken.self)?.font)
            .modifier(MarkdownLinkHandling(session: context.session))
    }

    /// Opens tapped links that `policy` allows through the session's `openURL` action instead of
    /// the system; other links do nothing.
    static func linkAction(session: FormSession, policy: JSONRenderURLPolicy = .standard) -> OpenURLAction {
        OpenURLAction { url in
            if policy.permits(url, from: .markdownLink) {
                Task { await session.perform("openURL", params: ["url": .string(url.absoluteString)]) }
            }
            return .handled
        }
    }

    /// Parsed inline Markdown; text that fails to parse is shown verbatim.
    static func attributed(_ markdown: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: markdown, options: options)) ?? AttributedString(markdown)
    }
}

/// Routes links tapped in the content through the environment's ``JSONRenderURLPolicy`` and
/// the session's `openURL` action.
struct MarkdownLinkHandling: ViewModifier {
    let session: FormSession
    @Environment(\.jsonRenderURLPolicy) private var policy

    func body(content: Content) -> some View {
        content.environment(\.openURL, MarkdownComponent.linkAction(session: session, policy: policy))
    }
}

/// `Link` — `label`, `url`, `systemImage`, `style` (inline, bordered, borderedProminent). A
/// tappable link: tinted text by default, or a button. A tap goes through the environment's
/// ``JSONRenderURLPolicy`` (source ``JSONRenderURLPolicy/Source/link``) and an allowed URL runs
/// the spec's `openURL` action, like a `Markdown` link, so a host `openURL` handler or
/// ``FormSession/urlOpener`` decides what opens.
///
/// With the default policy a `Link` opens `https` and `mailto` URLs (``JSONRenderURLPolicy/linkSchemes``);
/// a policy the host sets decides for it as for `Markdown`. A url that is missing, not a URL, an
/// `http(s)` URL without a host, longer than 2,048 bytes or (with a scheme-based policy) of a
/// scheme the policy does not allow renders disabled: an inline link as plain
/// secondary text, a button style as a disabled button. A custom policy is asked only on a tap.
struct LinkComponent: View {
    let context: ComponentContext
    @Environment(\.jsonRenderURLPolicy) private var policy

    enum Style: String, CaseIterable {
        case inline, bordered, borderedProminent
    }

    nonisolated static let contract = ComponentContract(props: [
        "label": [], "url": [], "systemImage": [], "style": Style.names,
    ])

    /// The longest url a `Link` opens, in UTF-8 bytes.
    static let maxURLLength = 2_048

    var body: some View {
        let props = context.props
        let label = props.string("label") ?? ""
        let style = props.enum("style", as: Style.self) ?? .inline
        let url = Self.target(props.string("url"))
        let enabled = url.map { policy.schemeAllows($0, from: .link) ?? true } ?? false
        let content = Group {
            if let systemImage = props.string("systemImage") {
                Label {
                    Text(label)
                } icon: {
                    SymbolImage(name: systemImage)
                }
            } else {
                Text(label)
            }
        }
        if style == .inline && !enabled {
            // Not a link: plain text, read as such.
            content.foregroundStyle(.secondary)
        } else {
            Button {
                guard let url else { return }
                open(url)
            } label: {
                content
            }
            .modifier(LinkStyle(style: style))
            .disabled(!enabled)
            .accessibilityRemoveTraits(.isButton)
            .accessibilityAddTraits(enabled ? .isLink : [])
            .accessibilityHint(enabled ? url.map(Self.hint) ?? "" : "")
        }
    }

    private func open(_ url: URL) {
        let session = context.session
        guard policy.permits(url, from: .link) else { return }
        context.startChain { await session.perform("openURL", params: ["url": .string(url.absoluteString)]) }
    }

    /// The URL `string` names: an absolute URL with a scheme, at most ``maxURLLength`` bytes; an
    /// `http` or `https` URL also needs a host after `//` (`https:` and `https:/path` name none).
    static func target(_ string: String?) -> URL? {
        guard let string, !string.isEmpty, string.utf8.count <= maxURLLength,
              let url = URL(string: string), let scheme = url.scheme?.lowercased(), !scheme.isEmpty,
              url.absoluteString.utf8.count <= maxURLLength
        else { return nil }
        if scheme == "http" || scheme == "https" {
            let rest = string.drop { $0 != ":" }.dropFirst()
            guard rest.hasPrefix("//"), let host = url.host(), !host.isEmpty else { return nil }
        }
        return url
    }

    /// What the link does, for VoiceOver: where it goes (its host, or a mail address).
    static func hint(_ url: URL) -> String {
        if url.scheme?.lowercased() == "mailto" {
            let address = url.absoluteString.dropFirst("mailto:".count).prefix { $0 != "?" }
            return address.isEmpty ? "Writes an email" : "Writes an email to \(address.removingPercentEncoding ?? String(address))"
        }
        if let host = url.host(), !host.isEmpty { return "Opens \(host)" }
        return "Opens the link"
    }

    private struct LinkStyle: ViewModifier {
        let style: Style

        func body(content: Content) -> some View {
            switch style {
            case .inline: content.buttonStyle(.borderless)
            case .bordered: content.buttonStyle(.bordered)
            case .borderedProminent: content.buttonStyle(.borderedProminent)
            }
        }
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
