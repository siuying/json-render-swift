import Foundation
import SwiftUI
import Testing
@testable import JSONRenderSwiftUI
#if os(macOS)
import AppKit
#endif

/// A screen's segmented `Picker`: icon options, no title outside a `Form`, and a filter bound to
/// UI state that hides repeated rows.
@Suite("Segmented Picker", .serialized)
@MainActor
struct SegmentedPickerTests {
    private static let options: JSONValue = [
        ["label": "All", "value": "all"],
        ["label": "Cafés", "value": "cafe", "systemImage": "cup.and.saucer"],
        ["label": "Roasteries", "value": "roastery", "systemImage": ""],
    ]

    private func picker(_ variant: CatalogVariant, style: String = "segmented") -> PickerComponent {
        let props: [String: JSONValue] = [
            "label": "Show", "selection": ["$bindState": "/ui/filter"], "style": .string(style), "options": Self.options,
        ]
        let session = FormSession(spec: screenSpec(["root": ["type": "Picker", "props": .object(props)]], state: ["ui": ["filter": "all"]]))
        let context = ComponentContext(
            key: "root", element: Element(type: "Picker", props: props),
            props: Props(Expressions.resolveProps(props, state: session.store)),
            session: session, bindings: Expressions.bindings(in: props)
        )
        return PickerComponent(context: context, variant: variant)
    }

    @Test func screenOptionsCarryTheirSymbolAndTheFormsCatalogIgnoresIt() {
        #expect(picker(.screen).options.map(\.systemImage) == [nil, "cup.and.saucer", nil], "an empty symbol is none")
        #expect(picker(.forms).options.map(\.systemImage) == [nil, nil, nil])
        #expect(picker(.screen).options.map(\.label) == ["All", "Cafés", "Roasteries"])
    }

    @Test func aScreenSegmentedPickerOutsideAFormHasNoTitle() {
        #expect(picker(.screen).showsFieldTitle == false)
        #expect(picker(.forms).showsFieldTitle == true, "the forms catalog keeps its title")
        #expect(picker(.screen, style: "menu").showsFieldTitle == false)
    }

    #if os(macOS)
    private func hosted(_ elements: [String: JSONValue], state: JSONValue) -> (FormSession, InteractionHost) {
        let session = FormSession(spec: screenSpec(elements, state: state))
        return (session, InteractionHost(JSONRenderView(session: session).jsonRenderRegistry(.screen)))
    }

    private func filterElements(root: JSONValue) -> [String: JSONValue] {
        [
            "root": root,
            "filter": ["type": "Picker", "props": [
                "label": "Show", "selection": ["$bindState": "/ui/filter"], "style": "segmented", "options": Self.options,
            ]],
            "rows": ["type": "VStack", "repeat": ["statePath": "/stores", "key": "id"], "children": ["row"]],
            "row": ["type": "Text", "props": ["content": ["$item": "name"]], "visible": ["$or": [
                ["$state": "/ui/filter", "eq": "all"],
                ["$item": "kind", "eq": ["$state": "/ui/filter"]],
            ]]],
        ]
    }

    private static let state: JSONValue = [
        "ui": ["filter": "all"],
        "stores": [
            ["id": "a", "name": "Harbour Street", "kind": "cafe"],
            ["id": "b", "name": "The Roastery", "kind": "roastery"],
        ],
    ]

    private func labels(_ host: InteractionHost) -> Set<String> {
        Set(host.nodes().compactMap(\.label))
    }

    @Test func theSelectionFiltersRowsAboveWhichItSits() async throws {
        let (session, host) = hosted(filterElements(root: ["type": "VStack", "children": ["filter", "rows"]]), state: Self.state)
        defer { host.close() }
        _ = try await host.wait { labels(host).contains("The Roastery") ? true : nil }
        #expect(labels(host).contains("Harbour Street"))
        #expect(!host.nodes().contains { $0.label == "Show" && $0.role == NSAccessibility.Role.staticText.rawValue }, "no title above the control outside a Form")
        session.store.set("cafe", at: "/ui/filter")
        _ = try await host.wait { labels(host).contains("The Roastery") ? nil : true }
        #expect(labels(host).contains("Harbour Street"))
    }

    @Test func aSegmentPressWritesTheBoundSelection() async throws {
        let (session, host) = hosted(filterElements(root: ["type": "VStack", "children": ["filter", "rows"]]), state: Self.state)
        defer { host.close() }
        let control = try await host.view(NSSegmentedControl.self)
        #expect(control.segmentCount == 3)
        #expect(control.image(forSegment: 1) != nil, "the café segment shows its symbol")
        control.selectedSegment = 2
        _ = control.sendAction(control.action, to: control.target)
        #expect(await eventually { session.store.value(at: "/ui/filter") == "roastery" })
        _ = try await host.wait { labels(host).contains("Harbour Street") ? nil : true }
    }

    @Test func itWorksAsTheFirstRowOfAList() async throws {
        let (session, host) = hosted(
            filterElements(root: ["type": "List", "children": ["filter", "section"]]).merging([
                "section": ["type": "Section", "props": ["header": "Stores"], "repeat": ["statePath": "/stores", "key": "id"], "children": ["row"]],
            ]) { $1 },
            state: Self.state
        )
        defer { host.close() }
        _ = try await host.wait { labels(host).contains("The Roastery") ? true : nil }
        session.store.set("roastery", at: "/ui/filter")
        _ = try await host.wait { labels(host).contains("Harbour Street") ? nil : true }
        #expect(labels(host).contains("The Roastery"))
    }

    @Test func insideAFormTheTitleShows() async throws {
        let (_, host) = hosted([
            "root": ["type": "Form", "children": ["section"]],
            "section": ["type": "Section", "children": ["filter"]],
            "filter": ["type": "Picker", "props": [
                "label": "Show", "selection": ["$bindState": "/ui/filter"], "style": "segmented", "options": Self.options,
            ]],
        ], state: Self.state)
        defer { host.close() }
        _ = try await host.wait { host.nodes().first { $0.label == "Show" && $0.role == NSAccessibility.Role.staticText.rawValue } }
    }
    #endif
}
