import Foundation
import SwiftUI
import Testing
import WebKit
@testable import JSONRenderSwiftUI
#if os(macOS)
import AppKit
#endif

/// `WebView`: what it shows, the web view policy, the page's fixed settings, where navigations may
/// go, and its turned-off and failure states.
@Suite("WebView", .serialized)
@MainActor
struct WebViewTests {
    @Test func showsExactlyOneURLOrBoundedHTML() {
        #expect(WebViewComponent.content(Props(["url": "https://example.com/notes"])) == .url(URL(string: "https://example.com/notes")!))
        #expect(WebViewComponent.content(Props(["html": "<p>Hi</p>"])) == .html("<p>Hi</p>"))
        #expect(WebViewComponent.content(Props([:])) == nil)
        #expect(WebViewComponent.content(Props(["url": "https://example.com", "html": "<p>x</p>"])) == nil)
        #expect(WebViewComponent.content(Props(["html": ""])) == nil)
        #expect(WebViewComponent.content(Props(["url": "/notes"])) == nil)
        let limit = WebViewComponent.maxHTMLLength
        #expect(WebViewComponent.content(Props(["html": .string(String(repeating: "a", count: limit))])) != nil)
        #expect(WebViewComponent.content(Props(["html": .string(String(repeating: "é", count: limit / 2 + 1))])) == nil, "bytes, not characters")
    }

    @Test func heightDefaultsAndClamps() {
        #expect(WebViewComponent.height(nil) == 300)
        #expect(WebViewComponent.height(180) == 180)
        #expect(WebViewComponent.height(1) == 50)
        #expect(WebViewComponent.height(10_000) == 2_000)
        #expect(WebViewComponent.height(.nan) == 300)
    }

    @Test func theStandardPolicyAllowsHTTPSPagesWithAHost() {
        let standard = JSONRenderWebViewPolicy.standard
        #expect(standard.isEnabled && standard.allowsHTML && !standard.allowsJavaScript)
        #expect(standard.decision(for: URL(string: "https://example.com/a")!) == .allow)
        #expect(standard.decision(for: URL(string: "HTTPS://Example.com")!) == .allow)
        for url in ["http://example.com", "file:///etc/hosts", "javascript:alert(1)", "data:text/html,hi", "https:///nohost", "about:blank"] {
            #expect(standard.decision(for: URL(string: url)!) == .reject, "\(url)")
        }
    }

    @Test func hostsAndCustomPoliciesAndDisabled() {
        let hosts = JSONRenderWebViewPolicy(allowedHosts: ["Example.com"])
        #expect(hosts.decision(for: URL(string: "https://help.example.com/x")!) == .allow)
        #expect(hosts.decision(for: URL(string: "https://example.com")!) == .allow)
        #expect(hosts.decision(for: URL(string: "https://notexample.com")!) == .reject)
        #expect(hosts.decision(for: URL(string: "https://example.com.evil.net")!) == .reject)

        var asked: [String] = []
        let custom = JSONRenderWebViewPolicy(id: "only-docs", allowsJavaScript: true) { url in
            asked.append(url.absoluteString)
            return url.path().hasPrefix("/docs") ? .allow : .reject
        }
        #expect(custom.allowsJavaScript)
        #expect(custom.decision(for: URL(string: "http://localhost/docs/a")!) == .allow)
        #expect(custom.decision(for: URL(string: "https://example.com/")!) == .reject)
        #expect(asked.count == 2)

        let disabled = JSONRenderWebViewPolicy.disabled
        #expect(!disabled.isEnabled && !disabled.allowsHTML)
        #expect(disabled.decision(for: URL(string: "https://example.com")!) == .reject)
        #expect(!WebViewComponent.allows(.html("<p>x</p>"), policy: disabled))
        #expect(!WebViewComponent.allows(.html("<p>x</p>"), policy: JSONRenderWebViewPolicy(allowsHTML: false)))
        #expect(WebViewComponent.allows(.html("<p>x</p>"), policy: .standard))
        #expect(JSONRenderWebViewPolicy(allowedHosts: ["a.com"]).id != JSONRenderWebViewPolicy(allowedHosts: ["b.com"]).id)
    }

    @Test func pagesKeepTheirOwnDataAndAskForNothing() {
        let html = WebPageFactory.configuration(for: .html("<p>x</p>"), policy: .standard)
        #expect(!html.websiteDataStore.isPersistent)
        #expect(html.websiteDataStore !== WKWebsiteDataStore.default())
        #expect(!html.loadsSubresources, "fixed html loads nothing from the network")
        #expect(!html.defaultNavigationPreferences.allowsContentJavaScript)
        #expect(html.userContentController.userScripts.isEmpty)

        let page = WebPageFactory.configuration(for: .url(URL(string: "https://example.com")!), policy: .standard)
        #expect(!page.websiteDataStore.isPersistent)
        #expect(page.loadsSubresources)
        let other = WebPageFactory.configuration(for: .url(URL(string: "https://example.com")!), policy: .standard)
        #expect(page.websiteDataStore !== other.websiteDataStore, "each web view has a store of its own")

        let scripted = WebPageFactory.configuration(for: .html("<p>x</p>"), policy: JSONRenderWebViewPolicy(allowsJavaScript: true))
        #expect(scripted.defaultNavigationPreferences.allowsContentJavaScript)
        #expect(scripted.userContentController.userScripts.map(\.source) == [WebPageFactory.noSensorsScript])
    }

    @Test func navigationsStayWithinThePolicyAndLinksOpenOutside() {
        let policy = JSONRenderWebViewPolicy(allowedHosts: ["example.com"])
        func verdict(_ url: String?, _ type: WKNavigationType = .other, main: Bool? = true, download: Bool = false, html: Bool = false) -> WebNavigationDecider.Verdict {
            WebNavigationDecider.verdict(url: url.flatMap(URL.init(string:)), type: type, mainFrame: main, download: download, isHTML: html, policy: policy)
        }
        // The url, a redirect, a frame.
        #expect(verdict("https://example.com/a") == .allow)
        #expect(verdict("https://other.com/a") == .cancel, "a redirect off the allowed hosts")
        #expect(verdict("https://other.com/frame", main: false) == .cancel)
        #expect(verdict("https://example.com/frame", main: false) == .allow)
        #expect(verdict("https://example.com/a", .reload) == .allow)
        // Taps and forms never navigate.
        #expect(verdict("https://example.com/b", .linkActivated) == .openLink)
        #expect(verdict("https://other.com/b", .linkActivated, main: nil) == .openLink, "a target=_blank link")
        #expect(verdict("https://example.com/form", .formSubmitted) == .cancel)
        #expect(verdict("https://example.com/form", .formResubmitted) == .cancel)
        // No windows, downloads or missing URLs.
        #expect(verdict("https://example.com/popup", main: nil) == .cancel)
        #expect(verdict("https://example.com/file.zip", download: true) == .cancel)
        #expect(verdict(nil) == .cancel)
        // Fixed html stays on its page; empty frames load.
        #expect(verdict("about:blank", html: true) == .allow)
        #expect(verdict("about:srcdoc", main: false, html: true) == .allow)
        #expect(verdict("https://example.com/a", html: true) == .cancel, "a meta refresh away from the html")
        #expect(verdict("https://example.com/frame", main: false, html: true) == .cancel, "no remote frame in fixed html")
        #expect(verdict("file:///etc/hosts", main: false, html: true) == .cancel)
        #expect(WebNavigationDecider.isBlank(URL(string: "about:blank#top")!))
        #expect(!WebNavigationDecider.isBlank(URL(string: "about:blankx")!))
    }

    // MARK: Live WebKit

    /// Records the `openURL` action's urls.
    private final class Opened {
        var urls: [String] = []
    }

    /// A session with one `WebView` element, and a router updated for it like the element does.
    private func routed(
        confirmsLinks: Bool = false, urlPolicy: JSONRenderURLPolicy = .standard
    ) -> (session: FormSession, router: WebLinkRouter, opened: Opened) {
        let props: [String: JSONValue] = ["html": "<p>x</p>"]
        let session = FormSession(spec: screenSpec(["root": ["type": "WebView", "props": .object(props)]]))
        let opened = Opened()
        session.actions.register("openURL") { params, _ in opened.urls.append(params["url"]?.stringValue ?? "") }
        let context = ComponentContext(
            key: "root", element: Element(type: "WebView", props: props), props: Props(props), session: session, bindings: [:]
        )
        let router = WebLinkRouter()
        router.update(context: context, urlPolicy: urlPolicy, confirmsLinks: confirmsLinks)
        return (session, router, opened)
    }

    /// A page built as the element builds it (rule list first), loaded to the end.
    private func load(
        _ content: WebViewComponent.Content, policy: JSONRenderWebViewPolicy = .standard, router: WebLinkRouter
    ) async throws -> WebPage {
        let rules = try await WebContentRules.list(for: content, policy: policy)
        let page = WebPageFactory.page(for: content, policy: policy, rules: rules, router: router)
        switch content {
        case .url(let url): for try await _ in page.load(url) {}
        case .html(let html): for try await _ in page.load(html: html, baseURL: WebPageFactory.blank) {}
        }
        return page
    }

    private static let link = #"<a id="go" href="https://example.com/next">Go</a>"#

    @Test func fixedHTMLLoadsAndAMetaRefreshGoesNowhere() async throws {
        let (_, router, opened) = routed()
        let page = try await load(.html(#"<meta http-equiv="refresh" content="0;url=https://example.com/"><p id="note">Hello</p>"#), router: router)
        try await Task.sleep(for: .milliseconds(500))
        #expect(page.url?.absoluteString == "about:blank", "\(page.url?.absoluteString ?? "nil")")
        let text = try await page.callJavaScript("return document.getElementById('note').textContent") as? String
        #expect(text == "Hello")
        #expect(opened.urls.isEmpty)
    }

    /// Fixed HTML reaches no server: not by subresources, frames, prefetch, preconnect or (with
    /// JavaScript, under a policy that would allow any page) scripts. The server counts connections.
    @Test(arguments: [false, true])
    func fixedHTMLMakesNoOutboundLoads(javaScript: Bool) async throws {
        let server = try await LocalHTTPServer()
        defer { server.stop() }
        let base = "http://127.0.0.1:\(server.port)"
        let ws = "ws://127.0.0.1:\(server.port)"
        let html = """
        <html><head>
        <link rel="preconnect" href="\(base)/preconnect"><link rel="dns-prefetch" href="\(base)/dns">
        <link rel="prefetch" href="\(base)/prefetch"><link rel="preload" as="image" href="\(base)/preload">
        <link rel="stylesheet" href="\(base)/style.css"><style>@import url("\(base)/import.css");
        body { background: url("\(base)/background.png"); } @font-face { font-family: X; src: url("\(base)/font.woff"); }</style>
        <script src="\(base)/script.js"></script>
        </head><body style="font-family: X">
        <img src="\(base)/img.png"><img srcset="\(base)/srcset.png 2x"><video poster="\(base)/poster.png" src="\(base)/video.mp4"></video>
        <iframe src="\(base)/frame"></iframe><iframe srcdoc="<img src='\(base)/srcdoc.png'>"></iframe>
        <object data="\(base)/object"></object><embed src="\(base)/embed">
        <form action="\(base)/form" method="post"><input name="a" value="b"></form>
        <script>
        fetch("\(base)/fetch").catch(() => {});
        new Image().src = "\(base)/image-js.png";
        try { navigator.sendBeacon("\(base)/beacon", "x"); } catch (_) {}
        try { new WebSocket("\(ws)/socket"); } catch (_) {}
        try { const x = new XMLHttpRequest(); x.open("GET", "\(base)/xhr"); x.send(); } catch (_) {}
        try { document.forms[0].submit(); } catch (_) {}
        </script>
        </body></html>
        """
        let anyPage = JSONRenderWebViewPolicy(id: "any-page", allowsJavaScript: javaScript) { _ in .allow }
        let (_, router, _) = routed(confirmsLinks: javaScript)
        let page = try await load(.html(html), policy: anyPage, router: router)
        try await Task.sleep(for: .seconds(2))
        #expect(server.connections == 0, "requests: \(server.paths)")
        #expect(page.url?.absoluteString == "about:blank")
        if javaScript {
            let ran = try await page.callJavaScript("return document.body != null") as? Bool
            #expect(ran == true)
        }
    }

    @Test func allowedHostsBlockSubresourcesFromOtherHosts() async throws {
        let server = try await LocalHTTPServer()
        defer { server.stop() }
        let policy = JSONRenderWebViewPolicy(allowedSchemes: ["http"], allowedHosts: ["localhost"])
        let (_, router, _) = routed()
        _ = try await load(.url(URL(string: "http://localhost:\(server.port)/embed")!), policy: policy, router: router)
        try await Task.sleep(for: .seconds(1))
        #expect(server.paths.contains("/embed"))
        #expect(server.paths.contains("/from-same"), "the allowed host loads: \(server.paths)")
        #expect(!server.paths.contains("/from-ip"), "another host is blocked: \(server.paths)")
    }

    @Test func ruleListsCompileOnceAndAFailureThrows() async throws {
        #expect(WebContentRules.json(for: .url(URL(string: "https://example.com")!), policy: .standard) == nil, "any host: no rules")
        let hosts = try #require(WebContentRules.json(for: .url(URL(string: "https://a.example.com")!), policy: JSONRenderWebViewPolicy(allowedHosts: ["example.com"])))
        #expect(hosts.contains("ignore-previous-rules"))
        let first = try await WebContentRules.list(json: hosts)
        let second = try await WebContentRules.list(json: hosts)
        #expect(first === second)
        await #expect(throws: (any Error).self) { try await WebContentRules.list(json: "[{\"trigger\": {}}]") }
    }

    @Test func serverRedirectsAreCheckedByThePolicy() async throws {
        let server = try await LocalHTTPServer()
        defer { server.stop() }
        let policy = JSONRenderWebViewPolicy(id: "no-blocked") { url in url.path().hasPrefix("/blocked") ? .reject : .allow }
        let (_, router, _) = routed()
        let allowed = try await load(.url(server.url("/redirect?to=/ok")), policy: policy, router: router)
        #expect(allowed.url?.path() == "/ok")
        await #expect(throws: (any Error).self) {
            _ = try await load(.url(server.url("/redirect?to=/blocked")), policy: policy, router: router)
        }
        #expect(!server.paths.contains("/blocked"), "\(server.paths)")
    }

    @Test func aTappedLinkOpensOutsideAndTheWebViewStays() async throws {
        let (_, router, opened) = routed()
        let page = try await load(.html(Self.link), router: router)
        _ = try await page.callJavaScript("document.getElementById('go').click()")
        #expect(await eventually(timeout: .seconds(3)) { opened.urls == ["https://example.com/next"] }, "\(opened.urls)")
        #expect(page.url?.absoluteString == "about:blank")
    }

    @Test func linksUseTheCurrentURLPolicyAndALiveElement() async throws {
        let (session, router, opened) = routed()
        let page = try await load(.html(Self.link), router: router)
        // The host changes its URL policy while the page is mounted: the next tap uses the new one.
        let context = try #require(router.context)
        router.update(context: context, urlPolicy: JSONRenderURLPolicy(allowedSchemes: []), confirmsLinks: false)
        _ = try await page.callJavaScript("document.getElementById('go').click()")
        try await Task.sleep(for: .milliseconds(300))
        #expect(opened.urls.isEmpty, "rejected by the current policy")

        // The element leaves the spec: nothing opens any more.
        try await Task.sleep(for: .seconds(1.1))
        router.update(context: context, urlPolicy: .standard, confirmsLinks: false)
        session.spec = screenSpec(["other": ["type": "Text", "props": ["content": "gone"]]], root: "other")
        #expect(!router.isLive)
        _ = try await page.callJavaScript("document.getElementById('go').click()")
        try await Task.sleep(for: .milliseconds(300))
        #expect(opened.urls.isEmpty)
    }

    @Test func withJavaScriptAScriptedLinkNeedsTheUsersConfirmation() async throws {
        let scripted = JSONRenderWebViewPolicy(allowsJavaScript: true)
        let (session, router, opened) = routed(confirmsLinks: true)
        let page = try await load(.html(Self.link + "<script>document.getElementById('go').click()</script>"), policy: scripted, router: router)
        #expect(await eventually(timeout: .seconds(3)) { session.confirmation != nil }, "the page's own click asks first")
        #expect(session.confirmation?.message == "example.com/next")
        #expect(opened.urls.isEmpty)
        session.resolveConfirmation(false)
        try await Task.sleep(for: .milliseconds(200))
        #expect(opened.urls.isEmpty, "cancelled: nothing opens")

        try await Task.sleep(for: .seconds(1.1))
        _ = try await page.callJavaScript("document.getElementById('go').click()")
        #expect(await eventually(timeout: .seconds(3)) { session.confirmation != nil })
        session.resolveConfirmation(true)
        #expect(await eventually(timeout: .seconds(3)) { opened.urls == ["https://example.com/next"] })
    }

    @Test func withJavaScriptCameraMicrophoneAndLocationAreDenied() async throws {
        let server = try await LocalHTTPServer()
        defer { server.stop() }
        let scripted = JSONRenderWebViewPolicy(id: "local-js", allowsJavaScript: true) { _ in .allow }
        let (_, router, _) = routed(confirmsLinks: true)
        let page = try await load(.url(server.url("/media")), policy: scripted, router: router)
        let media = try await page.callJavaScript("""
        if (!navigator.mediaDevices) return "unavailable";
        const timeout = new Promise(resolve => setTimeout(() => resolve("timeout"), 3000));
        const asked = navigator.mediaDevices.getUserMedia({ video: true, audio: true }).then(() => "granted", error => error.name);
        return await Promise.race([asked, timeout]);
        """) as? String
        #expect(media == "NotAllowedError", "\(media ?? "nil")")
        let location = try await page.callJavaScript("""
        const timeout = new Promise(resolve => setTimeout(() => resolve("timeout"), 3000));
        const asked = new Promise(resolve => navigator.geolocation.getCurrentPosition(() => resolve("granted"), error => resolve(String(error.code))));
        return await Promise.race([asked, timeout]);
        """) as? String
        #expect(location == "1")
    }

    @Test func linksOpenAtMostOnceASecond() {
        var throttle = LinkThrottle()
        let start = ContinuousClock.now
        let admitted = [0, 200, 999, 1_000, 1_500, 2_100].map { throttle.admit(at: start + .milliseconds($0)) }
        #expect(admitted == [true, false, false, true, false, true])
    }

    #if os(macOS)
    private func host(_ props: [String: JSONValue], policy: JSONRenderWebViewPolicy = .standard) -> InteractionHost {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["web"]],
            "web": ["type": "WebView", "props": .object(props)],
        ]))
        return InteractionHost(JSONRenderView(session: session).jsonRenderRegistry(.screen).jsonRenderWebViewPolicy(policy))
    }

    private func shows(_ text: String, in host: InteractionHost) async throws {
        _ = try await host.wait { host.nodes().first { $0.label?.contains(text) == true } }
    }

    @Test func turnedOffByTheHost() async throws {
        let host = host(["html": "<p>Hello</p>"], policy: .disabled)
        defer { host.close() }
        try await shows("Web content is turned off", in: host)
    }

    @Test(arguments: [
        ["url": "http://example.com"],
        ["url": "https://example.com", "html": "<p>both</p>"],
        ["url": "https://other.com"],
    ] as [[String: JSONValue]])
    func aPageItCannotShowShowsTheFailureState(_ props: [String: JSONValue]) async throws {
        let host = host(props, policy: JSONRenderWebViewPolicy(allowedHosts: ["example.com"]))
        defer { host.close() }
        try await shows("Couldn't load this page", in: host)
    }

    @Test func htmlRendersInAWebView() async throws {
        let host = host(["html": "<p>Hello</p>", "height": 120])
        defer { host.close() }
        let web = try await host.view(WKWebView.self)
        #expect(!web.configuration.websiteDataStore.isPersistent)
        #expect(abs(web.frame.height - 120) < 1, "\(web.frame)")
    }
    #endif
}
