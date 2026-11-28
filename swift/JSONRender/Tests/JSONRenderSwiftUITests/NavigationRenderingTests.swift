import Foundation
import SwiftUI
import Testing
@testable import JSONRenderSwiftUI

/// How the app-structure renderers use the plan: sheets and toolbar items are attached rather than
/// laid out, a stack's root content excludes its path entries, a sidebar list selects natively.
@Suite("Navigation: rendering")
@MainActor
struct NavigationRenderingTests {
    @Test func sheetsAndToolbarItemsAreNotLaidOut() throws {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["text", "item", "sheet"]],
            "text": ["type": "Text", "props": ["content": "Body"]],
            "item": ["type": "ToolbarItem", "children": ["add"]],
            "add": ["type": "Button", "props": ["label": "Add"]],
            "sheet": ["type": "Sheet", "props": ["isPresented": ["$bindState": "/s"]], "children": ["inside"]],
            "inside": ["type": "Text", "props": ["content": "Inside"]],
        ], state: ["s": false]), screenSemantics: true)
        let node = try #require(session.planNode(at: ["root"]))
        #expect(node.children.map(\.key) == ["text", "item", "sheet"])
        #expect(ChildSelection.inPlace.children(of: node, spec: session.spec, screenSemantics: true).map(\.key) == ["text"])
        #expect(session.lastVisibleRow(of: node, parent: ["root"])?.key == "text", "endReached never waits for an attachment")
        ScreenHosting.mount(session)
    }

    @Test func aStacksRootContentExcludesItsEntries() throws {
        let session = FormSession(spec: NavigationTests.stackSpec(path: [NavigationTests.entry("a")]), screenSemantics: true)
        let node = try #require(session.planNode(at: ["stack"]))
        #expect(node.children.map(\.key) == ["home", "detail"])
        #expect(ChildSelection.rootContent.children(of: node, spec: session.spec, screenSemantics: true).map(\.key) == ["home"])
    }

    /// The native selection writes the row's value and dispatches `press` with that row's item.
    @Test func aNativeSelectionWritesAndPresses() async throws {
        var json = try Fixtures.json("screens/master-detail.json")
        json = json.setting(["press": ["action": "picked", "params": ["contact": ["id": ["$item": "id"]]]]], at: "/elements/sidebar/on")
        json = json.setting("c1", at: "/state/ui/selectedId")
        let session = FormSession(spec: Spec(json: json))
        var picked: [JSONValue] = []
        session.actions.register("picked") { params, _ in picked.append(params["contact"]?["id"] ?? .null) }
        let element = try #require(session.spec?.elements["sidebar"])
        let context = ComponentContext(
            key: "sidebar", element: element, props: Props([:]), session: session,
            bindings: Expressions.bindings(in: element.props), path: ["split", "sidebar"]
        )
        let rows = ListRows(list: context, selection: context.binding("selection", emitsChange: false), pressable: true, deletable: false)
        let native = rows.nativeSelection(writing: context.binding("selection", emitsChange: false))
        // Rows are tagged with their paths.
        let row = { (id: String) in InstancePath(scope: .main, steps: [.init(key: "split"), .init(key: "sidebar"), .init(key: "sidebar-row", item: .key(id, occurrence: 0))]) }
        #expect(native.wrappedValue == row("c1"))
        native.wrappedValue = row("c2")
        #expect(session.store.peek(at: "/ui/selectedId") == "c2")
        #expect(await eventually { picked == ["c2"] })
        native.wrappedValue = nil
        #expect(session.store.peek(at: "/ui/selectedId") == .null)
    }

    /// Every app fixture renders with each of its screens pushed and its sheets presented.
    @Test(arguments: ["tabbed-app", "drilldown", "settings-flow", "master-detail"])
    func everyScreenOfAFixtureRenders(_ name: String) async throws {
        let session = FormSession(spec: Spec(json: try Fixtures.json("screens/\(name).json")))
        ScreenHosting.mount(session)
        let spec = try #require(session.spec)
        for (key, element) in spec.elements where element.type == "NavigationDestination" {
            guard let route = element.props["route"]?.stringValue,
                  let stack = spec.elements.first(where: { $0.value.type == "NavigationStack" && $0.value.children.contains(key) })?.key
            else { continue }
            await session.perform("push", params: ["route": .string(route), "stack": .string(stack), "params": ["id": "t1", "title": "T", "name": "N"]])
            #expect(session.renderPlan.instancesByKey[key]?.isEmpty == false, "\(name): \(route) pushed")
            ScreenHosting.mount(session)
        }
        for (key, element) in spec.elements where element.type == "Sheet" {
            await session.perform("present", params: ["sheet": .string(key)])
            #expect(element.children.allSatisfy { session.renderPlan.instancesByKey[$0] != nil }, "\(name): \(key) presented")
            ScreenHosting.mount(session)
        }
    }
}
