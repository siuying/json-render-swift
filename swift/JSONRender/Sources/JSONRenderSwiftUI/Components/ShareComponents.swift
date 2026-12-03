import SwiftUI

/// `ShareLink` — `label`, `systemImage`, `url` or `text`, `subject`, `message`. A button that opens
/// the system share sheet with one item: a URL or a piece of text. `subject` and `message` go with
/// it where the receiving app uses them (a mail subject and body).
///
/// The share sheet opens without asking the app, so what is shared is decided when the button is
/// drawn, by the environment's ``JSONRenderSharePolicy`` (pure: `https` URLs and text by default).
/// The URL policy, which may act on a URL, is never asked. A share the policy refuses, a url that is
/// missing, not absolute or longer than 2,048 bytes, text, a subject or a message over its
/// ``Limit``, or both or neither of `url` and `text`, render the button disabled: nothing is shared
/// and nothing fails.
///
/// It works wherever a `Button` is drawn as an element (a stack, a `ToolbarItem`, a `Menu`), and as an
/// item of a `ContextMenu` (``AttachedButton``), drawn there by the registry's `ShareLink` renderer.
/// Swipe actions don't take it.
struct ShareLinkComponent: View {
    let context: ComponentContext
    @Environment(\.jsonRenderSharePolicy) private var policy

    nonisolated static let contract = ComponentContract(props: [
        "label": [], "systemImage": [], "url": [], "text": [], "subject": [], "message": [],
    ])

    /// A length limit, counted the same way here and in the TypeScript validator: Unicode scalars
    /// (code points), and at most three UTF-8 bytes per allowed scalar.
    struct Limit: Sendable {
        let scalars: Int
        var bytes: Int { scalars * 3 }

        func admits(_ string: String) -> Bool {
            string.unicodeScalars.count <= scalars && string.utf8.count <= bytes
        }
    }

    /// The longest `text`: 4,000 scalars, 12,000 UTF-8 bytes.
    static let textLimit = Limit(scalars: 4_000)
    /// The longest `subject`: 200 scalars, 600 bytes.
    static let subjectLimit = Limit(scalars: 200)
    /// The longest `message`: 1,000 scalars, 3,000 bytes.
    static let messageLimit = Limit(scalars: 1_000)
    /// The default label and symbol.
    static let defaultLabel = "Share"
    static let defaultSymbol = "square.and.arrow.up"

    typealias Request = JSONRenderSharePolicy.Request

    var body: some View {
        Self.view(props: context.props, policy: policy)
    }

    /// The share button for `props`: a `ShareLink` when ``share(_:policy:)`` allows one, else a disabled
    /// button with the same label.
    @MainActor @ViewBuilder
    static func view(props: Props, policy: JSONRenderSharePolicy) -> some View {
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

    /// The share `props` describe, if every part is within its limit and `policy` allows it.
    static func share(_ props: Props, policy: JSONRenderSharePolicy) -> Request? {
        guard let request = parse(props), policy.allows(request) else { return nil }
        return request
    }

    /// The share `props` describe before the policy: exactly one of `url` and `text`, each part within
    /// its limit. An empty subject or message is none.
    static func parse(_ props: Props) -> Request? {
        let item: Request.Item
        switch (props.string("url"), props.string("text")) {
        case (let string?, nil):
            guard let url = LinkComponent.target(string) else { return nil }
            item = .url(url)
        case (nil, let text?):
            guard !text.isEmpty, textLimit.admits(text) else { return nil }
            item = .text(text)
        default:
            return nil
        }
        let subject = nonEmpty(props.string("subject"))
        let message = nonEmpty(props.string("message"))
        guard subject.map(subjectLimit.admits) ?? true, message.map(messageLimit.admits) ?? true else { return nil }
        return Request(item: item, subject: subject, message: message)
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
