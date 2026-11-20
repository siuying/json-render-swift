import Foundation
import SwiftUI
import Testing
@testable import JSONRenderSwiftUI

/// `List` rows: which value a row selects, which row an event resolves against, and when a
/// sectioned list has reached its end.
@Suite("List", .serialized)
@MainActor
struct ListTests {
    private func list(on: [String: JSONValue] = [:], props: [String: JSONValue] = [:], rows: [JSONValue], key: JSONValue = "id") -> Spec {
        var repeatConfig: [String: JSONValue] = ["statePath": "/rows"]
        if key != .null { repeatConfig["key"] = key }
        return screenSpec([
            "root": ["type": "List", "props": .object(props), "on": .object(on), "repeat": .object(repeatConfig), "children": ["row"]],
            "row": ["type": "Text", "props": ["content": ["$item": "title"]]],
        ], state: ["rows": .array(rows), "ui": ["selected": .null]])
    }

    /// A list ending in a Section of item rows and a loading Section shown while `/loading`.
    private let paginated = screenSpec([
        "root": ["type": "List", "on": ["endReached": ["action": "loadMore"]], "children": ["items", "loading"]],
        "items": ["type": "Section", "props": ["header": "Results"], "repeat": ["statePath": "/rows", "key": "id"], "children": ["row"]],
        "row": ["type": "Text", "props": ["content": ["$item": "title"]]],
        "loading": ["type": "Section", "visible": ["$state": "/loading"], "children": ["spinner"]],
        "spinner": ["type": "ProgressView"],
    ], state: ["rows": [["id": "a", "title": "A"], ["id": "b", "title": "B"]], "loading": false])

    @Test func endReachedFollowsTheLastItemRowNotALoadingRow() async {
        let session = FormSession(spec: paginated)
        var loads = 0
        session.actions.register("loadMore") { _, _ in loads += 1 }
        let host = ScreenHosting.host(session)
        defer { host.close() }
        #expect(await eventually { loads == 1 })
        session.store.set(true, at: "/loading")
        host.layout()
        for _ in 0..<30 { await Task.yield() }
        #expect(loads == 1, "showing the loading row does not load again")
        session.store.update([("/loading", false), ("/rows/-", ["id": "c", "title": "C"])])
        host.layout()
        #expect(await eventually { loads == 2 }, "a new last item loads again")
    }

    /// A list whose last item rows sit in a Section, with more children after it cut off by the
    /// render limits: the section is complete but the list is not, so it doesn't load more.
    @Test func aSectionedListDoesNotLoadWhileTheListIsCut() async {
        var elements: [String: JSONValue] = [
            "items": ["type": "Section", "repeat": ["statePath": "/rows", "key": "id"], "children": ["row"]],
            "row": ["type": "Text", "props": ["content": ["$item": "title"]]],
        ]
        var children: [JSONValue] = ["items"]
        for index in 0..<20 {
            elements["more\(index)"] = ["type": "Section", "children": []]
            children.append(.string("more\(index)"))
        }
        elements["root"] = ["type": "List", "on": ["endReached": ["action": "loadMore"]], "children": .array(children)]
        let session = FormSession(
            spec: screenSpec(elements, state: ["rows": [["id": "a", "title": "A"], ["id": "b", "title": "B"]]]),
            renderLimits: RenderLimits(maxElements: 6)
        )
        let plan = session.renderPlan
        #expect(plan.cut.contains(0) && !plan.cut.contains(1), "the list is cut, its first section is not")
        var loads = 0
        session.actions.register("loadMore") { _, _ in loads += 1 }
        let host = ScreenHosting.host(session)
        defer { host.close() }
        host.scroll(to: 1)
        for _ in 0..<50 { await Task.yield() }
        #expect(loads == 0)
    }

    /// The end is a row's full path: when the last section empties, the previous section's last
    /// row is a new end even with the same key and count.
    @Test func theEndIsTheLastRowOfTheLastSectionWithVisibleRows() async {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "List", "on": ["endReached": ["action": "loadMore"]], "children": ["first", "second"]],
            "first": ["type": "Section", "repeat": ["statePath": "/first", "key": "id"], "children": ["row"]],
            "second": ["type": "Section", "repeat": ["statePath": "/second", "key": "id"], "children": ["row"]],
            "row": ["type": "Text", "props": ["content": ["$item": "title"]], "visible": ["$item": "hidden", "not": true]],
        ], state: ["first": [["id": "x", "title": "First x"]], "second": [["id": "x", "title": "Second x"]]]))
        var loads = 0
        session.actions.register("loadMore") { _, _ in loads += 1 }
        let host = ScreenHosting.host(session)
        defer { host.close() }
        #expect(await eventually { loads == 1 })
        session.store.set(true, at: "/second/0/hidden")
        host.layout()
        #expect(await eventually { loads == 2 }, "the second section has no visible rows: the first's x is the end")
    }

    #if os(macOS)
    @Test func tappingARowStoresItsTypedKeyAndPressResolvesThatRow() async throws {
        let session = FormSession(spec: list(
            on: ["press": ["action": "record", "params": ["index": ["$index": true], "title": ["value": ["$item": "title"]]]]],
            props: ["selection": ["$bindState": "/ui/selected"]],
            rows: [["id": 7, "title": "Seven"], ["id": "x", "title": "Ex"], ["title": "Keyless"]]
        ))
        var recorded: [JSONValue] = []
        session.actions.register("record") { params, _ in recorded.append(.object(params)) }
        let host = InteractionHost(JSONRenderView(session: session).jsonRenderRegistry(.screen))
        defer { host.close() }

        try await host.node(role: "AXButton", label: "Seven").press()
        #expect(await eventually { recorded.count == 1 })
        #expect(session.store.peek(at: "/ui/selected") == 7, "the key keeps its type")
        #expect(recorded.first == ["index": 0, "title": ["value": "Seven"]])

        try await host.node(role: "AXButton", label: "Keyless").press()
        #expect(await eventually { recorded.count == 2 })
        #expect(session.store.peek(at: "/ui/selected") == 2, "a row without a key selects its index")
        #expect(recorded.last == ["index": 2, "title": ["value": "Keyless"]])
    }

    @Test func deletingARowResolvesThatRow() async throws {
        let session = FormSession(spec: list(
            on: ["delete": ["action": "removeState", "params": ["statePath": "/rows", "index": ["$index": true]]]],
            rows: [["id": "a", "title": "Alpha"], ["id": "b", "title": "Beta"], ["id": "c", "title": "Gamma"]]
        ))
        let host = InteractionHost(JSONRenderView(session: session).jsonRenderRegistry(.screen))
        defer { host.close() }
        let beta = try await host.wait {
            host.nodes().first { node in node.customActions.contains { $0.name == "Delete" } && node.label?.contains("Beta") == true }
        }
        try #require(beta.customActions.first { $0.name == "Delete" }).perform()
        #expect(await eventually { session.store.peek(at: "/rows")?.arrayValue?.count == 2 })
        #expect(session.store.peek(at: "/rows")?.arrayValue?.compactMap { $0["id"]?.stringValue } == ["a", "c"])
    }
    #endif
}
