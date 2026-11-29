import SwiftUI
import WebKit

/// `WebView` — `url` or `html`, `height`. A web page (an `https` `url`) or fixed HTML (`html`, at most
/// ``maxHTMLLength`` UTF-8 bytes), in a box `height` points tall (``defaultHeight`` by default; the
/// page scrolls inside it). Built on WebKit's SwiftUI `WebView` and `WebPage`.
///
/// What it may show is the environment's ``JSONRenderWebViewPolicy``: every page (the `url`, each
/// redirect, each frame) is checked, and a page it refuses is never shown. Fixed `html` loads with an
/// `about:blank` base URL, so it can't reach files or app resources, loads no subresources (no images,
/// styles or scripts from the network) and never leaves its page. Its data lives in a non-persistent
/// store of its own, JavaScript is off unless the policy allows it, and the page gets no camera,
/// microphone, motion or location access, no dialogs, popups, link previews or downloads.
///
/// A link tapped in the page doesn't navigate the web view: it goes through ``JSONRenderURLPolicy``
/// (source ``JSONRenderURLPolicy/Source/webView``) and an allowed URL runs the spec's `openURL`
/// action, at most once a second. While a page loads a spinner shows over it; a page that can't load
/// or that the policy refuses shows "Couldn't load this page"; with the policy `.disabled`, "Web content
/// is turned off".
struct WebViewComponent: View {
    let context: ComponentContext
    @Environment(\.jsonRenderWebViewPolicy) private var policy
    @Environment(\.jsonRenderURLPolicy) private var urlPolicy

    nonisolated static let contract = ComponentContract(props: ["url": [], "html": [], "height": []])

    /// The largest `html` shown, in UTF-8 bytes.
    static let maxHTMLLength = 100_000
    /// The height of a web view without `height`, in points.
    static let defaultHeight: Double = 300
    /// The heights a web view takes; `height` is clamped to them.
    static let heightRange: ClosedRange<Double> = 50...2_000

    /// What a web view shows.
    enum Content: Hashable {
        case url(URL)
        case html(String)
    }

    var body: some View {
        let props = context.props
        let height = Self.height(props.double("height"))
        Group {
            if !policy.isEnabled {
                WebViewPlaceholder(title: "Web content is turned off", systemImage: "safari")
            } else if let content = Self.content(props), Self.allows(content, policy: policy) {
                WebContentView(content: content, policy: policy) { url in openLink(url) }
                    .id(WebContentIdentity(content: content, policy: policy.id))
            } else {
                WebViewPlaceholder(title: WebContentView.failureTitle, systemImage: "exclamationmark.triangle")
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
    }

    /// A link tapped in the page: the URL policy (source `.webView`), then the `openURL` action.
    private func openLink(_ url: URL) {
        guard urlPolicy.permits(url, from: .webView) else { return }
        let session = context.session
        context.startChain { await session.perform("openURL", params: ["url": .string(url.absoluteString)]) }
    }

    /// `height` clamped to ``heightRange``, or ``defaultHeight``.
    static func height(_ value: Double?) -> Double {
        guard let value, value.isFinite else { return defaultHeight }
        return min(max(value, heightRange.lowerBound), heightRange.upperBound)
    }

    /// What `props` show: exactly one of a `url` (absolute, at most 2,048 bytes) and non-empty `html`
    /// within ``maxHTMLLength``.
    static func content(_ props: Props) -> Content? {
        switch (props.string("url"), props.string("html")) {
        case (let string?, nil):
            return LinkComponent.target(string).map(Content.url)
        case (nil, let html?):
            guard !html.isEmpty, html.utf8.count <= maxHTMLLength else { return nil }
            return .html(html)
        default:
            return nil
        }
    }

    /// Whether `policy` lets the web view start on `content` (its `url`, or `html` at all).
    @MainActor
    static func allows(_ content: Content, policy: JSONRenderWebViewPolicy) -> Bool {
        switch content {
        case .url(let url): policy.permits(url)
        case .html: policy.isEnabled && policy.allowsHTML
        }
    }
}

/// A web view is rebuilt, and loads again, when its content or the policy's behaviour changes.
private struct WebContentIdentity: Hashable {
    let content: WebViewComponent.Content
    let policy: String
}

/// The page itself, with its loading and failure states.
private struct WebContentView: View {
    let content: WebViewComponent.Content
    let policy: JSONRenderWebViewPolicy
    let onLink: @MainActor (URL) -> Void

    static let failureTitle = "Couldn't load this page"

    private enum Phase {
        case loading, loaded, failed
    }

    @State private var page: WebPage?
    @State private var phase = Phase.loading

    var body: some View {
        ZStack {
            if let page, phase != .failed {
                WebView(page)
                    .webViewLinkPreviews(.disabled)
                    .webViewBackForwardNavigationGestures(.disabled)
                    .webViewElementFullscreenBehavior(.disabled)
                    .opacity(phase == .loaded ? 1 : 0)
            }
            switch phase {
            case .loading: ProgressView().accessibilityLabel("Loading page")
            case .failed: WebViewPlaceholder(title: Self.failureTitle, systemImage: "exclamationmark.triangle")
            case .loaded: EmptyView()
            }
        }
        .task { await load() }
    }

    private func load() async {
        let page = WebPageFactory.page(for: content, policy: policy, onLink: onLink)
        self.page = page
        phase = .loading
        do {
            switch content {
            case .url(let url):
                for try await _ in page.load(url) {}
            case .html(let html):
                for try await _ in page.load(html: html, baseURL: WebPageFactory.blank) {}
            }
            phase = .loaded
        } catch {
            guard !Task.isCancelled else { return }
            phase = .failed
        }
    }
}

/// Builds the `WebPage` of a `WebView` element with its fixed safety settings.
@MainActor
enum WebPageFactory {
    /// The base URL of fixed HTML: an opaque origin with no access to files or app resources.
    static let blank = URL(string: "about:blank")!

    static func configuration(for content: WebViewComponent.Content, policy: JSONRenderWebViewPolicy) -> WebPage.Configuration {
        var configuration = WebPage.Configuration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.deviceSensorAuthorization = .init(decision: .deny)
        configuration.defaultNavigationPreferences.allowsContentJavaScript = policy.allowsJavaScript
        if case .html = content { configuration.loadsSubresources = false }
        if policy.allowsJavaScript {
            configuration.userContentController.addUserScript(WKUserScript(
                source: noGeolocationScript, injectionTime: .atDocumentStart, forMainFrameOnly: false
            ))
        }
        return configuration
    }

    static func page(
        for content: WebViewComponent.Content, policy: JSONRenderWebViewPolicy, onLink: @escaping @MainActor (URL) -> Void
    ) -> WebPage {
        WebPage(
            configuration: configuration(for: content, policy: policy),
            navigationDecider: WebNavigationDecider(isHTML: { if case .html = content { true } else { false } }(), policy: policy, onLink: onLink),
            dialogPresenter: SilentDialogs()
        )
    }

    /// With JavaScript on, a page still can't ask for the location: both calls fail at once.
    static let noGeolocationScript = """
    (() => {
      const denied = (_, error) => { if (typeof error === "function") error({ code: 1, message: "Location is not available" }); };
      const geolocation = { getCurrentPosition: denied, watchPosition: (s, e) => { denied(s, e); return 0; }, clearWatch: () => {} };
      try { Object.defineProperty(Navigator.prototype, "geolocation", { get: () => geolocation, configurable: false }); } catch (_) {}
    })();
    """
}

/// What a web view navigates to. The page never leaves what the policy allows, and a tapped link
/// never navigates in place:
///
/// - downloads, and a navigation that would open a window, are cancelled;
/// - a link tap (in any frame) or a form submission is cancelled; a tapped link goes to `onLink`;
/// - `about:blank` and `about:srcdoc` load (fixed HTML and empty frames);
/// - fixed HTML's main frame goes nowhere else (no meta refresh, no reload elsewhere);
/// - any other page (the `url`, a redirect, a frame) loads only when the policy allows it.
struct WebNavigationDecider: WebPage.NavigationDeciding {
    let isHTML: Bool
    let policy: JSONRenderWebViewPolicy
    let onLink: @MainActor (URL) -> Void
    /// Tapped links open at most once a second.
    private var links = LinkThrottle()

    init(isHTML: Bool, policy: JSONRenderWebViewPolicy, onLink: @escaping @MainActor (URL) -> Void) {
        self.isHTML = isHTML
        self.policy = policy
        self.onLink = onLink
    }

    /// What happens to one navigation, by what it is.
    enum Verdict: Equatable {
        case allow, cancel, openLink
    }

    @MainActor
    static func verdict(
        url: URL?, type: WKNavigationType, mainFrame: Bool?, download: Bool, isHTML: Bool, policy: JSONRenderWebViewPolicy
    ) -> Verdict {
        guard let url, !download else { return .cancel }
        if type == .linkActivated { return .openLink }
        guard let mainFrame, type != .formSubmitted, type != .formResubmitted else { return .cancel }
        if isBlank(url) { return .allow }
        if isHTML && mainFrame { return .cancel }
        return policy.permits(url) ? .allow : .cancel
    }

    /// `about:blank` and `about:srcdoc`: empty or inline documents with an opaque origin.
    static func isBlank(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "about" && ["blank", "srcdoc"].contains(url.absoluteString.dropFirst("about:".count).prefix { $0 != "?" && $0 != "#" }.lowercased())
    }

    @MainActor
    mutating func decidePolicy(
        for action: WebPage.NavigationAction, preferences: inout WebPage.NavigationPreferences
    ) async -> WKNavigationActionPolicy {
        preferences.allowsContentJavaScript = policy.allowsJavaScript
        let url = action.request.url
        switch Self.verdict(
            url: url, type: action.navigationType, mainFrame: action.target?.isMainFrame,
            download: action.shouldPerformDownload, isHTML: isHTML, policy: policy
        ) {
        case .allow:
            return .allow
        case .cancel:
            return .cancel
        case .openLink:
            if let url, links.admit(at: .now) { onLink(url) }
            return .cancel
        }
    }

    @MainActor
    func decidePolicy(for response: WebPage.NavigationResponse) async -> WKNavigationResponsePolicy {
        response.canShowMimeType ? .allow : .cancel
    }
}

/// Admits one link per `interval`: a page (with JavaScript, or a user tapping fast) can't open a
/// stream of links.
struct LinkThrottle {
    var interval: Duration = .seconds(1)
    private var last: ContinuousClock.Instant?

    /// Whether a link at `now` opens; if so, it starts the next interval.
    mutating func admit(at now: ContinuousClock.Instant) -> Bool {
        if let last, now - last < interval { return false }
        last = now
        return true
    }
}

/// JavaScript dialogs and file pickers: none shown. Alerts are dropped, confirms and prompts cancelled.
struct SilentDialogs: WebPage.DialogPresenting {
    @MainActor func handleJavaScriptAlert(message: String, initiatedBy frame: WebPage.FrameInfo) async {}

    @MainActor func handleJavaScriptConfirm(message: String, initiatedBy frame: WebPage.FrameInfo) async -> WebPage.JavaScriptConfirmResult {
        .cancel
    }

    @MainActor func handleJavaScriptPrompt(
        message: String, defaultText: String?, initiatedBy frame: WebPage.FrameInfo
    ) async -> WebPage.JavaScriptPromptResult {
        .cancel
    }

    @MainActor func handleFileInputPrompt(
        parameters: WKOpenPanelParameters, initiatedBy frame: WebPage.FrameInfo
    ) async -> WebPage.FileInputPromptResult {
        .cancel
    }
}

/// The turned-off and failure states: a symbol and a line of text on the secondary background.
private struct WebViewPlaceholder: View {
    let title: String
    let systemImage: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: systemImage).font(.title2).accessibilityHidden(true)
            Text(title).font(.footnote)
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.quaternary.opacity(0.5))
        .accessibilityElement(children: .combine)
    }
}
