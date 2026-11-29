import Foundation
import SwiftUI
import Testing
@testable import JSONRenderSwiftUI

/// Long press, context menus and swipe actions: what each dispatches (with the row's `$item` /
/// `$index` inside a repeat), which menu items and swipe buttons show, and how swipe buttons
/// combine with the list's Delete. Driven through the accessibility actions an assistive client
/// sees (macOS).
@Suite("Interactions", .serialized)
@MainActor
struct InteractionTests {
    private let rows: JSONValue = [
        ["id": "a", "title": "Alpha", "pinned": false],
        ["id": "b", "title": "Beta", "pinned": false],
        ["id": "c", "title": "Gamma", "pinned": true],
    ]

    private static func record(_ extra: [String: JSONValue] = [:]) -> JSONValue {
        // A top-level `$item` param is the field's state path; nested, it is the value.
        var params: [String: JSONValue] = ["row": ["id": ["$item": "id"]], "index": ["$index": true]]
        params.merge(extra) { $1 }
        return ["action": "record", "params": .object(params)]
    }

    private static func button(_ label: String, on press: JSONValue, extra: [String: JSONValue] = [:]) -> JSONValue {
        var element: [String: JSONValue] = ["type": "Button", "props": ["label": .string(label)], "on": ["press": press]]
        element.merge(extra) { $1 }
        return .object(element)
    }

    /// A List repeating an HStack row over `/rows` with `rowChildren` after its title.
    private func list(on: [String: JSONValue] = [:], rowChildren: [JSONValue], _ more: [String: JSONValue]) -> Spec {
        var elements: [String: JSONValue] = [
            "root": ["type": "List", "on": .object(on), "repeat": ["statePath": "/rows", "key": "id"], "children": ["row"]],
            "row": ["type": "HStack", "children": .array(["title"] + rowChildren)],
            "title": ["type": "Text", "props": ["content": ["$item": "title"]]],
        ]
        elements.merge(more) { $1 }
        return screenSpec(elements, state: ["rows": rows])
    }

    @Test func aLongPressGateAbsorbsOnlyTheTapThatEndsTheHold() {
        let gate = LongPressGate()
        #expect(!gate.absorbsTap(), "a tap without a long press runs")
        gate.fired()
        #expect(gate.absorbsTap(), "the tap ending the hold runs nothing")
        #expect(!gate.absorbsTap(), "the next tap runs")
    }

    @Test func attachmentsAreReadFromThePlan() {
        let session = FormSession(spec: list(rowChildren: ["menu", "lead", "trail", "trail2"], [
            "menu": ["type": "ContextMenu", "children": []],
            "lead": ["type": "SwipeActions", "props": ["edge": "leading", "allowsFullSwipe": false], "children": []],
            "trail": ["type": "SwipeActions", "children": []],
            "trail2": ["type": "SwipeActions", "props": ["edge": "trailing"], "children": []],
        ]))
        let row = InstancePath(scope: .main, steps: [.init(key: "root"), .init(key: "row", item: .key("a", occurrence: 0))])
        let attachments = InteractionAttachments(at: row, session: session)
        #expect(attachments.contextMenu?.key == "menu")
        #expect(attachments.leading?.child.key == "lead")
        #expect(attachments.leading?.allowsFullSwipe == false)
        #expect(attachments.trailing?.child.key == "trail", "the first group of an edge wins")
        #expect(attachments.trailing?.allowsFullSwipe == true)
        let renderedChildren = session.planNode(at: row).map { ChildSelection.inPlace.children(of: $0, spec: session.spec, screenSemantics: true).map(\.key) }
        #expect(renderedChildren == ["title"], "attachments are not laid out in the row")
    }

    #if os(macOS)
    @Test func holdingARowDispatchesLongPressWithThatRow() async throws {
        let session = FormSession(spec: list(on: ["longPress": Self.record()], rowChildren: [], [:]))
        var recorded: [JSONValue] = []
        session.actions.register("record") { params, _ in recorded.append(.object(params)) }
        let host = InteractionHost(JSONRenderView(session: session).jsonRenderRegistry(.screen))
        defer { host.close() }
        let beta = try await host.wait {
            host.nodes().first { $0.customActions.contains { $0.name == "Long press" } && $0.label?.contains("Beta") == true }
        }
        try #require(beta.customActions.first { $0.name == "Long press" }).perform()
        #expect(await eventually { recorded.count == 1 })
        #expect(recorded.first == ["row": ["id": "b"], "index": 1])
    }

    @Test func contextMenuItemsResolveTheRowItemAndFollowVisible() async throws {
        let session = FormSession(spec: list(rowChildren: ["menu"], [
            "menu": ["type": "ContextMenu", "children": ["pin", "unpin", "divider", "delete"]],
            "pin": Self.button("Pin", on: ["action": "setState", "params": ["statePath": ["$item": "pinned"], "value": true]],
                               extra: ["visible": ["$item": "pinned", "not": true]]),
            "unpin": Self.button("Unpin", on: ["action": "setState", "params": ["statePath": ["$item": "pinned"], "value": false]],
                                 extra: ["visible": ["$item": "pinned"]]),
            "divider": ["type": "Divider"],
            "delete": Self.button("Delete", on: ["action": "removeState", "params": ["statePath": "/rows", "index": ["$index": true]]],
                                  extra: ["props": ["label": "Delete", "role": "destructive"]]),
        ]))
        let host = InteractionHost(JSONRenderView(session: session).jsonRenderRegistry(.screen))
        defer { host.close() }
        /// The custom action names of the row titled `title`, once they include `expected`.
        func actions(of title: String, including expected: String) async throws -> Set<String> {
            let node = try await host.wait {
                host.nodes().first { node in node.label?.contains(title) == true && node.customActions.contains { $0.name == expected } }
            }
            return Set(node.customActions.map(\.name))
        }
        #expect(try await actions(of: "Beta", including: "Pin") == ["Pin", "Delete"])
        #expect(try await actions(of: "Gamma", including: "Unpin") == ["Unpin", "Delete"])

        let beta = try await host.wait { host.nodes().first { $0.label?.contains("Beta") == true && !$0.customActions.isEmpty } }
        try #require(beta.customActions.first { $0.name == "Pin" }).perform()
        #expect(await eventually { session.store.peek(at: "/rows/1/pinned") == true }, "Pin writes the held row's item")
        #expect(try await actions(of: "Beta", including: "Unpin") == ["Unpin", "Delete"], "the menu follows the item's state")

        let alpha = try await host.wait { host.nodes().first { $0.label?.contains("Alpha") == true && !$0.customActions.isEmpty } }
        try #require(alpha.customActions.first { $0.name == "Delete" }).perform()
        #expect(await eventually { session.store.peek(at: "/rows")?.arrayValue?.compactMap { $0["id"]?.stringValue } == ["b", "c"] })
    }

    @Test func swipeButtonsFollowTheListsDeleteOnTheTrailingEdge() async throws {
        let more: [String: JSONValue] = [
            "lead": ["type": "SwipeActions", "props": ["edge": "leading"], "children": ["pin"]],
            "pin": Self.button("Pin", on: Self.record(["button": "pin"]), extra: ["props": ["label": "Pin", "tint": "warning"]]),
            "trail": ["type": "SwipeActions", "children": ["archive"]],
            "archive": Self.button("Archive", on: Self.record(["button": "archive"])),
        ]
        let session = FormSession(spec: list(on: ["delete": Self.record(["button": "delete"])], rowChildren: ["lead", "trail"], more))
        var recorded: [JSONValue] = []
        session.actions.register("record") { params, _ in recorded.append(.object(params)) }
        let host = InteractionHost(JSONRenderView(session: session).jsonRenderRegistry(.screen))
        defer { host.close() }
        let gamma = try await host.wait {
            host.nodes().first { node in node.label?.contains("Gamma") == true && node.customActions.contains { $0.name == "Archive" } }
        }
        let names = gamma.customActions.map(\.name)
        #expect(Set(names) == ["Delete", "Archive", "Pin"])

        for name in ["Archive", "Pin", "Delete"] {
            try #require(gamma.customActions.first { $0.name == name }).perform()
        }
        #expect(await eventually { recorded.count == 3 })
        #expect(recorded == [
            ["row": ["id": "c"], "index": 2, "button": "archive"],
            ["row": ["id": "c"], "index": 2, "button": "pin"],
            ["row": ["id": "c"], "index": 2, "button": "delete"],
        ])
    }

    @Test func aHiddenSwipeGroupAndAListWithoutDeleteShowNoButtons() async throws {
        let session = FormSession(spec: list(rowChildren: ["trail"], [
            "trail": ["type": "SwipeActions", "visible": ["$item": "pinned"], "children": ["archive"]],
            "archive": Self.button("Archive", on: Self.record()),
        ]))
        let host = InteractionHost(JSONRenderView(session: session).jsonRenderRegistry(.screen))
        defer { host.close() }
        let gamma = try await host.wait {
            host.nodes().first { node in node.label?.contains("Gamma") == true && !node.customActions.isEmpty }
        }
        #expect(gamma.customActions.map(\.name) == ["Archive"], "no Delete without on.delete")
        let alpha = host.nodes().filter { $0.label?.contains("Alpha") == true }
        #expect(alpha.allSatisfy { $0.customActions.isEmpty }, "the group is hidden on unpinned rows")
    }

    @Test func holdingARepeatedCardDispatchesLongPressWithItsItem() async throws {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "repeat": ["statePath": "/rows", "key": "id"], "children": ["card"]],
            "card": ["type": "Card", "on": ["longPress": Self.record(["via": "hold"])], "children": ["title"]],
            "title": ["type": "Text", "props": ["content": ["$item": "title"]]],
        ], state: ["rows": rows]))
        var recorded: [JSONValue] = []
        session.actions.register("record") { params, _ in recorded.append(.object(params)) }
        let host = InteractionHost(JSONRenderView(session: session).jsonRenderRegistry(.screen))
        defer { host.close() }
        let hold = try await host.wait {
            host.nodes().first { node in node.label?.contains("Beta") == true && node.customActions.contains { $0.name == "Long press" } }
        }
        try #require(hold.customActions.first { $0.name == "Long press" }).perform()
        #expect(await eventually { recorded == [["row": ["id": "b"], "index": 1, "via": "hold"]] })
    }

    @Test func aRepeatedCardsContextMenuResolvesItsItem() async throws {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "repeat": ["statePath": "/rows", "key": "id"], "children": ["card"]],
            "card": ["type": "Card", "children": ["title", "menu"]],
            "title": ["type": "Text", "props": ["content": ["$item": "title"]]],
            "menu": ["type": "ContextMenu", "children": ["share"]],
            "share": Self.button("Share", on: Self.record()),
        ], state: ["rows": rows]))
        var recorded: [JSONValue] = []
        session.actions.register("record") { params, _ in recorded.append(.object(params)) }
        let host = InteractionHost(JSONRenderView(session: session).jsonRenderRegistry(.screen))
        defer { host.close() }
        let shares = try await host.wait {
            let found = host.nodes().compactMap { $0.customActions.first { $0.name == "Share" } }
            return found.count == 3 ? found : nil
        }
        try shares[2].perform()
        #expect(await eventually { recorded.count == 1 })
        #expect(recorded.first?["row"]?["id"]?.stringValue != nil, "Share resolves its card's item")
    }

    @Test func aButtonsLongPressRunsItsBindingsNotPress() async throws {
        let session = FormSession(spec: screenSpec([
            "root": Self.button("Compose", on: ["action": "record", "params": ["via": "press"]],
                                extra: ["on": ["press": ["action": "record", "params": ["via": "press"]], "longPress": ["action": "record", "params": ["via": "hold"]]]]),
        ]))
        var recorded: [JSONValue] = []
        session.actions.register("record") { params, _ in recorded.append(.object(params)) }
        let host = InteractionHost(JSONRenderView(session: session).jsonRenderRegistry(.screen))
        defer { host.close() }
        let button = try await host.wait {
            host.nodes().first { node in node.customActions.contains { $0.name == "Long press" } }
        }
        try #require(button.customActions.first { $0.name == "Long press" }).perform()
        #expect(await eventually { recorded == [["via": "hold"]] })
    }

    @Test func aNavigationLinksLongPressDoesNotPush() async throws {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "NavigationStack", "props": ["path": ["$bindState": "/nav/path"]], "children": ["link", "detail"]],
            "link": ["type": "NavigationLink", "props": ["route": "detail", "label": "Open"],
                     "on": ["longPress": ["action": "record"]]],
            "detail": ["type": "NavigationDestination", "props": ["route": "detail"], "children": []],
        ], state: ["nav": ["path": []]]))
        var holds = 0
        session.actions.register("record") { _, _ in holds += 1 }
        let host = InteractionHost(JSONRenderView(session: session).jsonRenderRegistry(.screen))
        defer { host.close() }
        let link = try await host.wait {
            host.nodes().first { node in node.customActions.contains { $0.name == "Long press" } }
        }
        try #require(link.customActions.first { $0.name == "Long press" }).perform()
        #expect(await eventually { holds == 1 })
        for _ in 0..<20 { await Task.yield() }
        #expect(session.store.peek(at: "/nav/path") == [], "nothing is pushed")
    }
    #endif
}
