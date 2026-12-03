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

    @Test func boundsCountUnicodeScalarsWithAByteCeiling() {
        let limit = ShareLinkComponent.textLimit
        #expect(limit.scalars == 4_000 && limit.bytes == 12_000)
        #expect(ShareLinkComponent.parse(props(["text": .string(String(repeating: "a", count: 4_000))])) != nil)
        #expect(ShareLinkComponent.parse(props(["text": .string(String(repeating: "a", count: 4_001))])) == nil)
        // A decomposed "é" is one grapheme but two scalars: counted as two, as the validator counts code points.
        let decomposed = "e\u{301}"
        #expect(ShareLinkComponent.parse(props(["text": .string(String(repeating: decomposed, count: 2_000))])) != nil)
        #expect(ShareLinkComponent.parse(props(["text": .string(String(repeating: decomposed, count: 2_000) + "a")])) == nil)
        // 3,000 four-byte scalars are within the scalar count but over 12,000 bytes.
        #expect(ShareLinkComponent.parse(props(["text": .string(String(repeating: "😀", count: 3_000))])) != nil)
        #expect(ShareLinkComponent.parse(props(["text": .string(String(repeating: "😀", count: 3_001))])) == nil)
        let url: JSONValue = "https://example.com"
        #expect(ShareLinkComponent.parse(props(["url": url, "subject": .string(String(repeating: "s", count: 201))])) == nil)
        #expect(ShareLinkComponent.parse(props(["url": url, "message": .string(String(repeating: "m", count: 1_001))])) == nil)
        #expect(ShareLinkComponent.parse(props(["url": url, "subject": .string(String(repeating: "s", count: 200))])) != nil)
    }

    @Test func theSharePolicyDecidesAndTheURLPolicyIsNeverAsked() {
        let https = props(["url": "https://example.com/a"])
        #expect(ShareLinkComponent.share(https, policy: .standard) != nil)
        #expect(ShareLinkComponent.share(props(["text": "Hi"]), policy: .standard) != nil)
        for url in ["http://example.com", "mailto:a@example.com", "javascript:alert(1)", "myapp://x", "https:///nohost"] {
            #expect(ShareLinkComponent.share(props(["url": .string(url)]), policy: .standard) == nil, "\(url)")
        }
        #expect(ShareLinkComponent.share(https, policy: .disabled) == nil)
        #expect(ShareLinkComponent.share(props(["text": "Hi"]), policy: .disabled) == nil)
        #expect(ShareLinkComponent.share(props(["text": "Hi"]), policy: JSONRenderSharePolicy(allowsText: false)) == nil)
        #expect(ShareLinkComponent.share(props(["url": "http://example.com"]), policy: JSONRenderSharePolicy(allowedSchemes: ["http", "https"])) != nil)

        let onlyExample = JSONRenderSharePolicy { request in
            if case .url(let url) = request.item { return url.host() == "example.com" }
            return request.subject == "ok"
        }
        #expect(ShareLinkComponent.share(https, policy: onlyExample) != nil)
        #expect(ShareLinkComponent.share(props(["url": "https://other.com"]), policy: onlyExample) == nil)
        #expect(ShareLinkComponent.share(props(["text": "Hi", "subject": "ok"]), policy: onlyExample) != nil)
        #expect(ShareLinkComponent.share(props(["text": "Hi"]), policy: onlyExample) == nil)
        #expect(ShareLinkComponent.share(props(["text": .string(String(repeating: "a", count: 4_001))]), policy: JSONRenderSharePolicy { _ in true }) == nil,
                "limits come before any policy")
    }

    @Test func contextMenusDrawShareItemsWithTheRegistrysRenderer() {
        let policy = JSONRenderSharePolicy.disabled
        guard case .builtIn(let used)? = ShareItem(registry: .screen, policy: policy) else {
            Issue.record("the screen registry draws the built-in ShareLink")
            return
        }
        #expect(ShareLinkComponent.share(props(["text": "Hi"]), policy: used) == nil, "with the environment's policy")
        let overridden = ComponentRegistry.screen.registering("ShareLink") { _ in Text("Mine") }
        guard case .host? = ShareItem(registry: overridden, policy: .standard) else {
            Issue.record("an overriding host renderer draws the item")
            return
        }
        var removed = ComponentRegistry.screen
        removed.unregister("ShareLink")
        #expect(ShareItem(registry: removed, policy: .standard) == nil, "no renderer: the item is left out")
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
    private func host(_ share: [String: JSONValue], policy: JSONRenderSharePolicy = .standard) -> InteractionHost {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["share"]],
            "share": ["type": "ShareLink", "props": .object(share)],
        ]))
        return InteractionHost(JSONRenderView(session: session).jsonRenderRegistry(.screen).jsonRenderSharePolicy(policy))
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
        ["url": "http://example.com"],
        ["url": "https://example.com", "text": "both"],
        ["text": .string(String(repeating: "a", count: 4_001))],
    ] as [[String: JSONValue]])
    func aShareItCannotMakeRendersDisabled(_ share: [String: JSONValue]) async throws {
        let host = host(share)
        defer { host.close() }
        let button = try await host.wait { host.nodes().first { $0.label == "Share" && $0.role == NSAccessibility.Role.button.rawValue } }
        #expect(enabled(button) == false)
    }

    @Test func aDisabledSharePolicyDisablesEveryShare() async throws {
        let host = host(["text": "Hello"], policy: .disabled)
        defer { host.close() }
        let button = try await host.wait { host.nodes().first { $0.label == "Share" && $0.role == NSAccessibility.Role.button.rawValue } }
        #expect(enabled(button) == false)
    }
    #endif
}
