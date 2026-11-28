import Foundation
import SwiftUI
import Testing
@testable import JSONRenderSwiftUI

/// Renderers shared by both registries read only their own catalog's props: `.standard` renders
/// the forms catalog exactly, `.screen` the screen catalog.
@Suite("Registry variants")
@MainActor
struct RegistryVariantTests {
    private func session(_ element: JSONValue) -> FormSession {
        FormSession(spec: screenSpec(["root": element]))
    }

    private func stack(_ type: String, spacing: JSONValue?) -> FormSession {
        var props: [String: JSONValue] = [:]
        if let spacing { props["spacing"] = spacing }
        return FormSession(spec: screenSpec([
            "root": ["type": .string(type), "props": .object(props), "children": ["a", "b"]],
            "a": ["type": "Divider"], "b": ["type": "Divider"],
        ]))
    }

    @Test func stackSpacingTokensAreScreenOnly() {
        for type in ["VStack", "HStack"] {
            let axis = { (size: CGSize) in type == "VStack" ? size.height : size.width }
            let unset = axis(ScreenHosting.fittingSize(stack(type, spacing: nil), registry: .standard))
            let token = axis(ScreenHosting.fittingSize(stack(type, spacing: "xl"), registry: .standard))
            #expect(token == unset, "\(type): forms spacing is points only, so a token reads as unset")
            let points = axis(ScreenHosting.fittingSize(stack(type, spacing: 40), registry: .standard))
            #expect(points > unset)
            let screen = axis(ScreenHosting.fittingSize(stack(type, spacing: "xl"), registry: .screen))
            #expect(screen == axis(ScreenHosting.fittingSize(stack(type, spacing: .number(JSONRenderTheme.standard.spacing[.xl])), registry: .screen)))
        }
    }

    @Test func screenOnlyTextPropsAreIgnoredInForms() {
        let long = String(repeating: "word ", count: 200)
        let limited: JSONValue = ["type": "Text", "props": ["content": .string(long), "lineLimit": 1]]
        let wrapped: JSONValue = ["type": "Text", "props": ["content": .string(long)]]
        func height(_ element: JSONValue, _ registry: ComponentRegistry) -> CGFloat {
            ScreenHosting.fittingSize(JSONRenderView(session: session(element)).jsonRenderRegistry(registry).frame(width: 200)).height
        }
        #expect(height(limited, .standard) == height(wrapped, .standard), "forms Text has no lineLimit")
        #expect(height(limited, .screen) < height(wrapped, .screen))
    }

    #if os(macOS)
    /// The pixels of `element` rendered with `registry` in a host with `foreground` style.
    private func pixels(
        _ element: JSONValue, _ registry: ComponentRegistry, foreground: some ShapeStyle
    ) throws -> [(red: CGFloat, green: CGFloat, blue: CGFloat)] {
        let root = JSONRenderView(session: session(element)).jsonRenderRegistry(registry)
            .foregroundStyle(foreground).frame(width: 120, height: 60).background(.white)
            .environment(\.colorScheme, .light)
        _ = NSApplication.shared
        let host = NSHostingView(rootView: root)
        host.frame = CGRect(x: 0, y: 0, width: 120, height: 60)
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return (0..<bitmap.pixelsWide).flatMap { x in
            (0..<bitmap.pixelsHigh).compactMap { y in
                bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB).map { ($0.redComponent, $0.greenComponent, $0.blueComponent) }
            }
        }
    }

    /// Whether any pixel is red, in a host with a red foreground or (`redHost: false`) a black one.
    private func showsRed(_ element: JSONValue, _ registry: ComponentRegistry, redHost: Bool = true) throws -> Bool {
        try pixels(element, registry, foreground: redHost ? Color.red : Color.black).contains { $0.red > 0.8 && $0.green < 0.4 && $0.blue < 0.4 }
    }

    private static let block: JSONValue = ["type": "Text", "props": ["content": "■■■", "style": "largeTitle"]]

    private static func block(_ props: [String: JSONValue]) -> JSONValue {
        ["type": "Text", "props": .object(props.merging(["content": "■■■", "style": "largeTitle"]) { $1 })]
    }

    @Test func formsTextIsPrimaryUnlessColored() throws {
        // In a host whose foreground is the secondary level, `.primary` is darker than inheriting.
        let darkest = try pixels(Self.block, .standard, foreground: .secondary).map(\.red).min() ?? 1
        #expect(darkest < 0.4, "forms Text without color is .primary: \(darkest)")
        #expect(try showsRed(Self.block(["color": "red"]), .standard))
    }

    @Test func screenTextInheritsAndIgnoresColor() throws {
        #expect(try showsRed(Self.block, .screen), "screen Text inherits the foreground style")
        #expect(try !showsRed(Self.block(["color": "red"]), .screen, redHost: false), "screen Text has no color prop")
        #expect(try !showsRed(Self.block(["color": "red", "foreground": "primary"]), .screen, redHost: false))
        #expect(try showsRed(Self.block(["color": "red"]), .standard, redHost: false))
    }
    #endif
}
