import Foundation
import SwiftUI
import Testing
@testable import JSONRenderSwiftUI

/// Unbound input values belong to the session, keyed by element instance, so they survive any
/// rebuild of the views and leave with their instance.
@Suite("Local input values", .serialized)
@MainActor
struct LocalValueTests {
    /// Records the unbound `value` prop of each `Probe` instance, by path.
    final class Probes {
        var bindings: [String: Binding<JSONValue?>] = [:]
        var seen: [String: JSONValue?] = [:]
    }

    private func registry(_ probes: Probes) -> ComponentRegistry {
        ComponentRegistry.screen.registering("Probe") { context in
            let value = context.binding("value", emitsChange: false)
            let _ = (probes.bindings[context.path.description] = value)
            let _ = (probes.seen[context.path.description] = value.wrappedValue)
            Text(value.wrappedValue?.stringValue ?? "empty")
        }
    }

    private func spec(parentType: String = "VStack", root: String = "root", children: [JSONValue] = ["probe"],
                      visible: JSONValue = true) -> Spec {
        screenSpec([
            root: ["type": "VStack", "children": ["parent", "other"]],
            "parent": ["type": .string(parentType), "children": .array(children)],
            "other": ["type": "VStack", "children": ["probe"]],
            "probe": ["type": "Probe", "visible": visible],
        ], root: root)
    }

    @Test func valuesSurviveARebuiltParentAndStayPerInstance() throws {
        let probes = Probes()
        let session = FormSession(spec: spec())
        let host = ScreenHosting.host(session, registry: registry(probes))
        defer { host.close() }
        try #require(probes.bindings["root/parent/probe"]).wrappedValue = "first"
        host.layout()
        #expect(probes.seen["root/parent/probe"] == "first")
        #expect(probes.seen["root/other/probe"] == .some(nil), "the same element elsewhere has its own value")

        // A different container type rebuilds the subtree from scratch.
        session.spec = spec(parentType: "HStack")
        host.layout()
        #expect(probes.seen["root/parent/probe"] == "first")
        session.spec = spec(parentType: "ZStack")
        host.layout()
        #expect(probes.seen["root/parent/probe"] == "first")
    }

    @Test func hiddenInstancesKeepTheirValues() throws {
        let probes = Probes()
        let session = FormSession(spec: spec(visible: ["$state": "/show"]))
        session.store.set(true, at: "/show")
        let host = ScreenHosting.host(session, registry: registry(probes))
        defer { host.close() }
        try #require(probes.bindings["root/parent/probe"]).wrappedValue = "kept"
        session.store.set(false, at: "/show")
        host.layout()
        session.store.set(true, at: "/show")
        host.layout()
        #expect(probes.seen["root/parent/probe"] == "kept")
    }

    @Test func removedInstancesAndNewRootsDropTheirValues() throws {
        let probes = Probes()
        let session = FormSession(spec: spec())
        let host = ScreenHosting.host(session, registry: registry(probes))
        defer { host.close() }
        try #require(probes.bindings["root/parent/probe"]).wrappedValue = "typed"
        session.spec = spec(children: [])
        host.layout()
        session.spec = spec()
        host.layout()
        #expect(probes.seen["root/parent/probe"] == .some(nil), "re-added after removal: a fresh value")

        try #require(probes.bindings["root/parent/probe"]).wrappedValue = "typed"
        session.renderLimits.maxDepth = 2
        host.layout()
        session.renderLimits.maxDepth = 32
        host.layout()
        #expect(probes.seen["root/parent/probe"] == .some(nil), "cut off by the limits: a fresh value")

        try #require(probes.bindings["root/parent/probe"]).wrappedValue = "typed"
        session.spec = spec(root: "screen")
        host.layout()
        session.spec = spec()
        host.layout()
        #expect(probes.seen["root/parent/probe"] == .some(nil), "a new root: a fresh value")
    }

    /// A binding outlives its instance (a recycled row, a dismissed presentation, a late
    /// callback): once the instance is evicted, the binding neither writes into nor reads from a
    /// later instance at the same path.
    @Test func retainedBindingsCannotReachALaterInstance() throws {
        let probes = Probes()
        let session = FormSession(spec: spec())
        let host = ScreenHosting.host(session, registry: registry(probes))
        defer { host.close() }
        let retained = try #require(probes.bindings["root/parent/probe"])
        retained.wrappedValue = "typed"

        session.spec = spec(children: [])
        host.layout()
        retained.wrappedValue = "late write"
        #expect(retained.wrappedValue == nil, "an evicted binding reads no value")

        session.spec = spec()
        host.layout()
        #expect(probes.seen["root/parent/probe"] == .some(nil), "the re-added instance starts fresh")
        let current = try #require(probes.bindings["root/parent/probe"])
        current.wrappedValue = "new"
        retained.wrappedValue = "later write"
        host.layout()
        #expect(probes.seen["root/parent/probe"] == "new")
    }
}
