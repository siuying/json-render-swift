import SwiftUI
import WebKit

/// `WebView` — `url` or `html`, `height`. A web page (an `https` `url`) or fixed HTML (`html`, at most
/// ``maxHTMLLength`` UTF-8 bytes), in a box `height` points tall (``defaultHeight`` by default; the
/// page scrolls inside it). Built on WebKit's SwiftUI `WebView` and `WebPage`.
///
/// What it may show is the environment's ``JSONRenderWebViewPolicy``: every page (the `url`, each
/// redirect, each frame) is checked, and a page it refuses is never shown. Fixed `html` loads with an
/// `about:blank` base URL and is offline: no frame of it loads anything but `about:blank` or
/// `about:srcdoc`, and a content rule list blocks every `http`, `https`, `ws` and `wss` load
/// (``WebContentRules``). A `url` page with ``JSONRenderWebViewPolicy/allowedHosts`` gets a rule list
/// that blocks loads from other hosts. Its data lives in a non-persistent store of its own, JavaScript
/// is off unless the policy allows it, and the page gets no camera, microphone, motion or location
/// access, no dialogs, popups, link previews or downloads.
///
/// A link tapped in the page doesn't navigate the web view: it goes to ``WebLinkRouter``, which asks
/// the current ``JSONRenderURLPolicy`` (source ``JSONRenderURLPolicy/Source/webView``) and runs the
/// spec's `openURL` action, at most once a second, while the element is still live. With JavaScript
/// on, a script can activate links, so each link first needs the user's confirmation. While the rule
/// list compiles and the page loads a spinner shows; a page that can't load, a rule list that fails to
/// compile, or a page the policy refuses shows "Couldn't load this page"; with the policy `.disabled`,
/// "Web content is turned off".
struct WebViewComponent: View {
    let context: ComponentContext
    @Environment(\.jsonRenderWebViewPolicy) private var policy
    @Environment(\.jsonRenderURLPolicy) private var urlPolicy
    /// Routes tapped links with what this element is now: its context and the host's URL policy.
    @State private var router = WebLinkRouter()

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
        let _ = router.update(context: context, urlPolicy: urlPolicy, confirmsLinks: policy.allowsJavaScript)
        Group {
            if !policy.isEnabled {
                WebViewPlaceholder(title: "Web content is turned off", systemImage: "safari")
            } else if let content = Self.content(props), Self.allows(content, policy: policy) {
                WebContentView(content: content, policy: policy, router: router)
                    .id(WebContentIdentity(content: content, policy: policy.id))
            } else {
                WebViewPlaceholder(title: WebContentView.failureTitle, systemImage: "exclamationmark.triangle")
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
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
    let router: WebLinkRouter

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
        phase = .loading
        // The rule list first: no page loads unprotected.
        let rules: WKContentRuleList?
        do {
            rules = try await WebContentRules.list(for: content, policy: policy)
        } catch {
            guard !Task.isCancelled else { return }
            phase = .failed
            return
        }
        guard !Task.isCancelled else { return }
        let page = WebPageFactory.page(for: content, policy: policy, rules: rules, router: router)
        self.page = page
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

    static func configuration(
        for content: WebViewComponent.Content, policy: JSONRenderWebViewPolicy, rules: WKContentRuleList? = nil
    ) -> WebPage.Configuration {
        var configuration = WebPage.Configuration()
        if let rules { configuration.userContentController.add(rules) }
        configuration.websiteDataStore = .nonPersistent()
        configuration.deviceSensorAuthorization = .init(decision: .deny)
        configuration.defaultNavigationPreferences.allowsContentJavaScript = policy.allowsJavaScript
        if case .html = content { configuration.loadsSubresources = false }
        if policy.allowsJavaScript {
            configuration.userContentController.addUserScript(WKUserScript(
                source: noSensorsScript, injectionTime: .atDocumentStart, forMainFrameOnly: false
            ))
        }
        return configuration
    }

    static func page(
        for content: WebViewComponent.Content, policy: JSONRenderWebViewPolicy, rules: WKContentRuleList?, router: WebLinkRouter
    ) -> WebPage {
        WebPage(
            configuration: configuration(for: content, policy: policy, rules: rules),
            navigationDecider: WebNavigationDecider(isHTML: { if case .html = content { true } else { false } }(), policy: policy, router: router),
            dialogPresenter: SilentDialogs()
        )
    }

    /// With JavaScript on, a page still can't ask for the location, the camera, the microphone or the
    /// screen: the location calls fail with `PERMISSION_DENIED` and the capture calls reject with
    /// `NotAllowedError`, at once and without a prompt. (The page's sensor authorization denies them
    /// too, but WebKit may first wait on the system's camera permission.)
    static let noSensorsScript = """
    (() => {
      const denied = (_, error) => { if (typeof error === "function") error({ code: 1, PERMISSION_DENIED: 1, message: "Location is not available" }); };
      const geolocation = { getCurrentPosition: denied, watchPosition: (s, e) => { denied(s, e); return 0; }, clearWatch: () => {} };
      try { Object.defineProperty(Navigator.prototype, "geolocation", { get: () => geolocation, configurable: false }); } catch (_) {}
      const refuse = () => Promise.reject(new DOMException("Capture is not available", "NotAllowedError"));
      if (typeof MediaDevices !== "undefined") {
        for (const name of ["getUserMedia", "getDisplayMedia"]) {
          try { Object.defineProperty(MediaDevices.prototype, name, { value: refuse, configurable: false, writable: false }); } catch (_) {}
        }
      }
      try { if (navigator.getUserMedia) Object.defineProperty(Navigator.prototype, "getUserMedia", { value: (_, __, error) => { if (typeof error === "function") error(new DOMException("Capture is not available", "NotAllowedError")); }, configurable: false }); } catch (_) {}
    })();
    """
}

/// What a web view navigates to. The page never leaves what the policy allows, and a tapped link
/// never navigates in place:
///
/// - downloads, and a navigation that would open a window, are cancelled;
/// - a link tap (in any frame) or a form submission is cancelled; a tapped link goes to the router;
/// - `about:blank` and `about:srcdoc` load (fixed HTML and empty frames);
/// - fixed HTML goes nowhere else, in any frame (no remote iframe, meta refresh or reload elsewhere);
/// - any other page (the `url`, a redirect, a frame) loads only when the policy allows it.
struct WebNavigationDecider: WebPage.NavigationDeciding {
    let isHTML: Bool
    let policy: JSONRenderWebViewPolicy
    let router: WebLinkRouter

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
        // No target frame: a new window.
        guard mainFrame != nil, type != .formSubmitted, type != .formResubmitted else { return .cancel }
        if isBlank(url) { return .allow }
        if isHTML { return .cancel }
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
            if let url { router.open(url) }
            return .cancel
        }
    }

    @MainActor
    func decidePolicy(for response: WebPage.NavigationResponse) async -> WKNavigationResponsePolicy {
        response.canShowMimeType ? .allow : .cancel
    }
}

/// Where a web view's tapped links go. The page holds it from its creation, and the element updates
/// it on every render, so a link is decided with what the element is when it is tapped: the host's
/// current ``JSONRenderURLPolicy`` (source `.webView`), and nothing once the element's instance ended.
/// Links open at most once a second. When `confirmsLinks` (the page runs JavaScript, so a script can
/// activate a link) the user confirms each link in the session's confirmation dialog first.
@MainActor
final class WebLinkRouter {
    private(set) var context: ComponentContext?
    private(set) var urlPolicy: JSONRenderURLPolicy = .standard
    private(set) var confirmsLinks = false
    private var throttle = LinkThrottle()

    init() {}

    /// The element as rendered now. Returns nothing, for use in `body`.
    func update(context: ComponentContext, urlPolicy: JSONRenderURLPolicy, confirmsLinks: Bool) {
        self.context = context
        self.urlPolicy = urlPolicy
        self.confirmsLinks = confirmsLinks
    }

    /// Whether the element is still live: its instance hasn't ended and its element is in the spec.
    var isLive: Bool {
        guard let context else { return false }
        return context.lifetime.isLive && context.session.storedSpecValue?.elements[context.key] != nil
    }

    /// A link tapped in the page.
    func open(_ url: URL) {
        guard isLive, let context, throttle.admit(at: .now) else { return }
        let session = context.session
        let open: @MainActor (WebLinkRouter) async -> Void = { router in
            guard router.isLive, router.urlPolicy.permits(url, from: .webView) else { return }
            await session.perform("openURL", params: ["url": .string(url.absoluteString)])
        }
        guard confirmsLinks else {
            context.startChain { await open(self) }
            return
        }
        context.startChain {
            let confirmed = await session.requestConfirmation(
                title: "Open this link?", message: Self.describe(url), confirmLabel: "Open", cancelLabel: "Cancel", isDestructive: false
            )
            if confirmed { await open(self) }
        }
    }

    /// The link for the confirmation: its host and path, or the whole URL.
    static func describe(_ url: URL) -> String {
        guard let host = url.host(), !host.isEmpty else { return String(url.absoluteString.prefix(200)) }
        return String((host + url.path()).prefix(200))
    }
}

/// The WebKit content rule lists of a web view: compiled once per rule set and kept for the process.
///
/// - Fixed `html`: every `http`, `https`, `ws` and `wss` load is blocked.
/// - A `url` page under a policy with ``JSONRenderWebViewPolicy/allowedHosts``: those loads are blocked
///   unless they go to an allowed host or one of its subdomains.
/// - Other `url` pages: none (their subresources load from any host).
@MainActor
enum WebContentRules {
    private static var compiled: [String: WKContentRuleList] = [:]

    /// The rules for `content` under `policy`, as WebKit content-blocker JSON, or `nil` for none.
    static func json(for content: WebViewComponent.Content, policy: JSONRenderWebViewPolicy) -> String? {
        var rules: [[String: Any]] = ["^https?://", "^wss?://"].map { block($0) }
        switch content {
        case .html:
            break
        case .url:
            guard let hosts = policy.allowedHosts else { return nil }
            for host in hosts.sorted() where !host.isEmpty {
                let escaped = host.map { $0.isLetter || $0.isNumber || $0 == "-" ? String($0) : "\\" + String($0) }.joined()
                for scheme in ["https?", "wss?"] {
                    rules.append(allow("^\(scheme)://\(escaped)[:/]"))
                    rules.append(allow("^\(scheme)://[^/:]*\\.\(escaped)[:/]"))
                }
            }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: rules, options: [.sortedKeys]) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private static func block(_ filter: String) -> [String: Any] {
        ["trigger": ["url-filter": filter], "action": ["type": "block"]]
    }

    private static func allow(_ filter: String) -> [String: Any] {
        ["trigger": ["url-filter": filter], "action": ["type": "ignore-previous-rules"]]
    }

    /// The compiled list for `content` under `policy` (`nil` when it needs none). Throws when WebKit
    /// can't compile it: the web view then shows its failure state instead of loading unprotected.
    static func list(for content: WebViewComponent.Content, policy: JSONRenderWebViewPolicy) async throws -> WKContentRuleList? {
        guard let json = json(for: content, policy: policy) else { return nil }
        return try await list(json: json)
    }

    static func list(json: String) async throws -> WKContentRuleList {
        let identifier = "json-render-" + String(fnv1a(json), radix: 16)
        if let list = compiled[identifier] { return list }
        guard let store = WKContentRuleListStore.default() else { throw RulesError.noStore }
        let list: WKContentRuleList? = try await store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: json)
        guard let list else { throw RulesError.notCompiled }
        compiled[identifier] = list
        return list
    }

    enum RulesError: Error {
        case noStore, notCompiled
    }

    /// A stable hash of the rules: the store keeps lists by identifier across launches.
    private static func fnv1a(_ string: String) -> UInt64 {
        string.utf8.reduce(14_695_981_039_346_656_037) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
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
