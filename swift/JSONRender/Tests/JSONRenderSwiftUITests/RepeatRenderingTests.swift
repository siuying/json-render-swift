import Foundation
import SwiftUI
import Testing
@testable import JSONRenderSwiftUI

/// `repeat` renders in both registries, and a state change re-renders only the rows it affects.
@Suite("Repeat: rendering", .serialized)
@MainActor
struct RepeatRenderingTests {
    /// Counts body evaluations of `Probe` instances by path and records what they show.
    final class Probes {
        var renders: [String: Int] = [:]
        var shown: [String: String] = [:]
        var order: [String] = []

        func reset() {
            renders = [:]
            order = []
        }
    }

    private func registry(_ base: ComponentRegistry, _ probes: Probes) -> ComponentRegistry {
        base.registering("Probe", acceptsChildren: false) { context in
            let path = context.path.description
            let text = context.props.string("text") ?? ""
            let _ = (probes.renders[path, default: 0] += 1)
            let _ = (probes.shown[path] = text)
            let _ = probes.order.append(path)
            Text(text)
        }
    }

    private let probe: JSONValue = ["type": "Probe", "props": ["text": ["$template": "${title} #${/count}"]]]

    private func spec(_ count: Int, listType: String = "VStack") -> Spec {
        RepeatSpecs.todos((0..<count).map { RepeatSpecs.item("i\($0)", "T\($0)") }, rowChildren: ["row": probe],
                          listType: listType, extraState: ["count": 1])
    }

    @Test(arguments: ["swiftui", "swiftui-screen"])
    func bothRegistriesRenderRepeatedChildren(_ catalog: String) {
        let probes = Probes()
        let base: ComponentRegistry = catalog == "swiftui" ? .standard : .screen
        let session = FormSession(spec: spec(3))
        let host = ScreenHosting.host(session, registry: registry(base, probes))
        defer { host.close() }
        #expect(probes.order == ["root/list/row[i0]", "root/list/row[i1]", "root/list/row[i2]"])
        #expect(probes.shown["root/list/row[i1]"] == "T1 #1")
    }

    @Test func editingOneItemRerendersOnlyItsRow() {
        let probes = Probes()
        let session = FormSession(spec: spec(50))
        let host = ScreenHosting.host(session, registry: registry(.screen, probes))
        defer { host.close() }
        #expect(probes.renders.count == 50)
        probes.reset()
        session.store.set("edited", at: "/todos/7/title")
        host.layout()
        #expect(probes.renders == ["root/list/row[i7]": 1], "\(probes.renders)")
        #expect(probes.shown["root/list/row[i7]"] == "edited #1")
    }

    @Test func appendingAnItemRendersOnlyTheNewRow() {
        let probes = Probes()
        let session = FormSession(spec: spec(50))
        let host = ScreenHosting.host(session, registry: registry(.screen, probes))
        defer { host.close() }
        probes.reset()
        let items = session.store.peek(at: "/todos")?.arrayValue ?? []
        session.store.set(.array(items + [RepeatSpecs.item("new", "New")]), at: "/todos")
        host.layout()
        #expect(probes.renders == ["root/list/row[new]": 1], "\(probes.renders)")

        probes.reset()
        session.store.set(.array(Array(items.dropFirst(2)) + [RepeatSpecs.item("new", "New")]), at: "/todos")
        host.layout()
        // Removing the first two items moves every other item up: their `$index` and pointers
        // change, so they re-render; nothing renders twice.
        #expect(probes.renders.values.allSatisfy { $0 == 1 })
        #expect(probes.renders["root/list/row[i0]"] == nil, "a removed row never renders with another item's data")
    }

    @Test func reorderedRowsRenderInTheirNewOrder() throws {
        let probes = Probes()
        let session = FormSession(spec: spec(3))
        let host = ScreenHosting.host(session, registry: registry(.screen, probes))
        defer { host.close() }
        session.store.set(.array((session.store.peek(at: "/todos")?.arrayValue ?? []).reversed()), at: "/todos")
        host.layout()
        let node = try #require(session.planNode(at: ["root", "list"]))
        #expect(node.children.map(\.id.description) == ["row[i2]", "row[i1]", "row[i0]"])
        #expect(node.children.map(\.scope?.index) == [0, 1, 2])
        #expect(probes.shown["root/list/row[i2]"] == "T2 #1")
        probes.reset()
        ScreenHosting.mount(session, registry: registry(.screen, probes))
        #expect(probes.order == ["root/list/row[i2]", "root/list/row[i1]", "root/list/row[i0]"])
    }

    @Test func filteredItemsRenderNothing() {
        let probes = Probes()
        let items: [JSONValue] = [["id": "a", "title": "A", "done": true], ["id": "b", "title": "B", "done": false]]
        let session = FormSession(spec: RepeatSpecs.todos(items, rowChildren: ["row": probe],
                                                          listVisible: ["$item": "done", "not": true], extraState: ["count": 1]))
        let host = ScreenHosting.host(session, registry: registry(.screen, probes))
        defer { host.close() }
        #expect(probes.order == ["root/list/row[b]"])
        probes.reset()
        session.store.set(false, at: "/todos/0/done")
        host.layout()
        #expect(probes.order == ["root/list/row[a]"], "un-filtering a re-renders only a")
    }
}
