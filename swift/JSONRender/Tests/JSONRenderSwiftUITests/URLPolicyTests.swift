import Foundation
import SwiftUI
import Testing
@testable import JSONRenderSwiftUI

/// Markdown links go through ``JSONRenderURLPolicy`` before the `openURL` action runs.
@Suite("URL policy")
@MainActor
struct URLPolicyTests {
    /// Taps `links` through a Markdown link action and returns what reached the `openURL` action
    /// and the session's opener.
    private func tap(_ links: [String], policy: JSONRenderURLPolicy = .standard) async -> [String] {
        let session = FormSession()
        let opened = Recorder<String>()
        // No host `openURL` handler: allowed links reach the session's opener (the system by default).
        session.urlOpener = { opened.values.append($0.absoluteString) }
        let action = MarkdownComponent.linkAction(session: session, policy: policy)
        for link in links {
            action(URL(string: link)!)
        }
        for _ in 0..<100 { await Task.yield() }
        return opened.values
    }

    private static let hostile = [
        "javascript:alert(1)", "file:///etc/passwd", "tel:+15551234567", "sms:123", "myapp://pay?amount=100",
        "data:text/html,hi", "relative/path", "//example.com/protocol-relative", "x-apple-reminderkit://open",
    ]

    @Test func defaultPolicyRejectsOtherSchemes() async {
        #expect(await tap(Self.hostile).isEmpty)
        for link in Self.hostile {
            #expect(JSONRenderURLPolicy.standard.decision(for: URL(string: link)!, from: .markdownLink) == .reject, "\(link)")
        }
    }

    @Test func defaultPolicyAllowsWebAndMail() async {
        let links = ["https://example.com/terms", "http://example.com", "mailto:help@example.com", "HTTPS://EXAMPLE.COM"]
        #expect(await tap(links) == links)
    }

    @Test func hostsCanWidenOrNarrowTheSchemes() async {
        let widened = JSONRenderURLPolicy(allowedSchemes: ["https", "MyApp"])
        #expect(await tap(["myapp://pay", "https://example.com", "http://example.com", "javascript:x"], policy: widened)
            == ["myapp://pay", "https://example.com"])
        let narrowed = JSONRenderURLPolicy(allowedSchemes: [])
        #expect(await tap(["https://example.com"], policy: narrowed).isEmpty)
    }

    @Test func hostsCanInterceptLinks() async {
        let routed = Recorder<String>()
        let policy = JSONRenderURLPolicy { url, source in
            #expect(source == .markdownLink)
            if url.scheme == "myapp" {
                routed.values.append(url.absoluteString)
                return .handled
            }
            return JSONRenderURLPolicy.standard.decision(for: url, from: source)
        }
        #expect(await tap(["myapp://route/1", "https://example.com", "javascript:x"], policy: policy) == ["https://example.com"])
        #expect(routed.values == ["myapp://route/1"])
    }

    /// Markdown installs its link handling with ``MarkdownLinkHandling``, which reads the
    /// environment's policy.
    @Test func theEnvironmentPolicyReachesMarkdownLinks() throws {
        let session = FormSession()
        let seen = Recorder<JSONRenderURLPolicy.Source>()
        let policy = JSONRenderURLPolicy { _, source in
            seen.values.append(source)
            return .handled
        }
        var installed: OpenURLAction?
        _ = ScreenHosting.fittingSize(
            OpenURLReader { installed = $0 }
                .modifier(MarkdownLinkHandling(session: session))
                .jsonRenderURLPolicy(policy)
        )
        let action = try #require(installed)
        action(URL(string: "myapp://x")!)
        #expect(seen.values == [.markdownLink])
    }
}

extension URLPolicyTests {
    /// The link handling `MarkdownComponent.body` installs (taken from the view it builds, not
    /// constructed by the test) drives the policy and the `openURL` action.
    @Test func theMarkdownRendererRoutesLinks() async throws {
        let session = FormSession(spec: screenSpec(["root": ["type": "Markdown", "props": ["content": "[Terms](https://example.com/terms)"]]]))
        let opened = Recorder<String>()
        session.urlOpener = { opened.values.append($0.absoluteString) }
        let element = try #require(session.spec?.elements["root"])
        let context = ComponentContext(key: "root", element: element, props: Props(element.props), session: session, bindings: [:])
        #expect(ComponentRegistry.screen.contracts["Markdown"] == MarkdownComponent.contract, "the screen registry renders MarkdownComponent")
        let found = firstModifier(of: MarkdownLinkHandling.self, in: MarkdownComponent(context: context).body)
        // Only a boolean goes into the expectation: describing the view on failure traps.
        let installsLinkHandling = found != nil
        #expect(installsLinkHandling, "Markdown's body installs MarkdownLinkHandling")
        guard let handling = found else { return }

        // Links the policy rejects or handles never reach the system's openURL above the view.
        let system = Recorder<String>()
        let policy = JSONRenderURLPolicy { url, _ in
            url.scheme == "myapp" ? .handled : JSONRenderURLPolicy.standard.decision(for: url, from: .markdownLink)
        }
        var installed: OpenURLAction?
        _ = ScreenHosting.fittingSize(
            OpenURLReader { installed = $0 }
                .modifier(handling)
                .jsonRenderURLPolicy(policy)
                .environment(\.openURL, OpenURLAction { system.values.append($0.absoluteString); return .handled })
        )
        let action = try #require(installed)
        for link in ["https://example.com/terms", "javascript:alert(1)", "myapp://route"] {
            action(URL(string: link)!)
        }
        for _ in 0..<100 { await Task.yield() }
        #expect(opened.values == ["https://example.com/terms"])
        #expect(system.values.isEmpty)
    }

    /// The explicit `openURL` action is not filtered by the policy: a host that handles a custom
    /// scheme still receives it.
    @Test func theOpenURLActionStillAcceptsHostHandledSchemes() async {
        let spec = Spec(json: [
            "root": "pay",
            "elements": ["pay": ["type": "Button", "props": ["label": "Pay"],
                                 "on": ["press": ["action": "openURL", "params": ["url": "myapp://pay?amount=100"]]]]],
        ])
        let session = FormSession(spec: spec)
        let opened = Recorder<String>()
        session.urlOpener = { opened.values.append($0.absoluteString) }
        await session.emit("press", from: "pay")
        #expect(opened.values == ["myapp://pay?amount=100"])

        let handled = Recorder<String>()
        session.actions.register("openURL") { params, _ in handled.values.append(params["url"]?.stringValue ?? "") }
        await session.emit("press", from: "pay")
        #expect(handled.values == ["myapp://pay?amount=100"])
        #expect(opened.values.count == 1, "a host handler replaces the built-in")
    }

    #if os(macOS)
    /// Pressing the rendered forms Button under a policy that rejects every scheme still runs the
    /// `openURL` action.
    @Test func aRenderedOpenURLButtonIgnoresThePolicy() async throws {
        let session = FormSession(spec: Spec(json: [
            "root": "pay",
            "elements": ["pay": ["type": "Button", "props": ["label": "Pay"],
                                 "on": ["press": ["action": "openURL", "params": ["url": "myapp://pay"]]]]],
        ]))
        let opened = Recorder<String>()
        session.urlOpener = { opened.values.append($0.absoluteString) }
        let host = InteractionHost(JSONRenderView(session: session).jsonRenderURLPolicy(JSONRenderURLPolicy(allowedSchemes: [])))
        defer { host.close() }
        try await host.node(role: "AXButton").press()
        for _ in 0..<100 where opened.values.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(opened.values == ["myapp://pay"])
    }
    #endif
}

/// The first modifier of type `M` in the `ModifiedContent` chain of `view` (outermost first).
private func firstModifier<M>(of type: M.Type, in view: Any) -> M? {
    var current: Any? = view
    while let value = current {
        let mirror = Mirror(reflecting: value)
        if let modifier = mirror.descendant("modifier") as? M { return modifier }
        current = mirror.descendant("content")
    }
    return nil
}

/// Reports the `openURL` action of its environment.
private struct OpenURLReader: View {
    @Environment(\.openURL) private var openURL
    let report: (OpenURLAction) -> Void

    var body: some View {
        let _ = report(openURL)
        Color.clear.frame(width: 1, height: 1)
    }
}
