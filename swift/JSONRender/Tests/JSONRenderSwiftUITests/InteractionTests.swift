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

    @Test func aLongPressGateDecidesPerTouchSequence() async {
        let gate = LongPressGate()
        #expect(!gate.absorbsTap(), "a tap without a long press runs")

        gate.touchBegan()
        gate.fired()
        #expect(gate.absorbsTap(), "the tap ending a held touch runs nothing, however long the hold")
        #expect(!gate.absorbsTap(), "the next tap runs")

        // Held, then dragged off or cancelled: no tap ends it, and the next touch is a new one.
        gate.touchBegan()
        gate.fired()
        gate.touchEnded()
        gate.touchBegan()
        #expect(!gate.absorbsTap(), "a new touch's tap runs")

        // Held and cancelled with no new touch (an accessibility activation comes next): the
        // deferred clear for that touch clears it.
        gate.touchBegan()
        gate.fired()
        let cancelled = gate.touchEnded()
        gate.clear(ended: cancelled)
        #expect(!gate.held, "the mark clears after the touch ends")
        #expect(!gate.absorbsTap())

        // A late clear from an earlier touch leaves a newer held touch alone.
        gate.touchBegan()
        let earlier = gate.touchEnded()
        gate.touchBegan()
        gate.fired()
        gate.clear(ended: earlier)
        #expect(gate.absorbsTap(), "the earlier touch's clear doesn't reach the held one")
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

    /// A swipe group's `edge` and `allowsFullSwipe` resolve in the row's scope; an expression that
    /// doesn't resolve to a valid value turns full swipe off.
    @Test func swipeGroupPropsResolveInTheRowScope() {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "List", "repeat": ["statePath": "/rows", "key": "id"], "children": ["row"]],
            "row": ["type": "HStack", "children": ["title", "group"]],
            "title": ["type": "Text", "props": ["content": ["$item": "title"]]],
            "group": ["type": "SwipeActions", "props": ["edge": ["$item": "edge"], "allowsFullSwipe": ["$item": "full"]], "children": []],
        ], state: ["rows": [
            ["id": "a", "title": "A", "edge": "leading", "full": false],
            ["id": "b", "title": "B", "edge": "trailing", "full": true],
            ["id": "c", "title": "C", "edge": "sideways", "full": true],
            ["id": "d", "title": "D", "edge": "trailing"],
            ["id": "e", "title": "E", "edge": "leading", "full": "yes"],
        ]]))
        func attachments(_ id: String) -> InteractionAttachments {
            InteractionAttachments(at: InstancePath(scope: .main, steps: [.init(key: "root"), .init(key: "row", item: .key(id, occurrence: 0))]), session: session)
        }
        #expect(attachments("a").leading?.allowsFullSwipe == false && attachments("a").trailing == nil, "state puts it on the leading edge, no full swipe")
        #expect(attachments("b").trailing?.allowsFullSwipe == true && attachments("b").leading == nil)
        #expect(attachments("c").trailing?.allowsFullSwipe == false, "an invalid edge: trailing, full swipe off")
        #expect(attachments("d").trailing?.allowsFullSwipe == false, "an unresolved policy: full swipe off")
        #expect(attachments("e").leading?.allowsFullSwipe == false, "a non-boolean policy: full swipe off")

        session.store.set(true, at: "/rows/0/full")
        #expect(attachments("a").leading?.allowsFullSwipe == true, "the policy follows state")
    }

    /// Attachments streaming into a List row don't rebuild it: view state inside the row survives
    /// its first menu and swipe group. (Elsewhere a first ContextMenu rebuilds its element once.)
    @Test func streamedAttachmentsKeepTheHostsIdentity() throws {
        let probe = IdentityProbe()
        let registry = ComponentRegistry.screen.registering("Probe") { context in
            IdentityProbeView(name: context.props.string("name") ?? "", probe: probe)
        }
        func spec(card: [JSONValue], row: [JSONValue]) -> Spec {
            screenSpec([
                "root": ["type": "VStack", "children": ["card", "list"]],
                "card": ["type": "Card", "children": .array(["card-probe"] + card)],
                "card-probe": ["type": "Probe", "props": ["name": "card"]],
                "list": ["type": "List", "repeat": ["statePath": "/rows", "key": "id"], "children": ["row"]],
                "row": ["type": "HStack", "children": .array(["row-probe"] + row)],
                "row-probe": ["type": "Probe", "props": ["name": "row"]],
                "menu": ["type": "ContextMenu", "children": ["share"]],
                "share": Self.button("Share", on: ["action": "record"]),
                "swipe": ["type": "SwipeActions", "children": ["share"]],
            ], state: ["rows": [["id": "a"]]])
        }
        let session = FormSession(spec: spec(card: [], row: []))
        let host = ScreenHosting.host(session, registry: registry)
        defer { host.close() }
        host.layout()
        let first = probe.tokens
        try #require(first["card"] != nil && first["row"] != nil)
        for next in [spec(card: [], row: ["swipe"]), spec(card: [], row: ["menu", "swipe"]), spec(card: ["swipe"], row: ["menu", "swipe"])] {
            session.spec = next
            host.layout()
            #expect(probe.tokens == first, "view state survives the attachment arriving")
        }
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

        // One at a time: an activation while the same host action is still starting runs nothing.
        for (index, name) in ["Archive", "Pin", "Delete"].enumerated() {
            try #require(gamma.customActions.first { $0.name == name }).perform()
            #expect(await eventually { recorded.count == index + 1 })
            #expect(await eventually { !AttachedActivations.isReserved("record", in: session) })
        }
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

    /// The menu's accessibility actions: named by `accessibilityLabel`, without hidden or disabled
    /// items, and an action kept from before an item was disabled runs nothing.
    @Test func menuAccessibilityActionsFollowLabelsHiddenAndDisabled() async throws {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "Card", "children": ["title", "menu"]],
            "title": ["type": "Text", "props": ["content": "Message"]],
            "menu": ["type": "ContextMenu", "children": ["rename", "secret", "archive", "delete"]],
            "rename": Self.button("Rename", on: ["action": "record", "params": ["via": "rename"]],
                                  extra: ["props": ["label": "Rename", "accessibilityLabel": "Rename message"]]),
            "secret": Self.button("Secret", on: ["action": "record", "params": ["via": "secret"]],
                                  extra: ["props": ["label": "Secret", "accessibilityHidden": true]]),
            "archive": Self.button("Archive", on: ["action": "record", "params": ["via": "archive"]],
                                   extra: ["props": ["label": "Archive", "disabled": true]]),
            "delete": Self.button("Delete", on: ["action": "record", "params": ["via": "delete"]],
                                  extra: ["props": ["label": "Delete", "disabled": ["$state": "/ui/locked"]]]),
        ], state: ["ui": ["locked": false]]))
        var recorded: [JSONValue] = []
        session.actions.register("record") { params, _ in recorded.append(.object(params)) }
        let host = InteractionHost(JSONRenderView(session: session).jsonRenderRegistry(.screen))
        defer { host.close() }
        let node = try await host.wait {
            host.nodes().first { node in node.customActions.contains { $0.name == "Rename message" } }
        }
        #expect(Set(node.customActions.map(\.name)) == ["Rename message", "Delete"], "no hidden or disabled items")

        let delete = try #require(node.customActions.first { $0.name == "Delete" })
        session.store.set(true, at: "/ui/locked")
        try delete.perform()
        for _ in 0..<30 { await Task.yield() }
        #expect(recorded.isEmpty, "an item disabled since runs nothing")
        let refreshed = try await host.wait {
            host.nodes().first { node in node.customActions.contains { $0.name == "Rename message" } && !node.customActions.contains { $0.name == "Delete" } }
        }
        try #require(refreshed.customActions.first { $0.name == "Rename message" }).perform()
        #expect(await eventually { recorded == [["via": "rename"]] })
    }

    /// A menu or swipe action whose host action is still running runs nothing, like a busy Button.
    @Test func busyAttachedActionsDoNotRunAgain() async throws {
        let session = FormSession(spec: list(rowChildren: ["menu", "swipe"], [
            "menu": ["type": "ContextMenu", "children": ["sync"]],
            "sync": Self.button("Sync", on: ["action": "sync"]),
            "swipe": ["type": "SwipeActions", "children": ["upload"]],
            "upload": Self.button("Upload", on: ["action": "sync"]),
        ]))
        var entered = 0
        var release: CheckedContinuation<Void, Never>?
        session.actions.register("sync") { _, _ in
            entered += 1
            await withCheckedContinuation { release = $0 }
        }
        let host = InteractionHost(JSONRenderView(session: session).jsonRenderRegistry(.screen))
        defer { host.close() }
        let row = try await host.wait {
            host.nodes().first { node in node.label?.contains("Alpha") == true && node.customActions.contains { $0.name == "Sync" } }
        }
        let sync = try #require(row.customActions.first { $0.name == "Sync" })
        let upload = try #require(row.customActions.first { $0.name == "Upload" })
        try sync.perform()
        #expect(await eventually { entered == 1 })
        try sync.perform()
        try upload.perform()
        for _ in 0..<30 { await Task.yield() }
        #expect(entered == 1, "the running action isn't entered again")
        release?.resume()
        #expect(await eventually { !session.runningActions.contains("sync") })
    }

    /// An accessibility action kept from an open menu runs nothing once its group, or an ancestor
    /// of the element holding it, is hidden, or once the item became accessibility-hidden.
    @Test func retainedMenuActionsRecheckTheWholePath() async throws {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["wrapper"]],
            "wrapper": ["type": "VStack", "visible": ["$state": "/ui/showWrapper"], "children": ["card"]],
            "card": ["type": "Card", "children": ["title", "menu"]],
            "title": ["type": "Text", "props": ["content": "Message"]],
            "menu": ["type": "ContextMenu", "visible": ["$state": "/ui/showMenu"], "children": ["share", "pin"]],
            "share": Self.button("Share", on: ["action": "record", "params": ["via": "share"]]),
            "pin": Self.button("Pin", on: ["action": "record", "params": ["via": "pin"]],
                               extra: ["props": ["label": "Pin", "accessibilityHidden": ["$state": "/ui/hidePin"]]]),
        ], state: ["ui": ["showWrapper": true, "showMenu": true, "hidePin": false]]))
        var recorded: [JSONValue] = []
        session.actions.register("record") { params, _ in recorded.append(.object(params)) }
        let host = InteractionHost(JSONRenderView(session: session).jsonRenderRegistry(.screen))
        defer { host.close() }
        func actions() async throws -> (share: NSAccessibilityCustomAction, pin: NSAccessibilityCustomAction) {
            let node = try await host.wait {
                host.nodes().first { node in node.customActions.contains { $0.name == "Share" } && node.customActions.contains { $0.name == "Pin" } }
            }
            return (try #require(node.customActions.first { $0.name == "Share" }), try #require(node.customActions.first { $0.name == "Pin" }))
        }
        func settle() async { for _ in 0..<30 { await Task.yield() } }

        var kept = try await actions()
        session.store.set(false, at: "/ui/showMenu")
        try kept.share.perform()
        await settle()
        #expect(recorded.isEmpty, "the group is hidden")

        session.store.set(true, at: "/ui/showMenu")
        kept = try await actions()
        session.store.set(false, at: "/ui/showWrapper")
        try kept.share.perform()
        await settle()
        #expect(recorded.isEmpty, "an ancestor is hidden")

        session.store.set(true, at: "/ui/showWrapper")
        kept = try await actions()
        session.store.set(true, at: "/ui/hidePin")
        try kept.pin.perform()
        await settle()
        #expect(recorded.isEmpty, "the item became accessibility-hidden")
        try kept.share.perform()
        #expect(await eventually { recorded == [["via": "share"]] }, "a visible item still runs")
    }

    /// Two activations back to back, before either chain has started, enter the action once.
    @Test func backToBackActivationsEnterTheActionOnce() async throws {
        let session = FormSession(spec: list(rowChildren: ["menu"], [
            "menu": ["type": "ContextMenu", "children": ["sync", "again"]],
            "sync": Self.button("Sync", on: ["action": "sync"]),
            "again": Self.button("Sync again", on: ["action": "sync"]),
        ]))
        var entered = 0
        var release: CheckedContinuation<Void, Never>?
        session.actions.register("sync") { _, _ in
            entered += 1
            await withCheckedContinuation { release = $0 }
        }
        let host = InteractionHost(JSONRenderView(session: session).jsonRenderRegistry(.screen))
        defer { host.close() }
        let row = try await host.wait {
            host.nodes().first { node in node.label?.contains("Alpha") == true && node.customActions.contains { $0.name == "Sync" } }
        }
        let sync = try #require(row.customActions.first { $0.name == "Sync" })
        let again = try #require(row.customActions.first { $0.name == "Sync again" })
        try sync.perform()
        try sync.perform()
        try again.perform()
        #expect(await eventually { entered == 1 })
        for _ in 0..<30 { await Task.yield() }
        #expect(entered == 1, "only the first activation reaches the action")
        release?.resume()
        #expect(await eventually { !session.runningActions.contains("sync") && !AttachedActivations.isReserved("sync", in: session) })
        let fresh = try await host.wait {
            host.nodes().lazy.compactMap { node in node.customActions.first { $0.name == "Sync" } }.first
        }
        try fresh.perform()
        #expect(await eventually { entered == 2 }, "once the chain ends the action runs again")
        release?.resume()
    }

    /// The platform's swipe accessibility actions use the item's accessibilityLabel.
    @Test func swipeAccessibilityActionsFollowLabelsAndHidden() async throws {
        let session = FormSession(spec: list(rowChildren: ["swipe"], [
            "swipe": ["type": "SwipeActions", "children": ["rename", "secret", "archive"]],
            "rename": Self.button("Rename", on: Self.record(), extra: ["props": ["label": "Rename", "accessibilityLabel": "Rename message"]]),
            "secret": Self.button("Secret", on: Self.record(), extra: ["props": ["label": "Secret", "accessibilityHidden": true]]),
            "archive": Self.button("Archive", on: Self.record()),
        ]))
        let host = InteractionHost(JSONRenderView(session: session).jsonRenderRegistry(.screen))
        defer { host.close() }
        // macOS exposes the swipe buttons on the row's text node and on a row node: both are named
        // by the accessibility label.
        let nodes = try await host.wait {
            let found = host.nodes().filter { node in node.customActions.contains { $0.name == "Archive" } }
            return found.isEmpty ? nil : found
        }
        for node in nodes {
            let names = Set(node.customActions.map(\.name))
            #expect(names.contains("Rename message") && !names.contains("Rename"), "named by the accessibility label")
            // The platform exposes every swipe button: accessibilityHidden can't remove one (the
            // validator warns about it).
            #expect(names.contains("Secret"))
        }
    }

    /// Holding a NavigationLink inside a selectable List runs the link's longPress only: nothing is
    /// pushed, selected or pressed.
    @Test func holdingALinkInASelectableListOnlyRunsItsLongPress() async throws {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "NavigationStack", "props": ["path": ["$bindState": "/nav/path"]], "children": ["list", "detail"]],
            "list": ["type": "List", "props": ["selection": ["$bindState": "/ui/selected"]],
                     "on": ["press": ["action": "record", "params": ["via": "row"]]],
                     "repeat": ["statePath": "/rows", "key": "id"], "children": ["link"]],
            "link": ["type": "NavigationLink", "props": ["route": "detail", "label": ["$item": "title"]],
                     "on": ["longPress": ["action": "record", "params": ["via": "hold", "row": ["id": ["$item": "id"]]]]]],
            "detail": ["type": "NavigationDestination", "props": ["route": "detail"], "children": []],
        ], state: ["nav": ["path": []], "ui": ["selected": .null], "rows": rows]))
        var recorded: [JSONValue] = []
        session.actions.register("record") { params, _ in recorded.append(.object(params)) }
        let host = InteractionHost(JSONRenderView(session: session).jsonRenderRegistry(.screen))
        defer { host.close() }
        let beta = try await host.wait {
            host.nodes().first { node in node.label?.contains("Beta") == true && node.customActions.contains { $0.name == "Long press" } }
        }
        try #require(beta.customActions.first { $0.name == "Long press" }).perform()
        #expect(await eventually { recorded.count == 1 })
        for _ in 0..<30 { await Task.yield() }
        #expect(recorded == [["via": "hold", "row": ["id": "b"]]])
        #expect(session.store.peek(at: "/nav/path") == [], "nothing is pushed")
        #expect(session.store.peek(at: "/ui/selected") == .null, "nothing is selected")
    }
    #endif
}

/// Records, per name, the token a view keeps in `@State`: a new token means SwiftUI rebuilt it.
@MainActor
final class IdentityProbe {
    var tokens: [String: UUID] = [:]
}

private struct IdentityProbeView: View {
    let name: String
    let probe: IdentityProbe
    @State private var token = UUID()

    var body: some View {
        let _ = (probe.tokens[name] = token)
        Text(name)
    }
}
