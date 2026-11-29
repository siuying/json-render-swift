import Foundation
import SwiftUI
import Testing
@testable import JSONRenderSwiftUI

/// Style modifiers must not change an element's structural identity: when a parent gains or
/// loses a modifier (a streamed patch or a `$state` style), its children keep their local state.
@Suite("Style modifiers keep identity", .serialized)
@MainActor
struct StyleIdentityTests {
    /// Records what an unbound `value` prop (element-local storage) holds on each render.
    final class Probe {
        var binding: Binding<JSONValue?>?
        var seen: [JSONValue?] = []
    }

    private func registry(_ probe: Probe) -> ComponentRegistry {
        ComponentRegistry.screen.registering("Probe") { context in
            let value = context.binding("value", emitsChange: false)
            let _ = (probe.binding = value)
            let _ = probe.seen.append(value.wrappedValue)
            Text(value.wrappedValue?.stringValue ?? "empty")
        }
    }

    /// Every modifier prop, with a value that applies it.
    private static let modifiers: [(String, JSONValue)] = [
        ("padding", "md"), ("padding", ["top": "lg"]), ("frame", ["maxWidth": "fill"]),
        ("background", "surface"), ("cornerRadius", "lg"), ("foreground", "accent"), ("opacity", 0.5),
        ("accessibilityLabel", "Group"), ("accessibilityHidden", true), ("animation", "smooth"),
        ("animation", ["curve": "snappy", "duration": 0.3]), ("transition", "scale"),
        ("border", "secondary"), ("border", ["color": "accent", "width": 3]), ("shadow", "md"),
        ("frame", ["width": 120, "height": 80]), ("aspectRatio", 1.5),
        ("aspectRatio", ["ratio": 1, "contentMode": "fill"]), ("offset", ["x": 4, "y": "sm"]),
    ]

    private func spec(parentProps: [String: JSONValue]) -> Spec {
        screenSpec([
            "root": ["type": "VStack", "children": ["parent"]],
            "parent": ["type": "VStack", "props": .object(parentProps), "children": ["probe"]],
            "probe": ["type": "Probe"],
        ])
    }

    /// Writes a fresh value into the probe's local storage and checks it renders.
    private func type(into probe: Probe, host: ScreenHosting.Host) throws -> JSONValue {
        let typed = JSONValue.string(UUID().uuidString)
        try #require(probe.binding).wrappedValue = typed
        host.layout()
        try #require(probe.seen.last == typed)
        return typed
    }

    @Test func localInputStateSurvivesStateDrivenStyles() throws {
        let probe = Probe()
        let props = Dictionary(Self.modifiers.map { ($0.0, JSONValue.object(["$state": .string("/style/\($0.0)")])) }) { $1 }
        let session = FormSession(spec: spec(parentProps: props))
        let host = ScreenHosting.host(session, registry: registry(probe))
        defer { host.close() }
        for (prop, value) in Self.modifiers {
            let typed = try type(into: probe, host: host)
            session.store.set(value, at: "/style/\(prop)")
            host.layout()
            #expect(probe.seen.last == typed, "after gaining \(prop)")
            session.store.set(nil, at: "/style/\(prop)")
            host.layout()
            #expect(probe.seen.last == typed, "after losing \(prop)")
        }
    }

    /// Streamed patches add and remove every modifier prop.
    @Test func localInputStateSurvivesStreamedStyles() throws {
        let probe = Probe()
        let session = FormSession(spec: spec(parentProps: [:]))
        let host = ScreenHosting.host(session, registry: registry(probe))
        defer { host.close() }
        for (prop, value) in Self.modifiers {
            let typed = try type(into: probe, host: host)
            session.spec = spec(parentProps: [prop: value])
            host.layout()
            #expect(probe.seen.last == typed, "after a patch adds \(prop)")
            session.spec = spec(parentProps: [:])
            host.layout()
            #expect(probe.seen.last == typed, "after a patch removes \(prop)")
        }
        // A literal null frame (as models emit for unset props) declares nothing.
        let beforeNull = try type(into: probe, host: host)
        session.spec = spec(parentProps: ["frame": nil])
        host.layout()
        #expect(probe.seen.last == beforeNull, "after a patch adds a null frame")

        // A frame can change value, or resolve to nothing.
        session.spec = spec(parentProps: ["frame": ["maxWidth": 200]])
        host.layout()
        let typed = try type(into: probe, host: host)
        for value: JSONValue in [["maxWidth": "fill"], ["$state": "/unset"], ["minHeight": 40]] {
            session.spec = spec(parentProps: ["frame": value])
            host.layout()
            #expect(probe.seen.last == typed, "after a patch sets frame to \(value)")
        }
    }

    /// Adding a valid frame to a parent, or removing it, rebuilds the parent's subtree; the
    /// child's unbound value lives in the session, so it survives (streamed patches and state).
    @Test func localInputStateSurvivesAddingAndRemovingAFrame() throws {
        let probe = Probe()
        let session = FormSession(spec: spec(parentProps: [:]))
        let host = ScreenHosting.host(session, registry: registry(probe))
        defer { host.close() }
        let typed = try type(into: probe, host: host)
        for props: [String: JSONValue] in [
            ["frame": ["maxWidth": 200]], [:], ["frame": ["minHeight": 40]], ["frame": "wide"], [:],
            ["frame": ["width": 100]], ["frame": ["width": 100], "aspectRatio": 2], ["aspectRatio": 2], [:],
        ] {
            session.spec = spec(parentProps: props)
            host.layout()
            #expect(probe.seen.last == typed, "after a patch sets the parent's props to \(props)")
        }

        session.spec = spec(parentProps: ["frame": ["$state": "/frame"]])
        host.layout()
        for value: JSONValue? in [["maxWidth": "fill"], nil, ["minWidth": 10, "maxWidth": 300], ["maxWidth": "fill"], nil] {
            session.store.set(value, at: "/frame")
            host.layout()
            #expect(probe.seen.last == typed, "after the state sets the parent's frame to \(String(describing: value))")
        }
    }

    /// `levels` alternating HStacks and VStacks, each with a Text, all declaring `frame`; the
    /// leaf Text declares `leafFrame`.
    private func framedChain(_ levels: Int, frame: JSONValue, leafFrame: JSONValue) -> Spec {
        var elements: [String: JSONValue] = [:]
        for level in 0..<levels {
            elements["n\(level)"] = [
                "type": .string(level % 2 == 0 ? "HStack" : "VStack"), "props": ["frame": frame],
                "children": [.string("t\(level)"), .string("n\(level + 1)")],
            ]
            elements["t\(level)"] = ["type": "Text", "props": ["content": "t", "frame": frame]]
        }
        elements["n\(levels)"] = ["type": "Text", "props": ["content": "leaf", "frame": leafFrame]]
        return screenSpec(elements, root: "n0")
    }

    @Test func nestedFramesAreBounded() {
        #if os(macOS)
        // Unbounded, framing all 24 levels takes over 6 s. (On iOS, SwiftUI lays out deep
        // alternating stacks exponentially even without frames, so timing can't tell there.)
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            ScreenHosting.mount(FormSession(spec: framedChain(24, frame: ["maxWidth": "fill"], leafFrame: nil)))
            ScreenHosting.mount(FormSession(spec: framedChain(24, frame: ["$state": "/unset"], leafFrame: nil)))
        }
        #expect(elapsed < .seconds(2), "framing every level must not stall layout: \(elapsed)")
        #endif

        // The leaf is the last framed element that applies, then the first that is ignored.
        let wide: JSONValue = ["minWidth": 600]
        let applied = framedChain(RenderLimits.standard.maxNestedFrames - 1, frame: ["minWidth": 1], leafFrame: wide)
        let ignored = framedChain(RenderLimits.standard.maxNestedFrames, frame: ["minWidth": 1], leafFrame: wide)
        #expect(ScreenHosting.fittingSize(FormSession(spec: applied)).width >= 600)
        #expect(ScreenHosting.fittingSize(FormSession(spec: ignored)).width < 600)
    }

    /// The cap is the session's ``RenderLimits/maxNestedFrames``: a host can raise it.
    @Test func theFrameCapFollowsTheSessionLimits() {
        let wide: JSONValue = ["minWidth": 600]
        let spec = framedChain(10, frame: ["minWidth": 1], leafFrame: wide)
        #expect(ScreenHosting.fittingSize(FormSession(spec: spec)).width < 600, "10 framed ancestors exceed the default 8")
        let raised = FormSession(spec: spec, renderLimits: RenderLimits(maxNestedFrames: 11))
        #expect(ScreenHosting.fittingSize(raised).width >= 600)
        let none = FormSession(spec: framedChain(0, frame: nil, leafFrame: wide), renderLimits: RenderLimits(maxNestedFrames: 0))
        #expect(ScreenHosting.fittingSize(none).width < 600, "0 applies no frame")
    }

    /// Only frames that apply count towards ``RenderLimits/maxNestedFrames``: unset
    /// expressions, nulls and malformed values on the ancestors leave the leaf's frame alone.
    @Test func onlyAppliedFramesCountTowardsTheNestingCap() {
        let wide: JSONValue = ["minWidth": 600]
        let levels = RenderLimits.standard.maxNestedFrames + 4
        for inert: JSONValue in [["$state": "/unset"], "wide", ["alignment": "top"], [:], ["maxWidth": "big"]] {
            let spec = framedChain(levels, frame: inert, leafFrame: wide)
            #expect(ScreenHosting.fittingSize(FormSession(spec: spec)).width >= 600, "ancestors framed with \(inert)")
        }
    }

    /// The centre pixel (premultiplied RGBA, 0–255) of `view` drawn at 40×40 by `ImageRenderer`.
    private func centrePixel(_ view: some View) throws -> [Int] {
        let renderer = ImageRenderer(content: view.frame(width: 40, height: 40).environment(\.colorScheme, .light))
        let image = try #require(renderer.cgImage)
        var pixel = [UInt8](repeating: 0, count: 4)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: -image.width / 2, y: -image.height / 2, width: image.width, height: image.height))
        return pixel.map(Int.init)
    }

    /// A host foreground style, applied around the rendered spec.
    private struct HostStyle: ViewModifier {
        let name: String
        func body(content: Content) -> some View {
            switch name {
            case "secondary": content.foregroundStyle(.secondary)
            case "tertiary": content.foregroundStyle(.tertiary)
            case "quaternary": content.foregroundStyle(.quaternary)
            default: content.foregroundStyle(.red)
            }
        }
    }

    /// An element that leaves `foreground` unset draws exactly as the host styled it, hierarchical
    /// levels included, before and after a `$state` foreground comes and goes.
    @Test(arguments: ["secondary", "tertiary", "quaternary", "red"])
    func unsetForegroundKeepsTheHostsStyle(_ hostStyle: String) throws {
        let swatch = Rectangle().fill(.foreground).frame(width: 40, height: 40)
        let registry = ComponentRegistry.screen.registering("Swatch") { _ in swatch }
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "props": ["foreground": ["$state": "/tone"]], "children": ["swatch"]],
            "swatch": ["type": "Swatch"],
        ]))
        let rendered = { try self.centrePixel(JSONRenderView(session: session).jsonRenderRegistry(registry).modifier(HostStyle(name: hostStyle))) }
        let expected = try centrePixel(swatch.modifier(HostStyle(name: hostStyle)))
        #expect(try rendered() == expected, "unset foreground under a host \(hostStyle) style")
        session.store.set("success", at: "/tone")
        #expect(try rendered() != expected, "the foreground token applies")
        session.store.set(nil, at: "/tone")
        #expect(try rendered() == expected, "unset again")
    }

    #if os(macOS)
    /// The colour of the centre pixel of a swatch (a host component filled with the foreground
    /// style) inside a parent VStack whose `foreground` is `$state`-driven, in a host that sets
    /// a red foreground.
    private func swatchColor(_ session: FormSession) throws -> [Int] {
        let registry = ComponentRegistry.screen.registering("Swatch") { _ in
            Rectangle().fill(.foreground).frame(width: 40, height: 40)
        }
        let root = JSONRenderView(session: session).jsonRenderRegistry(registry)
            .foregroundStyle(.red).frame(width: 40, height: 40).environment(\.colorScheme, .light)
        _ = NSApplication.shared
        let host = NSHostingView(rootView: root)
        host.frame = CGRect(x: 0, y: 0, width: 40, height: 40)
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let color = try #require(bitmap.colorAt(x: 20, y: 20)?.usingColorSpace(.sRGB))
        return [color.redComponent, color.greenComponent, color.blueComponent].map { Int(($0 * 255).rounded()) }
    }

    @Test func unsetForegroundInheritsTheHostStyle() throws {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "props": ["foreground": ["$state": "/tone"]], "children": ["swatch"]],
            "swatch": ["type": "Swatch"],
        ]))
        let red = try swatchColor(session)
        #expect(red[0] > 200 && red[1] < 120 && red[2] < 120, "inherits the host's red: \(red)")
        session.store.set("success", at: "/tone")
        let success = try swatchColor(session)
        #expect(success[1] > success[0], "the foreground token applies: \(success)")
        session.store.set(nil, at: "/tone")
        #expect(try swatchColor(session) == red)
    }
    #endif
}
