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

    @Test func lifecycleEventsMatchTheCatalog() {
        #expect(ElementLifecycle.events == GeneratedContract.lifecycleEvents)
        #expect(ElementLifecycle.attachedTypes == GeneratedContract.lifecycleExceptions)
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
        #expect(frame["width"] == [] && frame["height"] == [])
        #expect(GeneratedContract.styleModifiers["border"] == ColorToken.names)
        let border = GeneratedContract.styleModifierFields["border"] ?? [:]
        #expect(border.keys.sorted() == ElementStyle.borderKeys.sorted())
        #expect(border["color"] == ColorToken.names)
        #expect(border["width"] == BorderWidthToken.names)
        #expect(GeneratedContract.styleModifiers["shadow"] == ShadowToken.names)
        let aspectRatio = GeneratedContract.styleModifierFields["aspectRatio"] ?? [:]
        #expect(aspectRatio.keys.sorted() == ElementStyle.aspectRatioKeys.sorted())
        #expect(aspectRatio["contentMode"] == ["fit", "fill"])
        let offset = GeneratedContract.styleModifierFields["offset"] ?? [:]
        #expect(offset.keys.sorted() == ElementStyle.offsetKeys.sorted())
        #expect(offset.values.allSatisfy { $0 == SpacingToken.names })
        #expect(BorderWidthToken.allCases.map(\.rawValue) == GeneratedContract.borderWidthTokens)
        #expect(ShadowToken.allCases.map(\.rawValue) == GeneratedContract.shadowTokens)
        #expect(GeneratedContract.frameSize == 0...Double(ElementStyle.maxDimension))
        #expect(GeneratedContract.borderWidth == 0...Double(ElementStyle.maxBorderWidth))
        #expect(GeneratedContract.aspectRatio == ElementStyle.aspectRatioRange)
        #expect(GeneratedContract.offset == -Double(ElementStyle.maxOffset)...Double(ElementStyle.maxOffset))

        #expect(SpacingToken.allCases.map(\.rawValue) == GeneratedContract.spacingTokens)
        #expect(CornerRadiusToken.allCases.map(\.rawValue) == GeneratedContract.cornerRadiusTokens)
        #expect(ColorToken.allCases.map(\.rawValue) == GeneratedContract.colorTokens)
        #expect(AlignmentToken.allCases.map(\.rawValue) == GeneratedContract.alignmentTokens)
        #expect(AnimationCurveToken.allCases.map(\.rawValue) == GeneratedContract.animationTokens)
        #expect(TransitionToken.allCases.map(\.rawValue) == GeneratedContract.transitionTokens)
        #expect(AnimationSpec.durationRange == GeneratedContract.animationDuration)
        #expect(GeneratedContract.styleModifiers["transition"] == TransitionToken.names)
        #expect(GeneratedContract.styleModifiers["animation"] == AnimationCurveToken.names)
        let animation = GeneratedContract.styleModifierFields["animation"] ?? [:]
        #expect(animation.keys.sorted() == ["curve", "duration"])
        #expect(animation["curve"] == AnimationCurveToken.names)
    }

    /// Chart rows for the catalog examples' `$state` data.
    static let state: JSONValue = [
        "sales": [["region": "North", "amount": 3], ["region": "South", "amount": 5]],
        "orders": [["date": "2025-03-05", "total": 3], ["date": "2025-03-06", "total": 4]],
        "signups": [["month": "Jan", "count": 3], ["month": "Feb", "count": 4]],
        "expenses": [["category": "Rent", "amount": 3], ["category": "Food", "amount": 4]],
        "order": ["progress": 0.5],
        "ui": ["shippingExpanded": true],
        "form": [:],
    ]

    #if DEBUG
    /// Props a renderer may leave to the runtime when its component declares them: validation
    /// reads them from the element.
    private static let runtimeProps: Set<String> = ["checks", "enabled", "validateOn"]

    /// Declared props a renderer reads where the recording cannot see them, by component.
    private static let unrecordedReads: [String: Set<String>] = [
        // Bar colours are read per mark inside the Swift Charts content, evaluated later.
        "BarChart": ["color"],
    ]

    /// Declared props of app-structure components that something other than their own renderer
    /// reads: the plan (a destination's `route`), the parent (a `TabView` reads its tabs' label
    /// props, a screen's toolbar its items' `placement`), or the `push` a link runs (its `params`
    /// and `stack`, resolved as action params when it runs).
    private static let structuralReads: [String: Set<String>] = [
        "NavigationDestination": ["route"],
        "Tab": ["title", "systemImage", "badge", "value"],
        "ToolbarItem": ["placement"],
        "NavigationLink": ["params", "stack"],
        // Read by the List row the group is attached to (``InteractionAttachments``).
        "SwipeActions": ["edge", "allowsFullSwipe"],
    ]

    /// Compatibility: the chart model every chart shares has always read these BarChart-only
    /// props for line, area and pie charts too (a LineChart spec with `maxCategories` gets an
    /// Other bucket, `horizontal` sizes its height). Kept so forms specs render as before, and
    /// pinned exactly: any other undeclared read, or dropping one of these, fails.
    static let chartCompatibilityReads: [String: Set<String>] = [
        "LineChart": ["horizontal", "labelKey", "maxCategories"],
        "AreaChart": ["horizontal", "labelKey", "maxCategories"],
        "PieChart": ["horizontal"],
    ]

    /// The catalogs whose components are rendered with recorded prop reads.
    static let registries: [(name: String, registry: ComponentRegistry, contract: [String: ComponentContract], samples: [String: String])] = [
        ("swiftui", .standard, GeneratedContract.swiftui, GeneratedContract.swiftuiSampleProps),
        ("swiftui-screen", .screen, GeneratedContract.screen, GeneratedContract.screenSampleProps),
    ]

    nonisolated static let readCases: [String] =
        GeneratedContract.swiftui.keys.sorted().map { "swiftui/\($0)" }
            + GeneratedContract.screen.keys.sorted().map { "swiftui-screen/\($0)" }

    /// Renders every component of each registry with a sample of every prop of its catalog and
    /// records the keys it reads through `Props`: nothing outside that registry's own contract
    /// (plus the style modifiers, which only the screen registry reads), and every declared prop.
    @Test("renderers read exactly their registry's catalog props", arguments: readCases)
    func renderersReadTheirProps(_ name: String) throws {
        let parts = name.split(separator: "/").map(String.init)
        let catalog = try #require(Self.registries.first { $0.name == parts[0] })
        let type = parts[1]
        guard case .object(var props) = try JSONValue(jsonString: try #require(catalog.samples[type])) else { return }
        let contract = try #require(catalog.contract[type])
        let declared = try #require(catalog.registry.contracts[type])
        let children: JSONValue = contract.acceptsChildren ? ["child"] : []
        let recorder = PropReadRecorder()
        let marker = JSONValue.string(recorder.token)
        props[PropReadRecorder.markerKey] = marker
        let session = FormSession(spec: screenSpec(
            [
                "root": ["type": .string(type), "props": .object(props), "children": children, "on": ["press": ["action": "noop"]]],
                // Not marked: only the component under test is recorded.
                "child": ["type": "Text", "props": ["content": "Child"]],
            ],
            state: Self.state
        ))
        // Run-loop passes stay inside the task-local scope. Views of other tests laid out in
        // those passes read props without this recorder's marker, so they are not recorded.
        Props.$readRecorder.withValue(recorder) {
            ScreenHosting.mount(session, registry: catalog.registry, settle: 0.1)
        }
        var allowed = Set(declared.props.keys)
        if catalog.registry.appliesStyleModifiers {
            // Only the top-level modifier keys: `frame` members are read through a nested
            // `Props` of the frame object, which is not recorded, so a top-level `minWidth`
            // or `alignment` read is still caught.
            allowed.formUnion(ElementStyle.keys)
        }
        let unexpected = recorder.recorded.subtracting(allowed)
        #expect(unexpected == Self.chartCompatibilityReads[type] ?? [],
                "\(name) reads props outside its catalog definition: \(unexpected.sorted())")
        if !catalog.registry.appliesStyleModifiers {
            #expect(recorder.recorded.isDisjoint(with: ElementStyle.keys), "\(name) reads screen style modifiers")
        }

        // Bound props are read through the binding (the state store), not `Props`; validation
        // props of the components that declare them are read by the runtime.
        let unread = Set(contract.props.keys)
            .subtracting(recorder.recorded)
            .subtracting(Self.runtimeProps.intersection(declared.props.keys))
            .subtracting(contract.bindable)
            .subtracting(Self.unrecordedReads[type] ?? [])
            .subtracting(catalog.name == "swiftui-screen" ? Self.structuralReads[type] ?? [] : [])
        #expect(unread.isEmpty, "\(name) never reads declared props: \(unread.sorted())")
    }
    #endif
}
