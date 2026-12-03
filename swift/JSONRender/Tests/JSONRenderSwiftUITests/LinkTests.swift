import Foundation
import SwiftUI
import Testing
@testable import JSONRenderSwiftUI
#if os(macOS)
import AppKit
#endif

/// `Link`: which urls it opens, the URL policy (source `.link`) and the `openURL` action a host
/// intercepts, and how a link that can't open renders.
@Suite("Link", .serialized)
@MainActor
struct LinkTests {
    @Test func parsesOnlyAbsoluteURLsWithinTheLengthLimit() {
        #expect(LinkComponent.target("https://example.com/terms")?.host() == "example.com")
        #expect(LinkComponent.target("mailto:help@example.com") != nil)
        #expect(LinkComponent.target(nil) == nil)
        #expect(LinkComponent.target("") == nil)
        #expect(LinkComponent.target("/terms") == nil, "a relative path has no scheme")
        #expect(LinkComponent.target("not a url") == nil)
        #expect(LinkComponent.target("https:") == nil, "an https URL needs a host")
        #expect(LinkComponent.target("https:/relative") == nil)
        #expect(LinkComponent.target("HTTPS:example.com") == nil)
        #expect(LinkComponent.target("https://") == nil)
        #expect(LinkComponent.target("https://example.com/" + String(repeating: "a", count: 2_100)) == nil)
    }

    @Test func theSchemePolicyDecidesWithoutRunningAnything() {
        let standard = JSONRenderURLPolicy.standard
        #expect(standard.schemeAllows(URL(string: "https://example.com")!, from: .link) == true)
        #expect(standard.schemeAllows(URL(string: "mailto:a@example.com")!, from: .link) == true)
        #expect(standard.schemeAllows(URL(string: "javascript:alert(1)")!, from: .link) == false)
        #expect(standard.schemeAllows(URL(string: "tel:123")!, from: .link) == false)
        // A Link gets https and mailto from the default policy; Markdown keeps http.
        let http = URL(string: "http://example.com")!
        #expect(standard.schemeAllows(http, from: .link) == false)
        #expect(standard.decision(for: http, from: .link) == .reject)
        #expect(standard.decision(for: http, from: .markdownLink) == .allow)
        // A host's own policy applies to links as it says, the default schemes included.
        #expect(JSONRenderURLPolicy().decision(for: http, from: .link) == .allow)
        #expect(JSONRenderURLPolicy(allowedSchemes: ["https", "http"]).schemeAllows(http, from: .link) == true)
        var asked = 0
        let custom = JSONRenderURLPolicy { _, _ in
            asked += 1
            return .allow
        }
        #expect(custom.schemeAllows(URL(string: "myapp://x")!, from: .link) == nil, "a custom policy decides only on a tap")
        #expect(asked == 0)
    }

    @Test func hintsSayWhereALinkGoes() {
        #expect(LinkComponent.hint(URL(string: "https://example.com/help")!) == "Opens example.com")
        #expect(LinkComponent.hint(URL(string: "mailto:help@example.com?subject=Hi")!) == "Writes an email to help@example.com")
    }

    #if os(macOS)
    private func spec(_ url: JSONValue, style: String? = nil) -> Spec {
        var props: [String: JSONValue] = ["label": "Help", "url": url]
        if let style { props["style"] = .string(style) }
        return screenSpec([
            "root": ["type": "VStack", "children": ["link"]],
            "link": ["type": "Link", "props": .object(props)],
        ])
    }

    private func host(_ session: FormSession, policy: JSONRenderURLPolicy = .standard) -> InteractionHost {
        InteractionHost(JSONRenderView(session: session).jsonRenderRegistry(.screen).jsonRenderURLPolicy(policy))
    }

    /// The node of the link labelled "Help" (a link, or a button while disabled; static text when inline and disabled).
    private func help(in host: InteractionHost) async throws -> AccessibilityObject {
        try await host.wait { host.nodes().first { $0.label == "Help" && $0.role != nil } }
    }

    @Test(arguments: ["inline", "bordered", "borderedProminent"])
    func aTapRunsTheOpenURLActionAHostIntercepts(_ style: String) async throws {
        let session = FormSession(spec: spec("https://example.com/help", style: style))
        var opened: [String] = []
        session.actions.register("openURL") { params, _ in opened.append(params["url"]?.stringValue ?? "") }
        let host = host(session)
        defer { host.close() }
        let link = try await help(in: host)
        #expect(link.role == NSAccessibility.Role.link.rawValue, "read as a link, not a button: \(link.role ?? "nil")")
        try link.press()
        #expect(await eventually { opened == ["https://example.com/help"] })
    }

    @Test func thePolicySeesTheLinkSourceAndCanHandleTheURLItself() async throws {
        let session = FormSession(spec: spec("myapp://orders/42"))
        var opened: [String] = []
        session.actions.register("openURL") { params, _ in opened.append(params["url"]?.stringValue ?? "") }
        var decided: [(String, JSONRenderURLPolicy.Source)] = []
        let policy = JSONRenderURLPolicy { url, source in
            decided.append((url.absoluteString, source))
            return url.scheme == "myapp" ? .handled : JSONRenderURLPolicy.standard.decision(for: url, from: source)
        }
        let host = host(session, policy: policy)
        defer { host.close() }
        let link = try await help(in: host)
        #expect(decided.isEmpty, "rendering asks a custom policy nothing")
        try link.press()
        #expect(await eventually { decided.count == 1 })
        #expect(decided.first?.0 == "myapp://orders/42")
        #expect(decided.first?.1 == .link)
        for _ in 0..<20 { await Task.yield() }
        #expect(opened.isEmpty, "a handled URL runs no openURL")
    }

    @Test func aHostPolicyCanAllowHTTPLinks() async throws {
        let session = FormSession(spec: spec("http://example.com/help", style: "bordered"))
        var opened: [String] = []
        session.actions.register("openURL") { params, _ in opened.append(params["url"]?.stringValue ?? "") }
        let host = host(session, policy: JSONRenderURLPolicy(allowedSchemes: ["http", "https", "mailto"]))
        defer { host.close() }
        let link = try await help(in: host)
        #expect(link.role == NSAccessibility.Role.link.rawValue)
        try link.press()
        #expect(await eventually { opened == ["http://example.com/help"] })
    }

    @Test(arguments: [
        ("javascript:alert(1)", "inline"), ("tel:123", "bordered"), ("/help", "inline"), ("", "borderedProminent"),
        ("http://example.com/help", "inline"), ("http://example.com/help", "bordered"), ("https:/help", "inline"), ("https:", "bordered"),
    ])
    func aURLThatCannotOpenRendersDisabled(_ url: String, _ style: String) async throws {
        let session = FormSession(spec: spec(.string(url), style: style))
        var opened = 0
        session.actions.register("openURL") { _, _ in opened += 1 }
        let host = host(session)
        defer { host.close() }
        let node = try await help(in: host)
        #expect(node.role != NSAccessibility.Role.link.rawValue, "\(url) is not offered as a link")
        if style == "inline" {
            #expect(node.role == NSAccessibility.Role.staticText.rawValue, "an inline link that can't open is plain text")
        } else {
            let enabled = node.object.value(forKey: "accessibilityEnabled") as? Bool
            #expect(enabled == false, "a button style that can't open is disabled")
        }
        try? node.press()
        for _ in 0..<20 { await Task.yield() }
        #expect(opened == 0)
    }

    @Test func aNonStringURLRendersDisabled() async throws {
        let session = FormSession(spec: spec(["nested": true]))
        let host = host(session)
        defer { host.close() }
        let node = try await help(in: host)
        #expect(node.role == NSAccessibility.Role.staticText.rawValue)
    }
    #endif
}
