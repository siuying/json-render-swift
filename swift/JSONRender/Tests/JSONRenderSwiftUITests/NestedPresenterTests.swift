import Foundation
import Testing
@testable import JSONRenderSwiftUI

/// Dialogs over nested presentations: whatever the presentations under it do, the topmost
/// presenter shows the session's dialogs once it is ready.
@Suite("Dialogs: nested presentations")
@MainActor
struct NestedPresenterTests {
    nonisolated static let styles = ["sheet", "fullScreenCover", "popover"]

    /// A root with `styles.count` sheets nested one in the other, each with the given style.
    static func nestedSpec(_ styles: [String]) -> Spec {
        var elements: [String: JSONValue] = [
            "root": ["type": "VStack", "children": ["s0"]],
        ]
        var state: [String: JSONValue] = [:]
        for (level, style) in styles.enumerated() {
            let children: [JSONValue] = level + 1 < styles.count ? [.string("t\(level)"), .string("s\(level + 1)")] : [.string("t\(level)")]
            elements["s\(level)"] = ["type": "Sheet", "props": ["isPresented": ["$bindState": .string("/ui/s\(level)")], "style": .string(style)], "children": .array(children)]
            elements["t\(level)"] = ["type": "Text", "props": ["content": .string("level \(level)")]]
            state["s\(level)"] = false
        }
        return screenSpec(elements, state: ["ui": .object(state)])
    }

    static func sheetPath(_ level: Int) -> InstancePath {
        InstancePath(keys: ["root"] + (0...level).map { "s\($0)" })
    }

    nonisolated static var nestedCases: [[String]] {
        styles.flatMap { a in styles.map { b in [a, b] } } + styles.flatMap { a in styles.flatMap { b in styles.map { c in [a, b, c] } } }
    }

    /// Whatever the presentations under it do (a full-screen cover takes the sheet under it off
    /// screen, so it stops being ready), the topmost presenter shows the dialog once it is ready.
    @Test(arguments: nestedCases)
    func theTopmostPresenterShowsDialogsOverAnyPresentations(_ styles: [String]) async {
        let session = FormSession(spec: Self.nestedSpec(styles))
        let root = PolicyRegistrationID.next()
        session.registerDialogPresenter(DialogPresenter(id: root, root: root, sheet: nil, isReady: true))
        session.store.update(styles.indices.map { ("/ui/s\($0)", JSONValue.bool(true)) })
        var presenters: [PolicyRegistrationID] = []
        for level in styles.indices {
            let id = PolicyRegistrationID.next()
            presenters.append(id)
            session.registerDialogPresenter(DialogPresenter(id: id, root: root, sheet: Self.sheetPath(level), isReady: false))
        }
        #expect(session.dialogPresenter(origin: root) == nil, "the top presentation is still running")
        // Every presenter under the top: ready or not, as the styles above it leave it.
        for pattern in 0..<(1 << (styles.count)) {
            for level in styles.indices {
                session.setDialogPresenter(presenters[level], ready: pattern & (1 << level) != 0)
            }
            session.setDialogPresenter(root, ready: pattern & 1 == 0)
            let topReady = pattern & (1 << (styles.count - 1)) != 0
            #expect(session.dialogPresenter(origin: root) == (topReady ? presenters.last : nil), "\(styles) pattern \(pattern)")
        }
        // The top one dismissed: the one under it shows dialogs once it is ready again.
        session.store.set(false, at: "/ui/s\(styles.count - 1)")
        session.removeDialogPresenter(presenters.last!)
        session.setDialogPresenter(presenters[styles.count - 2], ready: false)
        #expect(session.dialogPresenter(origin: root) == nil)
        session.setDialogPresenter(presenters[styles.count - 2], ready: true)
        #expect(session.dialogPresenter(origin: root) == presenters[styles.count - 2])
    }

}
