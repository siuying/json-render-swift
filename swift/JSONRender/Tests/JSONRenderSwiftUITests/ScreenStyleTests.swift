import Foundation
import SwiftUI
import Testing
@testable import JSONRenderSwiftUI

@Suite("Screen style tokens and modifiers")
@MainActor
struct ScreenStyleTests {
    private func style(_ props: [String: JSONValue], defaults: [String: JSONValue] = [:]) -> ElementStyle {
        ElementStyle(props: Props(props), defaults: defaults)
    }

    @Test func parsesTokensAndIgnoresUnknownValues() {
        let parsed = style([
            "padding": "md", "background": "surface", "cornerRadius": "full", "foreground": "danger",
            "opacity": 0.5, "accessibilityLabel": "Total", "accessibilityHidden": false,
        ])
        #expect(parsed.padding == .init(top: .md, leading: .md, bottom: .md, trailing: .md))
        #expect(parsed.background == .surface)
        #expect(parsed.cornerRadius == .full)
        #expect(parsed.foreground == .danger)
        #expect(parsed.opacity == 0.5)
        #expect(parsed.accessibilityLabel == "Total")
        #expect(!parsed.accessibilityHidden)

        let junk = style(["padding": 12, "background": "#ff0000", "cornerRadius": 8, "foreground": "red", "frame": "fill"])
        #expect(junk.isEmpty)
        #expect(style([:]).isEmpty)
        #expect(style(["padding": nil, "frame": nil]).isEmpty)
        #expect(style(["opacity": 7]).opacity == 1)
        #expect(style(["opacity": -1]).opacity == 0)
    }

    @Test func edgePaddingOverridesAxes() {
        let parsed = style(["padding": ["horizontal": "lg", "vertical": "xs", "top": "xl", "trailing": "bogus"]])
        #expect(parsed.padding == .init(top: .xl, leading: .lg, bottom: .xs, trailing: .lg))
        #expect(style(["padding": ["horizontal": 12]]).padding == nil)
    }

    @Test func framesAreClampedAndConsistent() throws {
        let fill = try #require(style(["frame": ["maxWidth": "fill", "alignment": "topLeading"]]).frame)
        #expect(fill.maxWidth == .infinity)
        #expect(fill.alignment == .topLeading)

        let hostile = try #require(style(["frame": [
            "minWidth": 1e308, "maxWidth": -5, "minHeight": 50, "maxHeight": 10, "alignment": "nowhere",
        ]]).frame)
        #expect(hostile.minWidth == ElementStyle.maxDimension)
        #expect(hostile.maxWidth == ElementStyle.maxDimension, "max raised to min")
        #expect(hostile.minHeight == 50)
        #expect(hostile.maxHeight == 50)
        #expect(hostile.alignment == .center)
        #expect(style(["frame": ["minWidth": "fill"]]).frame == nil, "fill is only a maximum")
        #expect(style(["frame": ["alignment": "leading"]]).frame == nil, "alignment alone sizes nothing")
    }

    @Test func defaultsFillUnsetProps() {
        let defaults: [String: JSONValue] = ["padding": "md", "background": "surface"]
        #expect(style([:], defaults: defaults).background == .surface)
        #expect(style(["background": "accent"], defaults: defaults).background == .accent)
        #expect(style(["background": nil], defaults: defaults).background == .surface, "null reads as unset")
    }

    @Test func themeValuesAreReplaceable() {
        var theme = JSONRenderTheme()
        #expect(theme.spacing[.md] == 12)
        #expect(theme.cornerRadius[.lg] == 12)
        theme.spacing[.md] = 30
        theme.colors[.surface] = .pink
        #expect(theme.spacing[.md] == 30)
        #expect(theme.colors[.surface] == .pink)
        #expect(theme != .standard)
        #expect(JSONRenderTheme.standard.spacing[.md] == 12)
    }

    @Test func paddingAndFramesChangeLayoutThroughTheTheme() {
        let swatch: JSONValue = ["type": "Swatch", "props": ["padding": ["horizontal": "lg"], "frame": ["minHeight": 40]]]
        let session = FormSession(spec: screenSpec(["root": swatch]))
        let registry = ComponentRegistry.screen.registering("Swatch") { _ in Color.red.frame(width: 10, height: 10) }
        #expect(ScreenHosting.fittingSize(session, registry: registry) == CGSize(width: 42, height: 40))
        var theme = JSONRenderTheme()
        theme.spacing[.lg] = 5
        #expect(ScreenHosting.fittingSize(session, registry: registry, theme: theme) == CGSize(width: 20, height: 40))
    }

    @Test func stackSpacingAcceptsTokensAndPoints() {
        func height(_ spacing: JSONValue) -> CGFloat {
            let session = FormSession(spec: screenSpec([
                "root": ["type": "VStack", "props": ["spacing": spacing], "children": ["a", "b"]],
                "a": ["type": "Swatch"], "b": ["type": "Swatch"],
            ]))
            let registry = ComponentRegistry.screen.registering("Swatch") { _ in Color.red.frame(width: 10, height: 10) }
            return ScreenHosting.fittingSize(session, registry: registry).height
        }
        #expect(height("xl") == 44)
        #expect(height("none") == 20)
        #expect(height(3) == 23)
    }

    @Test func cardsPadTheirContentByDefault() {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "Card", "children": ["a"]],
            "a": ["type": "Swatch"],
        ]))
        let registry = ComponentRegistry.screen.registering("Swatch") { _ in Color.red.frame(width: 10, height: 10) }
        #expect(ScreenHosting.fittingSize(session, registry: registry).height == 34, "md padding on both edges")
        session.spec = screenSpec([
            "root": ["type": "Card", "props": ["padding": "none"], "children": ["a"]],
            "a": ["type": "Swatch"],
        ])
        #expect(ScreenHosting.fittingSize(session, registry: registry).height == 10)
    }

    @Test func markdownLinksRunTheOpenURLAction() async {
        let session = FormSession()
        let opened = Recorder<JSONValue?>()
        session.actions.register("openURL") { params, _ in opened.values.append(params["url"]) }
        let action = MarkdownComponent.linkAction(session: session)
        action(URL(string: "https://example.com/terms")!)
        for _ in 0..<50 where opened.values.isEmpty { await Task.yield() }
        #expect(opened.values == [.string("https://example.com/terms")])

        let parsed = MarkdownComponent.attributed("**Bold** and [terms](https://example.com/terms)")
        #expect(String(parsed.characters) == "Bold and terms")
        #expect(parsed.runs.contains { $0.link == URL(string: "https://example.com/terms") })
        #expect(String(MarkdownComponent.attributed("line one\nline two").characters) == "line one\nline two")
    }

    @Test func bundledImageNamesRefusePathsAndURLs() {
        for name in ["Hero", "Icons/star", "hero_2x", "Onboarding Hero"] {
            #expect(BundledImage.isAllowedName(name), "\(name)")
        }
        for name in ["", "/etc/hosts", "~/secret.png", "../outside", "a/../b", "a//b", "file:///x.png",
                     "https://example.com/a.png", "C:\\x.png", String(repeating: "a", count: 201)] {
            #expect(!BundledImage.isAllowedName(name), "\(name)")
        }
        #expect(!BundledImage.exists("NoSuchAsset", in: .main))
        #expect(SymbolImage.exists("star.fill"))
        #expect(!SymbolImage.exists("not.a.real.symbol"))
    }

    @Test func disclosureGroupBindsIsExpanded() {
        let session = FormSession(spec: screenSpec(
            [
                "root": ["type": "DisclosureGroup", "props": ["label": "More", "isExpanded": ["$bindState": "/ui/open"]], "children": ["t"]],
                "t": ["type": "Text", "props": ["content": "Hidden"]],
            ],
            state: ["ui": ["open": true]]
        ))
        ScreenHosting.mount(session)
        let element = session.spec!.elements["root"]!
        let context = ComponentContext(
            key: "root", element: element,
            props: Props(Expressions.resolveProps(element.props, state: session.store)),
            session: session, bindings: Expressions.bindings(in: element.props),
            ancestors: [], localValues: .constant([:])
        )
        context.binding("isExpanded", emitsChange: false).wrappedValue = .bool(false)
        #expect(session.store.value(at: "/ui/open") == .bool(false))
    }
}
