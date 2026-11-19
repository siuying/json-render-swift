import Foundation
import SwiftUI
import Testing
@testable import JSONRenderSwiftUI

/// Compares what the native components declare and read with the contract generated from the
/// TypeScript catalogs (Generated/CatalogContract.generated.swift, `pnpm gen:contract`).
@Suite("Catalog contract")
@MainActor
struct ContractTests {
    private func compare(_ registry: ComponentRegistry, with generated: [String: ComponentContract], _ catalog: String) {
        #expect(Set(registry.types) == Set(generated.keys), "\(catalog): registered types match the catalog")
        for type in registry.types {
            guard let expected = generated[type] else { continue }
            guard let declared = registry.contracts[type] else {
                Issue.record("\(catalog): \(type) declares no contract")
                continue
            }
            #expect(declared.props.keys.sorted() == expected.props.keys.sorted(), "\(catalog): \(type) prop keys")
            for (key, values) in expected.props where declared.props[key] != values {
                Issue.record("\(catalog): \(type).\(key) values: declared \(declared.props[key]?.sorted() ?? []), catalog \(values.sorted())")
            }
            #expect(declared.events == expected.events, "\(catalog): \(type) events")
            #expect(declared.acceptsChildren == expected.acceptsChildren, "\(catalog): \(type) children")
            #expect(declared.bindable == expected.bindable, "\(catalog): \(type) bindable props")
        }
    }

    @Test func formsComponentsMatchTheCatalog() {
        compare(.standard, with: GeneratedContract.swiftui, "swiftui")
    }

    @Test func screenComponentsMatchTheCatalog() {
        compare(.screen, with: GeneratedContract.screen, "swiftui-screen")
    }

    @Test func styleModifiersAndTokensMatchTheCatalog() {
        #expect(ElementStyle.keys == GeneratedContract.styleModifierOrder)
        #expect(GeneratedContract.styleModifiers["padding"] == SpacingToken.names)
        #expect(GeneratedContract.styleModifiers["background"] == ColorToken.names)
        #expect(GeneratedContract.styleModifiers["foreground"] == ColorToken.names)
        #expect(GeneratedContract.styleModifiers["cornerRadius"] == CornerRadiusToken.names)
        let padding = GeneratedContract.styleModifierFields["padding"] ?? [:]
        #expect(padding.keys.sorted() == ElementStyle.paddingEdges.sorted())
        #expect(padding.values.allSatisfy { $0 == SpacingToken.names })
        let frame = GeneratedContract.styleModifierFields["frame"] ?? [:]
        #expect(frame.keys.sorted() == ElementStyle.frameKeys.sorted())
        #expect(frame["alignment"] == AlignmentToken.names)
        #expect(frame["maxWidth"] == ["fill"])
        #expect(frame["maxHeight"] == ["fill"])

        #expect(SpacingToken.allCases.map(\.rawValue) == GeneratedContract.spacingTokens)
        #expect(CornerRadiusToken.allCases.map(\.rawValue) == GeneratedContract.cornerRadiusTokens)
        #expect(ColorToken.allCases.map(\.rawValue) == GeneratedContract.colorTokens)
        #expect(AlignmentToken.allCases.map(\.rawValue) == GeneratedContract.alignmentTokens)
    }

    /// Chart rows for the catalog examples' `$state` data.
    private static let state: JSONValue = [
        "sales": [["region": "North", "amount": 3], ["region": "South", "amount": 5]],
        "orders": [["date": "2025-03-05", "total": 3], ["date": "2025-03-06", "total": 4]],
        "signups": [["month": "Jan", "count": 3], ["month": "Feb", "count": 4]],
        "expenses": [["category": "Rent", "amount": 3], ["category": "Food", "amount": 4]],
        "order": ["progress": 0.5],
        "ui": ["shippingExpanded": true],
        "form": [:],
    ]

    /// Props a renderer may leave to the runtime: validation reads them from the element.
    private static let runtimeProps: Set<String> = ["checks", "enabled", "validateOn"]

    /// Declared props a renderer reads where the recording cannot see them, by component.
    private static let unrecordedReads: [String: Set<String>] = [
        // Bar colours are read per mark inside the Swift Charts content, evaluated later.
        "BarChart": ["color"],
    ]

    /// Known drift: the chart model shared by every chart reads these BarChart-only props for
    /// line, area and pie charts too, so such a spec gets them even though validation warns.
    private static let sharedChartReads: [String: Set<String>] = [
        "LineChart": ["horizontal", "labelKey", "maxCategories"],
        "AreaChart": ["horizontal", "labelKey", "maxCategories"],
        "PieChart": ["horizontal"],
    ]

    /// Every prop a shared renderer is declared to read in any registry (e.g. `Text.color`, which
    /// only the forms catalog lists).
    private func declaredProps(_ type: String) -> Set<String> {
        [ComponentRegistry.standard, .screen].reduce(into: []) { keys, registry in
            keys.formUnion(registry.contracts[type].map { Array($0.props.keys) } ?? [])
        }
    }

    /// Renders every screen component with a sample of every prop and records the keys it reads
    /// through `Props`: nothing outside its catalog definitions, and every declared prop.
    @Test("renderers read exactly their catalog props", arguments: GeneratedContract.screen.keys.sorted())
    func renderersReadTheirProps(_ type: String) throws {
        let json = try #require(GeneratedContract.screenSampleProps[type])
        let props = try JSONValue(jsonString: json)
        let contract = try #require(GeneratedContract.screen[type])
        let children: JSONValue = contract.acceptsChildren ? ["child"] : []
        let session = FormSession(spec: screenSpec(
            [
                "root": ["type": .string(type), "props": props, "children": children, "on": ["press": ["action": "noop"]]],
                "child": ["type": "Text", "props": ["content": "Child"]],
            ],
            state: Self.state
        ))
        let recorder = PropReadRecorder()
        // Run-loop passes stay inside the task-local scope; other tests' jobs run as their own
        // tasks, so they are not recorded.
        Props.$readRecorder.withValue(recorder) {
            ScreenHosting.mount(session, settle: 0.1)
        }
        var allowed = declaredProps(type)
            .union(ElementStyle.keys)
            .union(ElementStyle.frameKeys) // `frame` members are read through a nested Props
            .union(Self.runtimeProps)
            .union(Self.sharedChartReads[type] ?? [])
        // The child Text's reads are part of the recording.
        if contract.acceptsChildren { allowed.formUnion(declaredProps("Text")) }
        let unexpected = recorder.recorded.subtracting(allowed)
        #expect(unexpected.isEmpty, "\(type) reads props outside its catalog definition: \(unexpected.sorted())")

        // Bound props are read through the binding (the state store), not `Props`.
        let unread = Set(contract.props.keys)
            .subtracting(recorder.recorded)
            .subtracting(Self.runtimeProps)
            .subtracting(contract.bindable)
            .subtracting(Self.unrecordedReads[type] ?? [])
        #expect(unread.isEmpty, "\(type) never reads declared props: \(unread.sorted())")
    }
}
