import Foundation
import SwiftUI

/// Decides what a `ShareLink` element may share. The system share sheet opens without asking the
/// app, so the decision is made when the button is drawn, and may be made again on every redraw:
/// it must be pure, with no side effects.
///
/// By default `https` URLs with a host and text are shared; any other URL renders the button
/// disabled. ``disabled`` shares nothing. Set one for a view hierarchy with
/// ``SwiftUI/View/jsonRenderSharePolicy(_:)``:
///
/// ```swift
/// JSONRenderView(session: session)
///     .jsonRenderSharePolicy(JSONRenderSharePolicy { request in
///         if case .url(let url) = request.item { return url.host() == "example.com" }
///         return false   // no free text
///     })
/// ```
///
/// The policy sees only shares within the built-in limits (``ShareLinkComponent``): a share over a
/// limit is disabled before any policy is asked. It covers every placement of a `ShareLink`: in a
/// stack, a toolbar, a `Menu` and a `ContextMenu`.
public struct JSONRenderSharePolicy: Sendable {
    /// One share a `ShareLink` describes.
    public struct Request: Sendable, Hashable {
        /// What is shared.
        public enum Item: Sendable, Hashable {
            case url(URL)
            case text(String)
        }

        public let item: Item
        /// The subject, where the receiving app uses one (an email subject).
        public let subject: String?
        /// A message to go with the item (an email body).
        public let message: String?

        public init(item: Item, subject: String? = nil, message: String? = nil) {
            self.item = item
            self.subject = subject
            self.message = message
        }
    }

    /// A custom decision: pure, called whenever a `ShareLink` is drawn.
    public typealias Decide = @Sendable (_ request: Request) -> Bool

    /// Schemes (lowercase) the built-in rule shares; empty for a policy made with a closure.
    public let allowedSchemes: Set<String>
    /// Whether the built-in rule shares text.
    public let allowsText: Bool
    private let decide: Decide?

    /// Shares URLs whose scheme is in `allowedSchemes` (case-insensitive) and that have a host, and
    /// text when `allowsText`.
    public init(allowedSchemes: Set<String> = ["https"], allowsText: Bool = true) {
        self.allowedSchemes = Set(allowedSchemes.map { $0.lowercased() })
        self.allowsText = allowsText
        decide = nil
    }

    /// Decides each share with `decide`, which must be pure.
    public init(_ decide: @escaping Decide) {
        allowedSchemes = []
        allowsText = false
        self.decide = decide
    }

    /// The default policy: `https` URLs with a host, and text.
    public static let standard = JSONRenderSharePolicy()

    /// Shares nothing: every `ShareLink` renders disabled.
    public static let disabled = JSONRenderSharePolicy(allowedSchemes: [], allowsText: false)

    /// Whether `request` may be shared.
    public func allows(_ request: Request) -> Bool {
        if let decide { return decide(request) }
        switch request.item {
        case .text: return allowsText
        case .url(let url):
            guard let scheme = url.scheme?.lowercased(), allowedSchemes.contains(scheme) else { return false }
            return url.host()?.isEmpty == false
        }
    }
}

extension EnvironmentValues {
    /// The policy for `ShareLink` elements in rendered specs (see ``JSONRenderSharePolicy``).
    @Entry public var jsonRenderSharePolicy: JSONRenderSharePolicy = .standard
}

extension View {
    /// Sets the policy that decides what `ShareLink` elements may share.
    public func jsonRenderSharePolicy(_ policy: JSONRenderSharePolicy) -> some View {
        environment(\.jsonRenderSharePolicy, policy)
    }
}
