import Foundation
import SwiftUI
import Testing
@testable import JSONRenderSwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// A path streamed while a back runs shows its top, on both platforms.
extension HostedNavigationTests {
    // MARK: 4. The stream replaces the path while a pop runs

    /// The user goes back from `[a, b]` and the stream replaces the path with `[c, d]` before the
    /// stack's transition is over: the stack shows `d`, on both platforms.
    @Test func aPathStreamedDuringABackShowsItsTop() async throws {
        let probes = Probes()
        let session = FormSession(spec: Spec(json: Self.stackSpec().json.setting(["type": "Probe", "props": ["id": ["$item": "id"]]], at: "/elements/detailProbe")))
        let host = NavigationHost(JSONRenderView(session: session).jsonRenderRegistry(Self.registry(probes)))
        defer { host.close() }
        #expect(await host.until { probes.shown.contains("home") })
        session.store.set([NavigationTests.entry("a", name: "A"), NavigationTests.entry("b", name: "B")], at: "/nav/path")
        #expect(await host.until { probes.shown.contains("b") })
        #if canImport(UIKit)
        #expect(await host.until { (try? host.navigationDepth()) == 3 })
        try host.popNow()
        #else
        try await host.goBack()
        #expect(await host.until { session.store.peek(at: "/nav/path")?.arrayValue?.count == 1 }, "the back is written at once on macOS")
        #endif
        session.store.set([NavigationTests.entry("c", name: "C"), NavigationTests.entry("d", name: "D")], at: "/nav/path")
        #expect(await host.until { probes.shown.contains("d") }, "the stack shows the streamed path: \(probes.shown)")
        await host.settle(seconds: 1)
        #expect(probes.shown.contains("d"), "\(probes.shown)")
        #if os(macOS)
        #expect(host.window.title == "D", "the screen shown is d's")
        #endif
        let ids = session.store.peek(at: "/nav/path")?.arrayValue?.compactMap { $0["id"]?.stringValue }
        #expect(ids == ["c", "d"], "\(String(describing: ids))")
        // A back from `d` still works.
        #if canImport(UIKit)
        try host.popNow()
        #else
        try await host.goBack()
        #endif
        #expect(await host.until { session.store.peek(at: "/nav/path")?.arrayValue?.count == 1 })
        #expect(await host.until { probes.shown.contains("c") && !probes.shown.contains("d") }, "\(probes.shown)")
    }
}
