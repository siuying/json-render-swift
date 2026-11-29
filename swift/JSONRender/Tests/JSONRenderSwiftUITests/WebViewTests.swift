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
        #expect(scripted.userContentController.userScripts.map(\.source) == [WebPageFactory.noGeolocationScript])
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
        #expect(verdict("https://example.com/frame", main: false, html: true) == .allow)
        #expect(verdict("file:///etc/hosts", main: false, html: true) == .cancel)
        #expect(WebNavigationDecider.isBlank(URL(string: "about:blank#top")!))
        #expect(!WebNavigationDecider.isBlank(URL(string: "about:blankx")!))
    }

    @Test func fixedHTMLLoadsAndAMetaRefreshGoesNowhere() async throws {
        var opened: [URL] = []
        let content = WebViewComponent.Content.html(#"<meta http-equiv="refresh" content="0;url=https://example.com/"><p id="note">Hello</p>"#)
        let page = WebPageFactory.page(for: content, policy: .standard) { opened.append($0) }
        if case .html(let html) = content {
            for try await _ in page.load(html: html, baseURL: WebPageFactory.blank) {}
        }
        try await Task.sleep(for: .milliseconds(500))
        #expect(page.url?.absoluteString == "about:blank", "\(page.url?.absoluteString ?? "nil")")
        let text = try await page.callJavaScript("return document.getElementById('note').textContent") as? String
        #expect(text == "Hello")
        let scripts = try await page.callJavaScript("return typeof window.open") as? String
        #expect(scripts == "function", "the app can still evaluate script; page scripts are what is off")
        #expect(opened.isEmpty)
    }

    @Test func aTappedLinkOpensOutsideAndTheWebViewStays() async throws {
        var opened: [URL] = []
        let page = WebPageFactory.page(for: .html("<a id=\"go\" href=\"https://example.com/next\">Go</a>"), policy: .standard) { opened.append($0) }
        for try await _ in page.load(html: "<a id=\"go\" href=\"https://example.com/next\">Go</a>", baseURL: WebPageFactory.blank) {}
        _ = try await page.callJavaScript("document.getElementById('go').click()")
        try await Task.sleep(for: .milliseconds(300))
        #expect(page.url?.absoluteString == "about:blank")
        #expect(opened.map(\.absoluteString) == ["https://example.com/next"], "a link activation goes to onLink, not the web view")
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
