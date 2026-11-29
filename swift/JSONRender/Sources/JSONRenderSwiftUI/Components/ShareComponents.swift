import SwiftUI

/// `ShareLink` — `label`, `systemImage`, `url` or `text`, `subject`, `message`. A button that opens
/// the system share sheet with one item: a URL or a piece of text. `subject` and `message` go with
/// it where the receiving app uses them (a mail subject and body).
///
/// The share sheet opens without asking the app, so what is shared is decided when the button is
/// drawn. A `url` goes through the environment's ``JSONRenderURLPolicy`` with the source
/// ``JSONRenderURLPolicy/Source/share``: only `.allow` shares it. The policy is asked each time the
/// button is drawn, so a custom policy must decide without side effects; `.handled` and `.reject`
/// both render the button disabled. A url that is missing, not absolute or longer than 2,048 bytes,
/// text longer than ``maxTextLength`` characters, a subject or message over its limit, or both or
/// neither of `url` and `text`, also render it disabled: nothing is shared and nothing fails.
///
/// It works wherever a `Button` is drawn as an element (a stack, a `ToolbarItem`, a `Menu`), and as an
/// item of a `ContextMenu` (``AttachedButton``). Swipe actions don't take it.
struct ShareLinkComponent: View {
    let context: ComponentContext
    @Environment(\.jsonRenderURLPolicy) private var policy

    nonisolated static let contract = ComponentContract(props: [
        "label": [], "systemImage": [], "url": [], "text": [], "subject": [], "message": [],
    ])

    /// The longest `text` shared, in characters.
    static let maxTextLength = 4_000
    /// The longest `subject`, in characters.
    static let maxSubjectLength = 200
    /// The longest `message`, in characters.
    static let maxMessageLength = 1_000
    /// The default label and symbol.
    static let defaultLabel = "Share"
    static let defaultSymbol = "square.and.arrow.up"

    /// What one share shares.
    enum Item: Equatable {
        case url(URL)
        case text(String)
    }

    /// A share the props describe: its item, subject and message.
    struct Share: Equatable {
        let item: Item
        let subject: String?
        let message: String?
    }

    var body: some View {
        Self.view(props: context.props, policy: policy)
    }

    /// The share button for `props`: a `ShareLink` when ``share(_:policy:)`` allows one, else a disabled
    /// button with the same label.
    @MainActor @ViewBuilder
    static func view(props: Props, policy: JSONRenderURLPolicy) -> some View {
        let label = ShareLabel(title: props.string("label"), systemImage: props.string("systemImage"))
        if let share = share(props, policy: policy) {
            let subject = share.subject.map { Text($0) }
            let message = share.message.map { Text($0) }
            switch share.item {
            case .url(let url): ShareLink(item: url, subject: subject, message: message) { label }
            case .text(let text): ShareLink(item: text, subject: subject, message: message) { label }
            }
        } else {
            Button {} label: { label }.disabled(true)
        }
    }

    /// The share `props` describe, if every part is within its limits and `policy` allows the url.
    @MainActor
    static func share(_ props: Props, policy: JSONRenderURLPolicy) -> Share? {
        guard let share = parse(props) else { return nil }
        if case .url(let url) = share.item, policy.decision(for: url, from: .share) != .allow { return nil }
        return share
    }

    /// The share `props` describe before the URL policy: exactly one of `url` and `text`, each part
    /// within its limit. An empty subject or message is none.
    static func parse(_ props: Props) -> Share? {
        let text = props.string("text")
        let urlString = props.string("url")
        let item: Item
        switch (urlString, text) {
        case (let string?, nil):
            guard let url = LinkComponent.target(string) else { return nil }
            item = .url(url)
        case (nil, let text?):
            guard !text.isEmpty, text.count <= maxTextLength else { return nil }
            item = .text(text)
        default:
            return nil
        }
        let subject = nonEmpty(props.string("subject"))
        let message = nonEmpty(props.string("message"))
        guard (subject?.count ?? 0) <= maxSubjectLength, (message?.count ?? 0) <= maxMessageLength else { return nil }
        return Share(item: item, subject: subject, message: message)
    }

    private static func nonEmpty(_ string: String?) -> String? {
        string.flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// A share button's label: the title (default "Share") after its symbol (default `square.and.arrow.up`).
struct ShareLabel: View {
    let title: String?
    let systemImage: String?

    var body: some View {
        Label {
            Text(title.flatMap { $0.isEmpty ? nil : $0 } ?? ShareLinkComponent.defaultLabel)
        } icon: {
            Image(systemName: symbol)
        }
    }

    private var symbol: String {
        guard let systemImage, SymbolImage.exists(systemImage) else { return ShareLinkComponent.defaultSymbol }
        return systemImage
    }
}
