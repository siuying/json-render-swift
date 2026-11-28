import Foundation
import Testing
@testable import JSONRenderSwiftUI

/// Which place shows a session's alert or confirmation: the top presenter of the view the dialog
/// was asked for from, once it is ready; the first presenter to show a dialog keeps it, and only
/// it can answer it.
@Suite("Dialogs: the presenter")
@MainActor
struct DialogPresenterTests {
    static func spec() -> Spec {
        screenSpec([
            "root": ["type": "VStack", "children": ["ask", "sheet"]],
            "ask": ["type": "Button", "props": ["label": "Ask"], "on": ["press": [
                "action": "setState", "params": ["statePath": "/confirmed", "value": true], "confirm": ["title": "Sure?", "message": "Really"],
            ]]],
            "sheet": ["type": "Sheet", "props": ["isPresented": ["$bindState": "/ui/sheet"]], "children": ["inner", "nested"]],
            "inner": ["type": "Text", "props": ["content": "inner"]],
            "nested": ["type": "Sheet", "props": ["isPresented": ["$bindState": "/ui/nested"]], "children": ["deep"]],
            "deep": ["type": "Text", "props": ["content": "deep"]],
        ], state: ["ui": ["sheet": false, "nested": false], "confirmed": false])
    }

    static let sheet = InstancePath(keys: ["root", "sheet"])
    static let nested = InstancePath(keys: ["root", "sheet", "nested"])

    static func root(_ id: PolicyRegistrationID) -> DialogPresenter {
        DialogPresenter(id: id, root: id, sheet: nil, isReady: true)
    }

    /// Asks for a confirmation from `origin` (as a view's chain does) and returns its id.
    static func ask(_ session: FormSession, from origin: PolicyRegistrationID?) async -> (id: UUID, chain: Task<Void, Never>) {
        let chain = Task { await DialogOrigin.$current.withValue(origin) { await session.emit("press", from: "ask") } }
        _ = await eventually { session.confirmation != nil }
        return (session.confirmation!.id, chain)
    }

    /// A sheet that state presents is on its way: the dialog waits for it (it doesn't go to the
    /// view under it), and for its presentation to finish; then the sheet shows it.
    @Test func aDialogWaitsForASheetOnItsWayAndItsTransition() async {
        let session = FormSession(spec: Self.spec(), screenSemantics: true)
        let root = PolicyRegistrationID.next()
        session.registerDialogPresenter(Self.root(root))
        #expect(session.dialogPresenter(origin: root) == root)

        // Asked for before anything shows it; then (with no suspension in between, so well within
        // the grace period) the button's next action presents the sheet.
        let request = await Self.ask(session, from: root)
        session.store.set(true, at: "/ui/sheet")
        #expect(session.dialogPresenter(origin: root) == nil, "the sheet is on its way")
        #expect(!session.presents(request.id, origin: root, by: root))

        let sheet = PolicyRegistrationID.next()
        session.registerDialogPresenter(DialogPresenter(id: sheet, root: root, sheet: Self.sheet, isReady: false))
        #expect(session.dialogPresenter(origin: root) == nil, "its presentation is still running")
        session.setDialogPresenter(sheet, ready: true)
        #expect(session.dialogPresenter(origin: root) == sheet)
        #expect(!session.presents(request.id, origin: root, by: root))
        #expect(session.presents(request.id, origin: root, by: sheet))

        // The root's late dismissal callback can't answer it; the sheet's answer does.
        session.answerConfirmation(request.id, false, by: root)
        #expect(session.confirmation?.id == request.id)
        session.answerConfirmation(request.id, true, by: sheet)
        await request.chain.value
        #expect(session.store.peek(at: "/confirmed") == true)
    }

    /// Nested sheets: the dialog goes to the top one.
    @Test func theTopSheetPresents() {
        let session = FormSession(spec: Self.spec(), screenSemantics: true)
        let root = PolicyRegistrationID.next(), sheet = PolicyRegistrationID.next(), nested = PolicyRegistrationID.next()
        session.store.update([("/ui/sheet", true), ("/ui/nested", true)])
        session.registerDialogPresenter(Self.root(root))
        session.registerDialogPresenter(DialogPresenter(id: sheet, root: root, sheet: Self.sheet, isReady: true))
        #expect(session.dialogPresenter(origin: root) == nil, "the nested sheet is on its way")
        session.registerDialogPresenter(DialogPresenter(id: nested, root: root, sheet: Self.nested, isReady: true))
        #expect(session.dialogPresenter(origin: root) == nested)
        session.store.set(false, at: "/ui/nested")
        session.removeDialogPresenter(nested)
        #expect(session.dialogPresenter(origin: root) == sheet)
    }

    /// A sheet that state presents but that never shows (its content never registers) holds the
    /// dialog back only for its grace period.
    @Test func aSheetThatNeverShowsHoldsDialogsBackBriefly() async throws {
        let session = FormSession(spec: Self.spec(), screenSemantics: true)
        let root = PolicyRegistrationID.next()
        session.registerDialogPresenter(Self.root(root))
        session.store.set(true, at: "/ui/sheet")
        #expect(session.dialogPresenter(origin: root) == nil)
        try await Task.sleep(for: FormSession.presentationGrace + .milliseconds(100))
        #expect(session.dialogPresenter(origin: root) == root)
    }

    /// Two views of one session: a dialog goes to the view it was asked for from, each view's own
    /// sheet included; without an origin, to the last view.
    @Test func aDialogGoesToTheViewItWasAskedFrom() async {
        let session = FormSession(spec: Self.spec(), screenSemantics: true)
        let first = PolicyRegistrationID.next(), second = PolicyRegistrationID.next()
        session.registerDialogPresenter(Self.root(first))
        session.registerDialogPresenter(Self.root(second))
        #expect(session.dialogPresenter(origin: first) == first)
        #expect(session.dialogPresenter(origin: second) == second)
        #expect(session.dialogPresenter(origin: nil) == second)

        let request = await Self.ask(session, from: first)
        #expect(session.dialogOrigin(of: request.id) == first)
        #expect(session.presents(request.id, origin: first, by: first))
        #expect(!session.presents(request.id, origin: first, by: second))

        // Each window presents the sheet; the first window's sheet shows the first window's dialogs.
        session.resolveConfirmation(false)
        await request.chain.value
        session.store.set(true, at: "/ui/sheet")
        let firstSheet = PolicyRegistrationID.next(), secondSheet = PolicyRegistrationID.next()
        session.registerDialogPresenter(DialogPresenter(id: secondSheet, root: second, sheet: Self.sheet, isReady: true))
        session.registerDialogPresenter(DialogPresenter(id: firstSheet, root: first, sheet: Self.sheet, isReady: true))
        #expect(session.dialogPresenter(origin: first) == firstSheet)
        #expect(session.dialogPresenter(origin: second) == secondSheet)
    }

    /// The presenter that showed a dialog keeps it while it is registered; once it is gone the
    /// dialog goes to the presenter on top now.
    @Test func aShownDialogStaysWhereItIs() async {
        let session = FormSession(spec: Self.spec(), screenSemantics: true)
        let root = PolicyRegistrationID.next()
        session.registerDialogPresenter(Self.root(root))
        let request = await Self.ask(session, from: root)
        #expect(session.presents(request.id, origin: root, by: root))
        session.store.set(true, at: "/ui/sheet")
        let sheet = PolicyRegistrationID.next()
        session.registerDialogPresenter(DialogPresenter(id: sheet, root: root, sheet: Self.sheet, isReady: true))
        #expect(session.presents(request.id, origin: root, by: root), "still shown by the root")
        #expect(!session.presents(request.id, origin: root, by: sheet))
        // A stale answer for another request changes nothing.
        session.answerConfirmation(UUID(), true, by: root)
        #expect(session.confirmation?.id == request.id)
        session.answerConfirmation(request.id, true, by: root)
        await request.chain.value
        #expect(session.store.peek(at: "/confirmed") == true)
        #expect(session.dialogBindings.isEmpty && session.dialogOrigins.isEmpty, "nothing is kept for answered dialogs")
    }

    /// An alert follows the same rule, and only its presenter's dismissal clears it.
    @Test func alertsFollowTheSameRule() async {
        let session = FormSession(spec: Self.spec(), screenSemantics: true)
        let root = PolicyRegistrationID.next(), other = PolicyRegistrationID.next()
        session.registerDialogPresenter(Self.root(root))
        session.registerDialogPresenter(Self.root(other))
        await DialogOrigin.$current.withValue(root) { await session.perform("showAlert", params: ["title": "Hi"]) }
        let id = session.alert?.id ?? UUID()
        #expect(session.alert != nil)
        #expect(session.presents(id, origin: session.dialogOrigin(of: id), by: root))
        session.alertDismissed(id, by: other)
        #expect(session.alert?.id == id)
        session.alertDismissed(id, by: root)
        #expect(session.alert == nil)
    }
}
