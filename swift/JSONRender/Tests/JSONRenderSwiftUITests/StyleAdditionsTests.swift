import Foundation
import SwiftUI
import Testing
@testable import JSONRenderSwiftUI

/// `border`, `shadow`, fixed `frame` sizes, `aspectRatio` and `offset`: parsing, theme
/// resolution, layout and what they draw.
@Suite("Borders, shadows, sizes, ratios and offsets")
@MainActor
struct StyleAdditionsTests {
    private func style(_ props: [String: JSONValue]) -> ElementStyle {
        ElementStyle(props: Props(props))
    }

    // MARK: Parsing

    @Test func parsesBorders() {
        #expect(style(["border": "secondary"]).border == .init(color: .secondary, width: .token(.thin)))
        #expect(style(["border": ["color": "accent", "width": "thick"]]).border == .init(color: .accent, width: .token(.thick)))
        #expect(style(["border": ["width": 3]]).border == .init(color: ElementStyle.defaultBorderColor, width: .points(3)))
        #expect(style(["border": ["width": 20]]).border?.width == .points(ElementStyle.maxBorderWidth))
        #expect(style(["border": ["width": 0]]).border?.width == .points(0))
        #expect(style(["border": [:]]).border == .init(color: .separator, width: .token(.thin)))
        #expect(style(["border": ["color": nil, "width": nil]]).border == .init(color: .separator, width: .token(.thin)))
        #expect(style(["border": "separator"]).border == .init(color: .separator, width: .token(.thin)))
        // What the validator rejects draws no border: unknown members and widths out of range.
        for junk: JSONValue in ["red", "#ccc", 1, true, ["color": "grey"], ["width": "hairline"], ["color": 3],
                                ["width": 21], ["width": -1], ["style": "dashed"], ["color": "accent", "style": "dashed"]] {
            #expect(style(["border": junk]).border == nil, "\(junk)")
        }
    }

    @Test func parsesShadowsRatiosAndOffsets() {
        #expect(style(["shadow": "md"]).shadow == .md)
        #expect(style(["shadow": "none"]).shadow == ShadowToken.none)
        #expect(style(["shadow": "xl"]).shadow == nil)
        #expect(style(["shadow": ["radius": 4]]).shadow == nil)

        #expect(style(["aspectRatio": 1.5]).aspectRatio == .init(ratio: 1.5, contentMode: .fit))
        #expect(style(["aspectRatio": ["ratio": 0.75, "contentMode": "fill"]]).aspectRatio == .init(ratio: 0.75, contentMode: .fill))
        #expect(style(["aspectRatio": ["ratio": 2, "contentMode": "stretch"]]).aspectRatio == .init(ratio: 2, contentMode: .fit))
        #expect(style(["aspectRatio": 1e9]).aspectRatio?.ratio == CGFloat(ElementStyle.aspectRatioRange.upperBound))
        #expect(style(["aspectRatio": 0.0001]).aspectRatio?.ratio == CGFloat(ElementStyle.aspectRatioRange.lowerBound))
        #expect(style(["aspectRatio": ["ratio": 2, "contentMode": nil]]).aspectRatio == .init(ratio: 2, contentMode: .fit))
        for junk: JSONValue in [0, -1, "16:9", ["contentMode": "fill"], ["ratio": "wide"], true, ["ratio": 1, "mode": "fill"]] {
            #expect(style(["aspectRatio": junk]).aspectRatio == nil, "\(junk)")
        }

        #expect(style(["offset": ["x": 4, "y": "sm"]]).offset == .init(x: .points(4), y: .token(.sm)))
        #expect(style(["offset": ["y": -1e9]]).offset == .init(x: nil, y: .points(-ElementStyle.maxOffset)))
        for junk: JSONValue in [4, "sm", [:], ["x": "huge"], ["z": 1], ["x": 4, "z": 1]] {
            #expect(style(["offset": junk]).offset == nil, "\(junk)")
        }
        #expect(style(["border": nil, "shadow": nil, "aspectRatio": nil, "offset": nil]).isEmpty)
    }

    /// `width` / `height` replace the min and max of their axis, so min <= max always holds.
    @Test func fixedSizesReplaceMinAndMax() throws {
        let fixed = try #require(style(["frame": ["width": 64, "height": 48]]).frame)
        #expect(fixed.minWidth == 64 && fixed.maxWidth == 64)
        #expect(fixed.minHeight == 48 && fixed.maxHeight == 48)

        let mixed = try #require(style(["frame": ["width": 50, "minWidth": 100, "maxWidth": "fill", "minHeight": 30]]).frame)
        #expect(mixed.minWidth == 50 && mixed.maxWidth == 50, "width wins over minWidth and maxWidth")
        #expect(mixed.minHeight == 30 && mixed.maxHeight == nil)

        let hostile = try #require(style(["frame": ["width": 1e308, "height": -5]]).frame)
        #expect(hostile.minWidth == ElementStyle.maxDimension && hostile.maxWidth == ElementStyle.maxDimension)
        #expect(hostile.minHeight == 0 && hostile.maxHeight == 0)

        #expect(style(["frame": ["width": "fill"]]).frame == nil, "fill is only a maximum")
        #expect(style(["frame": ["width": "fill", "maxHeight": 20]]).frame?.minWidth == nil)
        for frame: JSONValue in [["width": 10, "maxWidth": 5], ["height": 10, "minHeight": 50], ["minWidth": 30, "maxWidth": 10, "width": 20]] {
            let parsed = try #require(style(["frame": frame]).frame)
            #expect((parsed.minWidth ?? 0) <= (parsed.maxWidth ?? .infinity), "\(frame)")
            #expect((parsed.minHeight ?? 0) <= (parsed.maxHeight ?? .infinity), "\(frame)")
        }
    }

    // MARK: Theme

    @Test func borderWidthsAndShadowsResolveThroughTheTheme() {
        let standard = JSONRenderTheme.standard
        #expect(standard.borderWidth[.thin] == 1)
        #expect(standard.borderWidth[.regular] == 2)
        #expect(standard.borderWidth[.thick] == 4)
        #expect(standard.shadows[.none] == .none)
        #expect(standard.shadows[.sm].radius < standard.shadows[.md].radius)
        #expect(standard.shadows[.md].radius < standard.shadows[.lg].radius)
        #expect(standard.shadows[.lg].y > 0)

        var theme = JSONRenderTheme()
        theme.borderWidth[.thin] = 0.5
        theme.shadows[.md] = .init(color: .blue, radius: 3, x: 1, y: 2)
        #expect(theme.borderWidth[.thin] == 0.5)
        #expect(theme.shadows[.md] == .init(color: .blue, radius: 3, x: 1, y: 2))
        #expect(theme != .standard)

        // The three-parameter initializer is still there, and leaves borders and shadows standard.
        let make: (TokenValues<SpacingToken, CGFloat>, TokenValues<CornerRadiusToken, CGFloat>, TokenValues<ColorToken, Color>)
            -> JSONRenderTheme = JSONRenderTheme.init(spacing:cornerRadius:colors:)
        let legacy = make(JSONRenderTheme.defaultSpacing, JSONRenderTheme.defaultCornerRadius, JSONRenderTheme.defaultColors)
        #expect(legacy == .standard)
        #expect(JSONRenderTheme(spacing: theme.spacing, cornerRadius: theme.cornerRadius, colors: theme.colors).borderWidth == JSONRenderTheme.defaultBorderWidth)
        #expect(JSONRenderTheme.standard.colors[.separator] != JSONRenderTheme.standard.colors[.secondary])
    }

    // MARK: Layout

    private let swatch = ComponentRegistry.screen.registering("Swatch") { _ in Color.white.frame(width: 10, height: 10) }
    private let flexible = ComponentRegistry.screen.registering("Swatch") { _ in Color.white }

    private func size(_ props: [String: JSONValue], registry: ComponentRegistry, width: CGFloat? = nil) -> CGSize {
        let session = FormSession(spec: screenSpec(["root": ["type": "Swatch", "props": .object(props)]]))
        let view = JSONRenderView(session: session).jsonRenderRegistry(registry)
        guard let width else { return ScreenHosting.fittingSize(view) }
        return ScreenHosting.fittingSize(view.frame(width: width))
    }

    @Test func fixedFramesSizeTheElementExactly() {
        #expect(size(["frame": ["width": 64, "height": 40]], registry: swatch) == CGSize(width: 64, height: 40))
        #expect(size(["frame": ["width": 64, "height": 40]], registry: flexible) == CGSize(width: 64, height: 40))
        #expect(size(["frame": ["width": 30]], registry: swatch) == CGSize(width: 30, height: 10), "the other axis keeps the content's size")
        #expect(size(["padding": "md", "frame": ["width": 50, "height": 50]], registry: swatch) == CGSize(width: 50, height: 50), "the frame holds the padding")
    }

    @Test func aspectRatiosSizeABoxForTheContent() {
        #expect(size(["aspectRatio": 2], registry: flexible, width: 200).height == 100)
        #expect(size(["aspectRatio": 1], registry: swatch, width: 120).height == 120, "the box, not the 10-point content, sets the size")
        #expect(size(["aspectRatio": ["ratio": 0.5]], registry: flexible, width: 100).height == 200)
        #expect(size(["aspectRatio": 1, "frame": ["width": 64, "height": 64]], registry: flexible) == CGSize(width: 64, height: 64))
        #expect(size(["aspectRatio": 2], registry: swatch) == CGSize(width: 10, height: 5), "nothing offered: the content's ideal width")
        // The frame sizes the box: a 16:10 box inside a 160-wide frame.
        #expect(size(["aspectRatio": 1.6, "frame": ["maxWidth": "fill"]], registry: flexible, width: 160).height == 100)
    }

    /// Aspect ratio boxes count towards ``RenderLimits/maxNestedFrames`` like frames (an element
    /// with both counts once), and past the cap they no longer apply.
    @Test func aspectRatiosCountTowardsTheNestingCap() {
        final class Seen { var nesting: [Int] = [] }
        struct Probe: View {
            let seen: Seen
            @Environment(\.jsonRenderFrameNesting) private var nesting
            var body: some View {
                let _ = seen.nesting.append(nesting)
                Color.white.frame(width: 10, height: 10)
            }
        }
        func chain(_ levels: Int, props: [String: JSONValue]) -> Spec {
            var elements: [String: JSONValue] = [:]
            for level in 0..<levels {
                elements["n\(level)"] = ["type": "VStack", "props": .object(props), "children": [.string("n\(level + 1)")]]
            }
            elements["n\(levels)"] = ["type": "Probe"]
            return screenSpec(elements, root: "n0")
        }
        let limit = RenderLimits.standard.maxNestedFrames
        for props: [String: JSONValue] in [["aspectRatio": 1], ["aspectRatio": 1, "frame": ["minWidth": 1]], ["frame": ["minWidth": 1]]] {
            let seen = Seen()
            let registry = ComponentRegistry.screen.registering("Probe") { _ in Probe(seen: seen) }
            ScreenHosting.mount(FormSession(spec: chain(limit + 3, props: props)), registry: registry)
            #expect(seen.nesting.last == limit, "\(props): stops counting at the cap \(seen.nesting)")
            seen.nesting = []
            ScreenHosting.mount(FormSession(spec: chain(3, props: props)), registry: registry)
            #expect(seen.nesting.last == 3, "\(props): one per sized element")
        }
        // Past the cap, a ratio no longer sizes the element.
        let spec = screenSpec(["root": ["type": "Swatch", "props": ["aspectRatio": 0.5]]])
        let height = { (limits: RenderLimits) in
            ScreenHosting.fittingSize(JSONRenderView(session: FormSession(spec: spec, renderLimits: limits))
                .jsonRenderRegistry(self.flexible).frame(width: 100)).height
        }
        #expect(height(.standard) == 200)
        #expect(height(RenderLimits(maxNestedFrames: 0)) != 200)
    }

    /// An `Image` with a ratio keeps its size while its `url` loads, once it fails, and with a
    /// symbol only, so nothing below it moves.
    @Test func imagesKeepTheirRatioWhileLoadingAndAfterFailing() {
        func height(_ props: [String: JSONValue]) -> CGFloat {
            var props = props
            props["aspectRatio"] = 1.5
            props["contentMode"] = "fill"
            let session = FormSession(spec: screenSpec(["root": ["type": "Image", "props": .object(props)]]))
            return ScreenHosting.fittingSize(JSONRenderView(session: session).jsonRenderRegistry(.screen).frame(width: 150)).height
        }
        #expect(height(["url": "https://images.example.com/a.png"]) == 100, "loading")
        #expect(height(["url": "http://images.example.com/a.png", "systemName": "photo"]) == 100, "refused: the fallback symbol")
        #expect(height(["url": "file:///etc/hosts"]) == 100, "refused: the placeholder")
        #expect(height(["systemName": "person.crop.circle.fill"]) == 100)
        #expect(height(["name": "NoSuchAsset"]) == 100)
    }

    @Test func bordersShadowsAndOffsetsDoNotChangeLayout() {
        let plain = size([:], registry: swatch)
        for props: [String: JSONValue] in [
            ["border": ["width": "thick"]], ["shadow": "lg"], ["offset": ["x": 30, "y": "xl"]],
            ["border": "accent", "cornerRadius": "full", "shadow": "md"],
        ] {
            #expect(size(props, registry: swatch) == plain, "\(props)")
        }
    }

    // MARK: Drawing

    /// The pixel at `point` (from the top-left, in points; premultiplied RGBA 0-255) of `view`
    /// drawn at `size` and scale 1 by `ImageRenderer`.
    private func pixel(_ view: some View, size: CGSize, at point: CGPoint) throws -> [Int] {
        let renderer = ImageRenderer(content: view.frame(width: size.width, height: size.height).environment(\.colorScheme, .light))
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        var pixel = [UInt8](repeating: 0, count: 4)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: -point.x, y: -(CGFloat(image.height) - 1 - point.y),
                                       width: CGFloat(image.width), height: CGFloat(image.height)))
        return pixel.map(Int.init)
    }

    /// A 40×40 white swatch with `props`, centred in a `canvas`-point square.
    private func render(_ props: [String: JSONValue], canvas: CGFloat = 40, theme: JSONRenderTheme = .standard) -> some View {
        let registry = ComponentRegistry.screen.registering("Swatch") { _ in Color.white.frame(width: 40, height: 40) }
        let session = FormSession(spec: screenSpec(["root": ["type": "Swatch", "props": .object(props)]]))
        return JSONRenderView(session: session).jsonRenderRegistry(registry).jsonRenderTheme(theme)
            .frame(width: canvas, height: canvas)
    }

    private func isRed(_ pixel: [Int]) -> Bool { pixel[0] > 180 && pixel[1] < 90 && pixel[2] < 90 && pixel[3] > 200 }
    private func isWhite(_ pixel: [Int]) -> Bool { pixel.allSatisfy { $0 > 240 } }

    @Test func bordersAreStrokedInsideTheEdgeInTheCornerShape() throws {
        var theme = JSONRenderTheme()
        theme.colors[.danger] = Color(red: 1, green: 0, blue: 0)
        let square = CGSize(width: 40, height: 40)
        let bordered = render(["border": ["color": "danger", "width": 4]], theme: theme)
        #expect(isRed(try pixel(bordered, size: square, at: CGPoint(x: 1, y: 20))), "inside the left edge")
        #expect(isRed(try pixel(bordered, size: square, at: CGPoint(x: 1, y: 1))), "square corner")
        #expect(isWhite(try pixel(bordered, size: square, at: CGPoint(x: 20, y: 20))), "content")
        #expect(isWhite(try pixel(bordered, size: square, at: CGPoint(x: 6, y: 20))), "4 points wide")

        let circle = render(["border": ["color": "danger", "width": 4], "cornerRadius": "full"], theme: theme)
        #expect(isRed(try pixel(circle, size: square, at: CGPoint(x: 1, y: 20))), "the capsule's edge")
        #expect(try pixel(circle, size: square, at: CGPoint(x: 1, y: 1))[3] == 0, "clipped corner")

        let themed = { (width: CGFloat) in
            var theme = theme
            theme.borderWidth[.thin] = width
            return self.render(["border": "danger"], theme: theme)
        }
        #expect(isRed(try pixel(themed(8), size: square, at: CGPoint(x: 6, y: 20))), "thin resolves through the theme")
        #expect(isWhite(try pixel(themed(1), size: square, at: CGPoint(x: 6, y: 20))))
    }

    /// A border as wide as half the short side or more fills the shape instead of vanishing
    /// (a stroke inset by half its width would collapse the path).
    @Test func bordersAsWideAsTheShapeFillIt() throws {
        var theme = JSONRenderTheme()
        theme.colors[.danger] = Color(red: 1, green: 0, blue: 0)
        let small = ComponentRegistry.screen.registering("Swatch") { _ in Color.white.frame(width: 10, height: 10) }
        let square = CGSize(width: 10, height: 10)
        let cases: [(Double, String)] = [(10, "full"), (20, "full"), (5, "full"), (10, "none"), (20, "lg")]
        for (width, corner) in cases {
            let session = FormSession(spec: screenSpec(["root": ["type": "Swatch", "props": [
                "border": ["color": "danger", "width": .number(width)], "cornerRadius": .string(corner),
            ]]]))
            let view = JSONRenderView(session: session).jsonRenderRegistry(small).jsonRenderTheme(theme)
            #expect(isRed(try pixel(view, size: square, at: CGPoint(x: 5, y: 5))), "width \(width), \(corner): the centre")
            #expect(isRed(try pixel(view, size: square, at: CGPoint(x: 1, y: 5))), "width \(width), \(corner): the edge")
        }
    }

    @Test func shadowsShowOutsideTheCornerRadiusClip() throws {
        var theme = JSONRenderTheme()
        theme.shadows[.lg] = .init(color: .black, radius: 4, y: 6)
        let canvas = CGSize(width: 80, height: 80)
        // The swatch spans 20...60; 5 points below it the shadow shows, unless there is none.
        let below = CGPoint(x: 40, y: 64)
        #expect(try pixel(render(["shadow": "lg", "cornerRadius": "lg"], canvas: 80, theme: theme), size: canvas, at: below)[3] > 40)
        #expect(try pixel(render(["shadow": "lg"], canvas: 80, theme: theme), size: canvas, at: below)[3] > 40)
        #expect(try pixel(render(["cornerRadius": "lg"], canvas: 80, theme: theme), size: canvas, at: below)[3] == 0)
        #expect(try pixel(render(["shadow": "none"], canvas: 80, theme: theme), size: canvas, at: below)[3] == 0)
        #expect(isWhite(try pixel(render(["shadow": "lg"], canvas: 80, theme: theme), size: canvas, at: CGPoint(x: 40, y: 40))))
    }

    @Test func offsetsMoveTheDrawingOnly() throws {
        let canvas = CGSize(width: 120, height: 120)
        // Centred: 40...80. Moved 30 right and 16 (lg) down: 70...110 and 56...96.
        let moved = render(["offset": ["x": 30, "y": "lg"]], canvas: 120)
        #expect(isWhite(try pixel(moved, size: canvas, at: CGPoint(x: 105, y: 90))))
        #expect(try pixel(moved, size: canvas, at: CGPoint(x: 45, y: 45))[3] == 0)
        let back = render(["offset": ["x": -30]], canvas: 120)
        #expect(isWhite(try pixel(back, size: canvas, at: CGPoint(x: 15, y: 60))))
        // Right to left, a positive x moves towards the trailing (left) edge.
        let rtl = moved.environment(\.layoutDirection, .rightToLeft)
        #expect(isWhite(try pixel(rtl, size: canvas, at: CGPoint(x: 15, y: 90))))
    }
}
