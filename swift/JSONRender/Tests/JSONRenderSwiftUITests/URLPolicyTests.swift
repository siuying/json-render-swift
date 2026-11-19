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

/// Reports the `openURL` action of its environment.
private struct OpenURLReader: View {
    @Environment(\.openURL) private var openURL
    let report: (OpenURLAction) -> Void

    var body: some View {
        let _ = report(openURL)
        Color.clear.frame(width: 1, height: 1)
    }
}
