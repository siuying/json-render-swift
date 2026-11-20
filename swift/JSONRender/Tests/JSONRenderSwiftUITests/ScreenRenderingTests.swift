import Foundation
import SwiftUI
import Testing
@testable import JSONRenderSwiftUI

/// The `swiftui-screen` catalog end to end: fixtures validate in JavaScript and render with
/// ``ComponentRegistry/screen``, streaming prefixes and malformed props render.
@Suite("Screen rendering")
@MainActor
struct ScreenRenderingTests {
    nonisolated static let files = Fixtures.files(in: "screens", withExtension: "json")

    @Test func fixturesExist() {
        #expect(Self.files.count >= 13)
    }

    @Test("screen fixtures render", arguments: files)
    func fixturesRender(_ path: String) throws {
        let spec = Spec(json: try Fixtures.json(path))
        for (key, element) in spec.elements {
            #expect(ComponentRegistry.screen.renderer(for: element.type) != nil, "\(key): \(element.type)")
            for child in element.children { #expect(spec.elements[child] != nil, "\(key) → \(child)") }
        }
        let session = FormSession(spec: spec)
        ScreenHosting.mount(session)
        session.validateAll()
        ScreenHosting.mount(session)
        let plan = session.renderPlan(limits: .standard)
        #expect(plan.truncations.isEmpty)
        // Destinations render only once pushed and a sheet's content only while presented.
        let planned = Self.plannedKeys(spec)
        if spec.elements.values.allSatisfy({ $0.repeat == nil }) {
            #expect(plan.elementCount == planned.count, "every element renders once")
        } else {
            // Repeated children render once per item: every element is planned at least once.
            #expect(Set(plan.instances.map(\.key)) == planned, "every element is planned")
        }
    }

    /// The keys reachable from the root without pushing a route or presenting a sheet.
    static func plannedKeys(_ spec: Spec) -> Set<String> {
        var seen: Set<String> = []
        var pending = [spec.root].compactMap { $0 }
        while let key = pending.popLast() {
            guard let element = spec.elements[key], seen.insert(key).inserted else { continue }
            if element.type == "Sheet", spec.state?.value(at: element.props["isPresented"]?["$bindState"]?.stringValue ?? "/") != true { continue }
            pending += element.children.filter { element.type != "NavigationStack" || spec.elements[$0]?.type != "NavigationDestination" }
        }
        return seen
    }

    @Test("screen fixtures validate with the bridge", arguments: files)
    func fixturesValidate(_ path: String) async throws {
        let bridge = try #require(BridgeTests.bridge)
        let validation = try await bridge.validateSpec(Spec(json: try Fixtures.json(path)), catalog: .screen)
        #expect(validation.valid, "\(validation.issues.map(\.message))")
    }

    @Test("every streaming prefix renders", arguments: Fixtures.files(in: "screens", withExtension: "jsonl"))
    func partialSpecsRender(_ path: String) async throws {
        let bridge = try #require(BridgeTests.bridge)
        let compiler = try await bridge.makeStreamCompiler()
        let session = FormSession()
        for line in try Fixtures.text(path).split(separator: "\n") {
            session.spec = try await compiler.push(line + "\n").spec
            ScreenHosting.mount(session)
        }
        let final = try await compiler.finish()
        let jsonPath = path.replacingOccurrences(of: ".jsonl", with: ".json")
        #expect(final == Spec(json: try Fixtures.json(jsonPath)))
    }

    @Test func bridgeScreenCatalogMatchesTheRegistry() async throws {
        let bridge = try #require(BridgeTests.bridge)
        let manifest = try await bridge.catalogManifest(catalog: .screen)
        #expect(Set(manifest.components) == Set(ComponentRegistry.screen.types))
        let prompt = try await bridge.systemPrompt(catalog: .screen)
        for type in ComponentRegistry.screen.types {
            #expect(prompt.contains("- \(type): "), "prompt lists \(type)")
        }
        #expect(!prompt.contains("The root element is always a Form"))
        // The forms catalog and registry are unchanged.
        #expect(Set(try await bridge.catalogManifest().components) == Set(ComponentRegistry.standard.types))
        #expect(!ComponentRegistry.standard.appliesStyleModifiers)
        #expect(ComponentRegistry.screen.appliesStyleModifiers)
    }

    @Test func malformedScreenPropsRender() {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "ScrollView", "props": ["axis": "diagonal", "spacing": "huge"],
                     "children": ["z", "grid", "row", "card", "img", "icon", "badge", "p1", "p2", "md", "dg", "sp", "label"]],
            "z": ["type": "ZStack", "props": ["alignment": 3, "padding": ["horizontal": 12, "top": "lg"], "frame": "fill"]],
            "grid": ["type": "Grid", "props": ["horizontalSpacing": -1e308, "verticalSpacing": "xl"], "children": ["row", "loose"]],
            "row": ["type": "GridRow", "props": ["alignment": "sideways"], "children": ["badge"]],
            "loose": ["type": "Text", "props": ["content": "spans", "frame": ["minWidth": 1e308, "maxWidth": -5, "minHeight": 500, "maxHeight": 10]]],
            "card": ["type": "Card", "props": ["background": "#ff0000", "cornerRadius": 99, "opacity": 7], "on": ["press": ["action": "nope"]]],
            "img": ["type": "Image", "props": ["name": "/etc/hosts", "systemName": "not.a.symbol", "contentMode": "stretch"]],
            "icon": ["type": "Icon", "props": ["name": nil]],
            "badge": ["type": "Badge", "props": ["label": ["nested": true], "tone": "chartreuse"]],
            "p1": ["type": "ProgressView", "props": ["value": 5, "total": 0]],
            "p2": ["type": "ProgressView", "props": ["value": "half", "style": "circular"]],
            "md": ["type": "Markdown", "props": ["content": "**unclosed [link](javascript:alert(1)", "style": "giant"]],
            "dg": ["type": "DisclosureGroup", "props": ["isExpanded": "yes"], "children": ["md"]],
            "sp": ["type": "Spacer", "props": ["minLength": -40]],
            "label": ["type": "Label", "props": ["title": nil, "systemImage": "../x"]],
        ]))
        ScreenHosting.mount(session)
    }

    @Test func hostComponentsGetStyleModifiersInTheScreenRegistry() {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "Swatch", "props": ["padding": "xl"]],
        ]))
        let plain = ComponentRegistry.screen.registering("Swatch") { _ in Color.red.frame(width: 10, height: 10) }
        #expect(ScreenHosting.fittingSize(session, registry: plain) == CGSize(width: 58, height: 58))
        var forms = ComponentRegistry.standard
        forms.register("Swatch") { _ in Color.red.frame(width: 10, height: 10) }
        #expect(ScreenHosting.fittingSize(session, registry: forms) == CGSize(width: 10, height: 10), "standard ignores modifiers")
    }
}
