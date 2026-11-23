import Foundation
import Observation
import SwiftUI
import Testing
@testable import JSONRenderSwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// A mounted ``JSONRenderView`` given another session (SwiftUI keeps the view's identity) presents
/// the new session's dialogs and withdraws everything it registered with the old one.
@MainActor
extension HostedNavigationTests {
    @Observable
    final class SessionBox {
        var session: FormSession
        init(_ session: FormSession) { self.session = session }
    }

    struct SwappingView: View {
        let box: SessionBox
        let registry: ComponentRegistry
        var body: some View {
            JSONRenderView(session: box.session).jsonRenderRegistry(registry)
        }
    }

    static func dialogSpec() -> Spec {
        Spec(json: [
            "root": "form",
            "elements": [
                "form": ["type": "VStack", "children": ["ask"]],
                "ask": ["type": "Button", "props": ["label": "Ask"], "on": ["press": [
                    "action": "setState", "params": ["statePath": "/confirmed", "value": true], "confirm": ["title": "Sure?", "message": "Really"],
                ]]],
            ],
            "state": ["confirmed": false],
        ])
    }

    /// Whether the host shows an alert (any dialog) now.
    static func showsDialog(_ host: NavigationHost) -> Bool {
        #if canImport(UIKit)
        host.rootController.presentedViewController is UIAlertController
        #else
        host.window.attachedSheet != nil
        #endif
    }

    @Test(arguments: [false, true])
    func aViewGivenAnotherSessionPresentsItsDialogs(screen: Bool) async throws {
        let registry: ComponentRegistry = screen ? .screen : .standard
        let first = FormSession(spec: Self.dialogSpec())
        let second = FormSession(spec: Self.dialogSpec())
        let box = SessionBox(first)
        let host = NavigationHost(SwappingView(box: box, registry: registry))
        defer { host.close() }
        #expect(await host.until { first.dialogPresenters.count == 1 })

        box.session = second
        #expect(await host.until { second.dialogPresenters.count == 1 }, "the view presents the new session's dialogs")
        #expect(first.dialogPresenters.isEmpty, "and no longer the old one's")
        #expect(first.committedPolicies.isEmpty, "its child policy went with it")

        // An alert.
        await second.perform("showAlert", params: ["title": "Hi"])
        let alert = try #require(second.alert)
        #expect(await host.until { second.dialogPresenters.first.map { second.presents(alert.id, origin: second.dialogOrigin(of: alert.id), by: $0.id) } ?? false })
        #expect(await host.until { Self.showsDialog(host) }, "the alert is on screen")
        second.alert = nil

        // A confirmation.
        #if os(macOS)
        #expect(await host.until { !Self.showsDialog(host) })
        #endif
        let chain = Task { await second.emit("press", from: "ask") }
        #expect(await host.until { second.confirmation != nil })
        let confirmation = try #require(second.confirmation)
        #expect(await host.until { second.dialogPresenters.first.map { second.presents(confirmation.id, origin: second.dialogOrigin(of: confirmation.id), by: $0.id) } ?? false })
        #if os(macOS)
        // (In the iOS test host a presented controller never finishes its transition, so the
        // dismissed alert stays the presented controller; there the presenter is checked above.)
        #expect(await host.until { Self.showsDialog(host) }, "the confirmation is on screen")
        #endif
        second.resolveConfirmation(true)
        await chain.value
        #expect(second.store.peek(at: "/confirmed") == true)

        // Back to the first session.
        box.session = first
        #expect(await host.until { first.dialogPresenters.count == 1 && second.dialogPresenters.isEmpty })
    }
}

/// Per-view state that refers to a session forgets it when the view is given another one.
@Suite("Session swap")
@MainActor
struct SessionSwapTests {
    /// A `List`'s tapped-row memory holds a lifetime of the session it was tapped in; for another
    /// session (the view kept its state across a swap) it names no row.
    @Test func aListForgetsTheRowTappedInThePreviousSession() {
        let spec = screenSpec([
            "root": ["type": "List", "props": ["selection": ["$bindState": "/selected"]], "children": ["a", "b"]],
            "a": ["type": "Text", "props": ["content": "A"]],
            "b": ["type": "Text", "props": ["content": "B"]],
        ], state: ["selected": "a"])
        let first = FormSession(spec: spec), second = FormSession(spec: spec)
        let memory = ListSelectionMemory()
        memory.tapped = first.lifetime(at: InstancePath(keys: ["root", "b"]))
        #expect(memory.tappedPath(in: first) == InstancePath(keys: ["root", "b"]))
        #expect(memory.tappedPath(in: second) == nil)
    }
}
