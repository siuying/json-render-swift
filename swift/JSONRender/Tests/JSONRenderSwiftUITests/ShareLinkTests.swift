import Foundation
import SwiftUI
import Testing
@testable import JSONRenderSwiftUI
#if os(macOS)
import AppKit
#endif

/// `ShareLink`: what it shares, the limits, the URL policy (source `.share`) and where it is drawn.
@Suite("ShareLink", .serialized)
@MainActor
struct ShareLinkTests {
    private func props(_ values: [String: JSONValue]) -> Props {
        Props(values)
    }

    @Test func sharesExactlyOneURLOrText() {
        let url = ShareLinkComponent.parse(props(["url": "https://example.com/stores/1", "subject": "Harbour", "message": ""]))
        #expect(url == .init(item: .url(URL(string: "https://example.com/stores/1")!), subject: "Harbour", message: nil))
        let text = ShareLinkComponent.parse(props(["text": "Meet at Harbour Street"]))
        #expect(text?.item == .text("Meet at Harbour Street"))
        #expect(ShareLinkComponent.parse(props([:])) == nil, "neither")
        #expect(ShareLinkComponent.parse(props(["url": "https://example.com", "text": "Hi"])) == nil, "both")
        #expect(ShareLinkComponent.parse(props(["text": ""])) == nil, "empty text")
        #expect(ShareLinkComponent.parse(props(["url": "/stores/1"])) == nil, "a relative url")
        #expect(ShareLinkComponent.parse(props(["url": .string("https://example.com/" + String(repeating: "a", count: 2_100))])) == nil)
    }

    @Test func boundsTextSubjectAndMessage() {
        let limit = ShareLinkComponent.maxTextLength
        #expect(ShareLinkComponent.parse(props(["text": .string(String(repeating: "a", count: limit))])) != nil)
        #expect(ShareLinkComponent.parse(props(["text": .string(String(repeating: "a", count: limit + 1))])) == nil)
        let url: JSONValue = "https://example.com"
        #expect(ShareLinkComponent.parse(props(["url": url, "subject": .string(String(repeating: "s", count: 201))])) == nil)
        #expect(ShareLinkComponent.parse(props(["url": url, "message": .string(String(repeating: "m", count: 1_001))])) == nil)
        #expect(ShareLinkComponent.parse(props(["url": url, "subject": .string(String(repeating: "s", count: 200))])) != nil)
    }

    @Test func theURLPolicyDecidesWithTheShareSource() {
        let https = props(["url": "https://example.com/a"])
        #expect(ShareLinkComponent.share(https, policy: .standard) != nil)
        #expect(ShareLinkComponent.share(props(["url": "javascript:alert(1)"]), policy: .standard) == nil)
        #expect(ShareLinkComponent.share(props(["url": "myapp://x"]), policy: .standard) == nil)
        #expect(ShareLinkComponent.share(props(["url": "https://example.com"]), policy: JSONRenderURLPolicy(allowedSchemes: [])) == nil)

        var sources: [JSONRenderURLPolicy.Source] = []
        let onlyExample = JSONRenderURLPolicy { url, source in
            sources.append(source)
            return url.host() == "example.com" ? .allow : .handled
        }
        #expect(ShareLinkComponent.share(https, policy: onlyExample) != nil)
        #expect(ShareLinkComponent.share(props(["url": "https://other.com"]), policy: onlyExample) == nil, ".handled shares nothing")
        #expect(sources == [.share, .share])
        #expect(ShareLinkComponent.share(props(["text": "Hi"]), policy: onlyExample) != nil, "text never asks the URL policy")
        #expect(sources.count == 2)
    }

    @Test func contextMenusTakeShareItemsAndSwipeGroupsDoNot() throws {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["card"]],
            "card": ["type": "Card", "children": ["title", "menu"]],
            "title": ["type": "Text", "props": ["content": "Harbour"]],
            "menu": ["type": "ContextMenu", "children": ["share", "pin"]],
            "share": ["type": "ShareLink", "props": ["url": "https://example.com/a"]],
            "pin": ["type": "Button", "props": ["label": "Pin"]],
        ]))
        let card: InstancePath = ["root", "card"]
        let menu = try #require(session.planNode(at: card)?.children.first { $0.key == "menu" })
        let menuItems = AttachedButton.items(of: menu, in: card, session: session, dialogRoot: nil, allowsShare: true)
        #expect(menuItems.map(\.child.key) == ["share", "pin"])
        #expect(menuItems.map(\.isShare) == [true, false])
        #expect(menuItems.map(\.accessibilityName) == [nil, "Pin"], "a share item is not an accessibility action")
        let swipeItems = AttachedButton.items(of: menu, in: card, session: session, dialogRoot: nil)
        #expect(swipeItems.map(\.child.key) == ["pin"])
    }

    #if os(macOS)
    private func host(_ share: [String: JSONValue], policy: JSONRenderURLPolicy = .standard) -> InteractionHost {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["share"]],
            "share": ["type": "ShareLink", "props": .object(share)],
        ]))
        return InteractionHost(JSONRenderView(session: session).jsonRenderRegistry(.screen).jsonRenderURLPolicy(policy))
    }

    private func enabled(_ node: AccessibilityObject) -> Bool? {
        node.object.responds(to: NSSelectorFromString("isAccessibilityEnabled"))
            ? node.object.value(forKey: "accessibilityEnabled") as? Bool : nil
    }

    @Test func anAllowedShareIsAnEnabledButtonWithItsLabel() async throws {
        let host = host(["label": "Share store", "url": "https://example.com/a"])
        defer { host.close() }
        let button = try await host.wait { host.nodes().first { $0.label == "Share store" && $0.role != nil && $0.role != NSAccessibility.Role.staticText.rawValue } }
        #expect(enabled(button) != false)
    }

    @Test(arguments: [
        ["url": "javascript:alert(1)"],
        ["url": "https://example.com", "text": "both"],
        ["text": .string(String(repeating: "a", count: 4_001))],
    ] as [[String: JSONValue]])
    func aShareItCannotMakeRendersDisabled(_ share: [String: JSONValue]) async throws {
        let host = host(share)
        defer { host.close() }
        let button = try await host.wait { host.nodes().first { $0.label == "Share" && $0.role == NSAccessibility.Role.button.rawValue } }
        #expect(enabled(button) == false)
    }
    #endif
}
