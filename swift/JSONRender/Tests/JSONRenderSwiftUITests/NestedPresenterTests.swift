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
        let session = FormSession(spec: Self.nestedSpec(styles), screenSemantics: true)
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


    // MARK: Presenters that went off screen

    /// A presenter whose view disappeared stays registered, not ready, until its view is released:
    /// a dismissed sheet's presenter neither shows new dialogs nor keeps one it showed, and the
    /// newest registration of a sheet's content is the one that presents.
    @Test func aDismissedSheetsPresenterNeitherShowsNorKeepsDialogs() async {
        let session = FormSession(spec: Self.nestedSpec(["sheet"]), screenSemantics: true)
        let root = PolicyRegistrationID.next(), stale = PolicyRegistrationID.next(), fresh = PolicyRegistrationID.next()
        session.registerDialogPresenter(DialogPresenter(id: root, root: root, sheet: nil, isReady: true))
        session.store.set(true, at: "/ui/s0")
        session.registerDialogPresenter(DialogPresenter(id: stale, root: root, sheet: Self.sheetPath(0), isReady: true))
        await DialogOrigin.$current.withValue(root) { await session.perform("showAlert", params: ["title": "Hi"]) }
        let alert = session.alert!.id
        #expect(session.presents(alert, origin: root, by: stale))

        // Dismissed while its view is still registered (its disappearance not seen yet).
        session.store.set(false, at: "/ui/s0")
        #expect(!session.presents(alert, origin: root, by: stale), "a dismissed sheet keeps no dialog")
        #expect(session.presents(alert, origin: root, by: root))
        session.alertDismissed(alert, by: root)

        // Presented again with new content before the old view is released: the new one presents.
        session.store.set(true, at: "/ui/s0")
        session.registerDialogPresenter(DialogPresenter(id: fresh, root: root, sheet: Self.sheetPath(0), isReady: true))
        #expect(session.dialogPresenter(origin: root) == fresh)
    }

    /// A presenter's view disappearing: a covered one (still presented) stays registered, not
    /// ready; a dismissed sheet's is withdrawn.
    @Test func aDisappearingPresenterIsCoveredOrGone() {
        let session = FormSession(spec: Self.nestedSpec(["sheet", "fullScreenCover"]), screenSemantics: true)
        let root = PolicyRegistrationID.next(), sheet = PolicyRegistrationID.next(), cover = PolicyRegistrationID.next()
        session.registerDialogPresenter(DialogPresenter(id: root, root: root, sheet: nil, isReady: true))
        session.store.update([("/ui/s0", true), ("/ui/s1", true)])
        session.registerDialogPresenter(DialogPresenter(id: sheet, root: root, sheet: Self.sheetPath(0), isReady: true))
        session.registerDialogPresenter(DialogPresenter(id: cover, root: root, sheet: Self.sheetPath(1), isReady: true))
        // The cover hides the sheet and the view under it.
        session.dialogPresenterDisappeared(sheet)
        session.dialogPresenterDisappeared(root)
        #expect(session.dialogPresenters.count == 3)
        #expect(session.dialogPresenter(origin: root) == cover)
        // The cover is dismissed: its presenter goes; the others appear again.
        session.store.set(false, at: "/ui/s1")
        session.dialogPresenterDisappeared(cover)
        #expect(session.dialogPresenters.map(\.id) == [root, sheet])
        session.registerDialogPresenter(DialogPresenter(id: sheet, root: root, sheet: Self.sheetPath(0), isReady: true))
        #expect(session.dialogPresenter(origin: root) == sheet)
    }

    /// The host's own requests (no origin) go to the last root that is on screen.
    @Test func hostRequestsGoToTheLastRootOnScreen() {
        let session = FormSession(spec: Self.nestedSpec(["sheet"]), screenSemantics: true)
        let shown = PolicyRegistrationID.next(), hidden = PolicyRegistrationID.next()
        session.registerDialogPresenter(DialogPresenter(id: shown, root: shown, sheet: nil, isReady: true))
        session.registerDialogPresenter(DialogPresenter(id: hidden, root: hidden, sheet: nil, isReady: true))
        #expect(session.dialogPresenter(origin: nil) == hidden)
        session.setDialogPresenter(hidden, ready: false)
        #expect(session.dialogPresenter(origin: nil) == shown)
        #expect(session.dialogPresenter(origin: hidden) == nil, "a dialog asked for from a view off screen waits for it")
    }

    /// A full-screen cover over a sheet can release the sheet's content (its presenter goes): the
    /// cover still presents, and the walk never falls back to the view under both (presenting
    /// there would take the sheet and the cover down).
    @Test func aCoverPresentsWhenTheSheetUnderItHasNoPresenter() async throws {
        let session = FormSession(spec: Self.nestedSpec(["sheet", "fullScreenCover"]), screenSemantics: true)
        let root = PolicyRegistrationID.next(), cover = PolicyRegistrationID.next()
        session.registerDialogPresenter(DialogPresenter(id: root, root: root, sheet: nil, isReady: true))
        session.store.update([("/ui/s0", true), ("/ui/s1", true)])
        session.registerDialogPresenter(DialogPresenter(id: cover, root: root, sheet: Self.sheetPath(1), isReady: true))
        #expect(session.dialogPresenter(origin: root) == nil, "the sheet is on its way")
        try await Task.sleep(for: FormSession.presentationGrace + .milliseconds(100))
        #expect(session.dialogPresenter(origin: root) == cover)
        session.setDialogPresenter(cover, ready: false)
        #expect(session.dialogPresenter(origin: root) == nil, "the cover is in a transition")
        // The cover dismissed and gone, the sheet's content not registered again: as for a sheet
        // that never shows, the view under it presents (its content registers once it shows).
        session.store.set(false, at: "/ui/s1")
        session.removeDialogPresenter(cover)
        #expect(session.dialogPresenter(origin: root) == root)
    }
}
