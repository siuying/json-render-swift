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
        ("accessibilityLabel", "Group"), ("accessibilityHidden", true),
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

    /// Streamed patches add and remove every modifier prop except `frame`, which is applied only
    /// to elements that declare it (see ``ElementStyleModifier``); a `$state`-driven frame is
    /// covered above.
    @Test func localInputStateSurvivesStreamedStyles() throws {
        let probe = Probe()
        let session = FormSession(spec: spec(parentProps: [:]))
        let host = ScreenHosting.host(session, registry: registry(probe))
        defer { host.close() }
        for (prop, value) in Self.modifiers where prop != "frame" {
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

        // A declared frame can change value, or resolve to nothing, without a rebuild.
        session.spec = spec(parentProps: ["frame": ["maxWidth": 200]])
        host.layout()
        let typed = try type(into: probe, host: host)
        for value: JSONValue in [["maxWidth": "fill"], ["$state": "/unset"], ["minHeight": 40]] {
            session.spec = spec(parentProps: ["frame": value])
            host.layout()
            #expect(probe.seen.last == typed, "after a patch sets frame to \(value)")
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
        let applied = framedChain(ElementStyle.maxNestedFrames - 1, frame: ["minWidth": 1], leafFrame: wide)
        let ignored = framedChain(ElementStyle.maxNestedFrames, frame: ["minWidth": 1], leafFrame: wide)
        #expect(ScreenHosting.fittingSize(FormSession(spec: applied)).width >= 600)
        #expect(ScreenHosting.fittingSize(FormSession(spec: ignored)).width < 600)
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
