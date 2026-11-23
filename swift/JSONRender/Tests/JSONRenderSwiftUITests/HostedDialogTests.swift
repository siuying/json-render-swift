import Foundation
import SwiftUI
import Testing
@testable import JSONRenderSwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Which place presents a dialog: the sheet opening over the view that asked (macOS here; the
/// iPhone case is a UI test of the demo app), and the window whose button asked.
#if os(macOS)
extension HostedNavigationTests {
    // MARK: 3. A confirmation asked for while a sheet opens

    /// One button presents a sheet, then asks to confirm a write: the confirmation is shown by the
    /// sheet once it is up (not by the view under it, which would close the sheet), and confirming
    /// runs the write with the sheet still open.
    @Test func aConfirmationAskedForAsASheetOpensIsShownByTheSheet() async throws {
        let probes = Probes()
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["rootProbe", "go", "sheet"]],
            "rootProbe": Self.probe("root"),
            "go": ["type": "Button", "props": ["label": "Go"], "on": ["press": [
                ["action": "present", "params": ["sheet": "sheet"]],
                ["action": "setState", "params": ["statePath": "/confirmed", "value": true], "confirm": ["title": "Sure?", "message": "Really"]],
            ]]],
            "sheet": ["type": "Sheet", "props": ["isPresented": ["$bindState": "/ui/sheet"], "title": "Edit"], "children": ["sheetProbe"]],
            "sheetProbe": Self.probe("sheet"),
        ], state: ["ui": ["sheet": false], "confirmed": false]))
        let host = NavigationHost(JSONRenderView(session: session).jsonRenderRegistry(Self.registry(probes)))
        defer { host.close() }
        #expect(await host.until { probes.shown.contains("root") })
        try await host.press(buttonLabeled: "Go")
        #expect(await host.until { probes.shown.contains("sheet") })
        #expect(await host.until { host.window.attachedSheet?.attachedSheet != nil }, "the alert hangs off the sheet")
        #expect(session.confirmation != nil, "the confirmation is still pending")
        try await host.pressAlertButton("Confirm", in: try #require(host.window.attachedSheet))
        #expect(await host.until { session.store.peek(at: "/confirmed") == true }, "confirming runs the write")
        #expect(session.store.peek(at: "/ui/sheet") == true, "the sheet stays open")
        #expect(probes.shown.contains("sheet"))
    }

    // MARK: 8. Two windows on one session

    /// Two windows show one session; a button pressed in the first asks for a confirmation: the
    /// first window shows it, though the second registered last.
    @Test func aConfirmationIsShownInTheWindowThatAskedForIt() async throws {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["ask"]],
            "ask": ["type": "Button", "props": ["label": "Ask"], "on": ["press": [
                "action": "setState", "params": ["statePath": "/confirmed", "value": true], "confirm": ["title": "Sure?", "message": "Really"],
            ]]],
        ], state: ["confirmed": false]))
        let first = NavigationHost(JSONRenderView(session: session).jsonRenderRegistry(.screen))
        defer { first.close() }
        #expect(await first.until { session.dialogPresenters.count == 1 })
        let second = NavigationHost(JSONRenderView(session: session).jsonRenderRegistry(.screen))
        defer { second.close() }
        #expect(await second.until { session.dialogPresenters.count == 2 })

        try await first.press(buttonLabeled: "Ask")
        #expect(await first.until { first.window.attachedSheet != nil }, "the first window shows the confirmation")
        #expect(second.window.attachedSheet == nil, "the second doesn't")
        try await first.pressAlertButton("Confirm", in: first.window)
        #expect(await first.until { session.store.peek(at: "/confirmed") == true })
    }
}

extension NavigationHost {
    /// Presses the button titled `title` of the alert attached to `window`.
    func pressAlertButton(_ title: String, in window: NSWindow) async throws {
        var button: NSButton?
        for _ in 0..<250 {
            if let sheet = window.attachedSheet {
                var pending: [NSView] = sheet.contentView.map { [$0] } ?? []
                while let view = pending.popLast() {
                    if let candidate = view as? NSButton, candidate.title == title { button = candidate; break }
                    pending += view.subviews
                }
            }
            if button != nil { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        try #require(button).performClick(nil)
    }
}
#endif
