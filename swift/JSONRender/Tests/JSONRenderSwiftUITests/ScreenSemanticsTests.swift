import Foundation
import SwiftUI
import Testing
@testable import JSONRenderSwiftUI

/// Screen semantics (``FormSession/hasScreenSemantics``): without them (plain forms) the
/// navigation names are ordinary host actions and `submit` validates every visible field, as at
/// `fdc07f2`.
@Suite("Screen semantics")
@MainActor
struct ScreenSemanticsTests {
    // MARK: A legacy `scope` param of a plain form's submit

    static func plainScopeSpec() -> Spec {
        Spec(json: [
            "root": "screen",
            "elements": [
                "screen": ["type": "VStack", "children": ["outside", "form"]],
                "outside": ["type": "TextField", "props": ["label": "Outside", "value": ["$bindState": "/form/outside"], "checks": [["type": "required", "message": "Outside required"]]]],
                "form": ["type": "Form", "props": ["title": "Inner"], "children": ["inside", "submit"]],
                "inside": ["type": "TextField", "props": ["label": "Inside", "value": ["$bindState": "/form/inside"], "checks": [["type": "required", "message": "Inside required"]]]],
                "submit": ["type": "Button", "props": ["label": "Submit"], "on": ["press": ["action": "submit", "params": ["data": ["$state": "/form"], "scope": "form"]]]],
            ],
            "state": ["form": ["outside": "", "inside": "in"]],
        ])
    }

    /// A plain form's `submit` with a `scope` param (an ordinary param to a forms host) validates
    /// every visible field, and the handler gets the param unchanged.
    @Test func aPlainFormSubmitIgnoresScopeAndValidatesEveryField() async {
        let session = FormSession(spec: Self.plainScopeSpec())
        var received: [[String: JSONValue]] = []
        session.actions.register("submit") { params, _ in received.append(params) }
        await session.emit("press", from: "submit")
        #expect(received.isEmpty, "the empty required field beside the Form blocks the submit")
        #expect(session.validation.field("/form/outside").errors == ["Outside required"])
        session.store.set("out", at: "/form/outside")
        await session.emit("press", from: "submit")
        #expect(received == [["data": ["outside": "out", "inside": "in"], "scope": "form"]])
    }

    // MARK: Plain-form host actions named like navigation built-ins

    /// A forms host's actions named `push`, `pop`, `popToRoot`, `selectTab`, `present` and
    /// `dismiss` get the caller's params exactly, a spec's `$target` included.
    @Test func plainFormHostActionsNamedLikeNavigationGetTheirParamsUnchanged() async {
        let names = ["push", "pop", "popToRoot", "selectTab", "present", "dismiss"]
        var bindings: [JSONValue] = []
        for name in names {
            bindings.append(["action": .string(name), "params": ["route": "detail", "stack": "main", "$target": "spec", "n": 1]])
        }
        let session = FormSession(spec: Spec(json: [
            "root": "form",
            "elements": [
                "form": ["type": "Form", "children": ["go"]],
                "go": ["type": "Button", "props": ["label": "Go"], "on": ["press": .array(bindings)]],
            ],
        ]))
        var received: [String] = []
        for name in names {
            session.actions.register(name) { params, _ in received.append("\(name) \(PlainFormProbes.canon(.object(params)))") }
        }
        await session.emit("press", from: "go")
        #expect(received == names.map { #"\#($0) {$target:"spec",n:1,route:"detail",stack:"main"}"# })
    }

    // MARK: Plain-form elements named like navigation components

    final class Gate { var continuations: [CheckedContinuation<Void, Never>] = [] }

    /// In a plain form a custom `Tab` is no screen boundary: a watcher whose item renders through
    /// two placements, one of them inside the `Tab`, acts for that item through both. A stream
    /// removing the first placement while its chain is suspended leaves the one in the `Tab`, so
    /// the chain's follow-up still runs, for that item.
    @Test func aCustomTabIsNoBoundaryForAWatchersPlacements() async {
        func spec(withFirst: Bool) -> Spec {
            Spec(json: [
                "root": "root",
                "elements": [
                    "root": ["type": "VStack", "children": withFirst ? ["first", "tab"] : ["tab"]],
                    "first": ["type": "VStack", "repeat": ["statePath": "/rows", "key": "id"], "children": ["watcher"]],
                    "tab": ["type": "Tab", "children": ["second"]],
                    "second": ["type": "VStack", "repeat": ["statePath": "/rows", "key": "id"], "children": ["watcher"]],
                    "watcher": ["type": "Text", "watch": ["/trigger": [
                        ["action": "wait"],
                        ["action": "setState", "params": ["statePath": ["$item": "seen"], "value": true]],
                    ]]],
                ],
                "state": ["rows": [["id": "r"]]],
            ])
        }
        let gate = Gate()
        let session = FormSession(spec: spec(withFirst: true))
        #expect(!session.hasScreenSemantics)
        session.actions.register("wait") { _, _ in await withCheckedContinuation { gate.continuations.append($0) } }
        session.store.set(true, at: "/trigger")
        #expect(await eventually { gate.continuations.count == 1 })
        session.spec = spec(withFirst: false)
        for continuation in gate.continuations { continuation.resume() }
        gate.continuations = []
        #expect(await eventually { session.store.peek(at: "/rows/0/seen") == true }, "the placement in the Tab still renders the item")
    }


    // MARK: Gaining screen semantics

    static func stackSpec() -> Spec {
        screenSpec([
            "stack": ["type": "NavigationStack", "props": ["path": ["$bindState": "/nav/path"]], "children": ["home", "detail"]],
            "home": ["type": "Button", "props": ["label": "Open"], "on": ["press": ["action": "push", "params": ["route": "detail", "id": "d"]]]],
            "detail": ["type": "NavigationDestination", "props": ["route": "detail"], "children": ["title"]],
            "title": ["type": "Text", "props": ["content": "Detail"]],
        ], root: "stack", state: ["nav": ["path": []]])
    }

    /// A session rendered with the forms registry keeps plain-form semantics: `push` is a host
    /// action (unhandled, ignored). Rendered with the screen registry it gains screen semantics
    /// for good, and `push` navigates.
    @Test func theScreenRegistryGivesASessionScreenSemantics() async {
        let session = FormSession(spec: Self.stackSpec())
        #expect(!session.hasScreenSemantics)
        ScreenHosting.mount(session, registry: .standard)
        #expect(!session.hasScreenSemantics)
        await session.emit("press", from: "home")
        #expect(session.store.peek(at: "/nav/path") == [], "an unhandled host action")

        ScreenHosting.mount(session, registry: .screen)
        #expect(session.hasScreenSemantics)
        await session.emit("press", from: "home")
        #expect(session.store.peek(at: "/nav/path")?.arrayValue?.count == 1, "the navigation built-in")

        ScreenHosting.mount(session, registry: .standard)
        #expect(session.hasScreenSemantics, "never lost")
    }

    /// A host registry decides with its own flag; a session can have screen semantics from the start.
    @Test func aRegistryOrTheInitializerDecides() async {
        var custom = ComponentRegistry.standard
        #expect(!custom.hasScreenSemantics && ComponentRegistry.screen.hasScreenSemantics && !ComponentRegistry().hasScreenSemantics)
        custom.hasScreenSemantics = true
        let viaRegistry = FormSession(spec: Self.stackSpec())
        ScreenHosting.mount(viaRegistry, registry: custom)
        #expect(viaRegistry.hasScreenSemantics)

        let upfront = FormSession(spec: Self.stackSpec(), screenSemantics: true)
        await upfront.emit("press", from: "home")
        #expect(upfront.store.peek(at: "/nav/path")?.arrayValue?.count == 1)
    }

    // MARK: Gaining screen semantics while mounted

    /// The probe views on screen, and whether each is laid out inside a `Box` (inline).
    final class Placements {
        private var views: [UUID: Bool] = [:]
        var inline: Int { views.values.filter { $0 }.count }
        func appeared(_ view: UUID, inline: Bool) { views[view] = inline }
        func disappeared(_ view: UUID) { views[view] = nil }
    }

    private struct PlacementProbe: View {
        let placements: Placements
        @Environment(\.placementProbeIsInline) private var isInline
        @State private var view = UUID()

        var body: some View {
            Text("tool")
                .onAppear { placements.appeared(view, inline: isInline) }
                .onDisappear { placements.disappeared(view) }
        }
    }

    /// A forms host renders a custom `ToolbarItem` in place. Once another view renders the same
    /// session with a registry that has screen semantics (giving the session them), the first host
    /// re-renders too: the `ToolbarItem` is attached to the toolbar there as well, no longer laid
    /// out inline. The second registry has the same components as the first, so its child policy
    /// re-plans nothing: only the promotion itself can re-render the first host.
    @Test func gainingScreenSemanticsReRendersEveryMountedHost() async {
        let placements = Placements()
        let forms = ComponentRegistry.standard
            .registering("Box") { context in
                VStack { context.children }.environment(\.placementProbeIsInline, true)
            }
            .registering("ToolbarItem", acceptsChildren: false) { _ in PlacementProbe(placements: placements) }
        let session = FormSession(spec: screenSpec([
            "root": ["type": "Box", "children": ["label", "tool"]],
            "label": ["type": "Text", "props": ["content": "Label"]],
            "tool": ["type": "ToolbarItem"],
        ]))
        let first = ScreenHosting.Host(NavigationStack { JSONRenderView(session: session).jsonRenderRegistry(forms) })
        defer { first.close() }
        #expect(await eventually { first.layout(); return placements.inline == 1 }, "laid out inline in a plain form")
        #expect(!session.hasScreenSemantics)

        var screen = forms
        screen.hasScreenSemantics = true
        let second = ScreenHosting.Host(NavigationStack { JSONRenderView(session: session).jsonRenderRegistry(screen) })
        defer { second.close() }
        #expect(session.hasScreenSemantics)
        #expect(await eventually { first.layout(); return placements.inline == 0 }, "attached in the first host too")
    }
}

private struct PlacementProbeInlineKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// Set inside a test `Box`'s layout (``ScreenSemanticsTests/PlacementProbe``).
    fileprivate var placementProbeIsInline: Bool {
        get { self[PlacementProbeInlineKey.self] }
        set { self[PlacementProbeInlineKey.self] = newValue }
    }
}
