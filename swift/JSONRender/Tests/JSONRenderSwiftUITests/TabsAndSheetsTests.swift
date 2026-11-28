import Foundation
import Testing
@testable import JSONRenderSwiftUI

/// Tabs are retained (every tab stays planned whatever is selected); a sheet's content is planned
/// only while it is presented, so dismissing it evicts what it held.
@Suite("Navigation: tabs and sheets")
@MainActor
struct TabsAndSheetsTests {
    static func spec(selection: JSONValue = "one", sheet: JSONValue = false) -> Spec {
        screenSpec([
            "tabs": ["type": "TabView", "props": ["selection": ["$bindState": "/nav/tab"]], "children": ["one", "two"]],
            "one": ["type": "Tab", "props": ["title": "One", "value": "one"], "children": ["oneDraft", "oneWatcher", "edit", "sheet"]],
            "oneDraft": ["type": "TextField", "props": ["label": "Draft"]],
            "oneWatcher": ["type": "Text", "props": ["content": "w"], "watch": ["/ping": ["action": "pong"]]],
            "edit": ["type": "Button", "props": ["label": "Edit"], "on": ["press": ["action": "present", "params": ["sheet": "sheet"]]]],
            "sheet": ["type": "Sheet", "props": ["isPresented": ["$bindState": "/ui/sheet"], "title": "Edit"], "children": ["sheetDraft", "sheetName", "save", "close"]],
            "sheetDraft": ["type": "TextField", "props": ["label": "Sheet draft"]],
            "sheetName": ["type": "TextField", "props": ["label": "Name", "value": ["$bindState": "/form/name"], "checks": [["type": "required", "message": "Required"]]]],
            "save": ["type": "Button", "props": ["label": "Save"], "on": ["press": ["action": "submit", "params": ["data": ["$state": "/form"]]]]],
            "close": ["type": "Button", "props": ["label": "Close"], "on": ["press": ["action": "dismiss"]]],
            "two": ["type": "Tab", "props": ["title": "Two", "value": "two"], "children": ["twoName", "twoSubmit"]],
            "twoName": ["type": "TextField", "props": ["label": "Other", "value": ["$bindState": "/form/other"], "checks": [["type": "required", "message": "Required"]]]],
            "twoSubmit": ["type": "Button", "props": ["label": "Send"], "on": ["press": ["action": "submit", "params": ["data": ["$state": "/form"]]]]],
        ], root: "tabs", state: ["nav": ["tab": selection], "ui": ["sheet": sheet], "form": ["name": "", "other": ""], "ping": 0])
    }

    static func path(_ keys: String...) -> InstancePath { InstancePath(keys: ["tabs"] + keys) }

    /// The validation record of the sheet's name field: a field inside a sheet has its own record,
    /// for its instance's lifetime (``FormField``).
    static func sheetName(_ session: FormSession) -> FieldValidation? {
        session.visibleFields.first { $0.key == "sheetName" }.map(session.validation.field(for:))
    }

    // MARK: Tabs

    /// Switching tabs ends nothing: the other tab's draft, errors and watchers stay.
    @Test func aTabSwitchKeepsEverything() async {
        let session = FormSession(spec: Self.spec(), screenSemantics: true)
        let draft = session.lifetime(at: Self.path("one", "oneDraft"))
        draft.set("kept", for: "value")
        let field = session.visibleFields.first { $0.key == "twoName" }!
        session.validate(field)
        let planBefore = session.renderPlan.elementCount
        await session.perform("selectTab", params: ["tab": "two"])
        #expect(session.store.peek(at: "/nav/tab") == "two")
        #expect(draft.isLive && draft.value("value") == "kept")
        #expect(session.validation.field("/form/other").errors == ["Required"])
        #expect(session.renderPlan.elementCount == planBefore, "tab membership is the plan's, not the view's")
        var pongs = 0
        session.actions.register("pong") { _, _ in pongs += 1 }
        session.store.set(1, at: "/ping")
        #expect(await eventually { pongs == 1 }, "a watcher in a tab that is not shown still runs")
    }

    @Test func selectTabRefusesAnUnknownTab() async {
        let session = FormSession(spec: Self.spec(), screenSemantics: true)
        await session.perform("selectTab", params: ["tab": "three"])
        #expect(session.store.peek(at: "/nav/tab") == "one")
    }

    /// A tab view whose selection binds nothing keeps the selection in its instance.
    @Test func anUnboundSelectionIsKeptByTheTabView() async {
        var json = Self.spec().json
        json = json.setting(.object([:]), at: "/elements/tabs/props")
        let session = FormSession(spec: Spec(json: json), screenSemantics: true)
        await session.perform("selectTab", params: ["tab": "two"])
        #expect(session.lifetime(at: InstancePath(keys: ["tabs"])).value("selection") == "two")
        let plan = session.renderPlan
        let two = plan.instance(at: Self.path("two"))!, one = plan.instance(at: Self.path("one"))!
        #expect(session.isSelectedTab(two, in: plan, spec: session.spec!, state: session.store.state))
        #expect(!session.isSelectedTab(one, in: plan, spec: session.spec!, state: session.store.state))
    }

    // MARK: Sheets

    @Test func aSheetPlansItsContentOnlyWhilePresented() async {
        let session = FormSession(spec: Self.spec(), screenSemantics: true)
        #expect(session.renderPlan.instance(at: Self.path("one", "sheet", "sheetDraft")) == nil)
        await session.emit("press", from: "edit")
        #expect(session.store.peek(at: "/ui/sheet") == true)
        #expect(session.renderPlan.instance(at: Self.path("one", "sheet", "sheetDraft")) != nil)
    }

    /// Dismissing a sheet (by its button, by the system, or by state) ends what it held; showing it
    /// again starts afresh, and a late view of its old content gets an ended lifetime.
    @Test func dismissingASheetEvictsItsContent() async throws {
        let session = FormSession(spec: Self.spec(sheet: true), screenSemantics: true)
        let draft = session.lifetime(at: Self.path("one", "sheet", "sheetDraft"))
        draft.set("half typed", for: "value")
        let field = try #require(session.visibleFields.first { $0.key == "sheetName" })
        session.validate(field)
        #expect(session.validation.field(for: field).errors == ["Required"])
        let close = session.lifetime(at: Self.path("one", "sheet", "close"))
        await session.run([ActionBinding(action: "dismiss")], as: close)
        #expect(session.store.peek(at: "/ui/sheet") == false)
        #expect(!draft.isLive)
        #expect(session.lifetime(at: Self.path("one", "sheet", "sheetDraft")).isLive == false)
        session.store.set(true, at: "/ui/sheet")
        #expect(session.lifetime(at: Self.path("one", "sheet", "sheetDraft")).value("value") == nil)
    }

    /// A chain from a sheet's content halts when something else dismisses the sheet.
    @Test func aChainFromADismissedSheetHalts() async {
        let session = FormSession(spec: Self.spec(sheet: true), screenSemantics: true)
        var continuation: CheckedContinuation<Void, Never>?
        var after = 0
        session.actions.register("wait") { _, _ in await withCheckedContinuation { continuation = $0 } }
        session.actions.register("after") { _, _ in after += 1 }
        let save = session.lifetime(at: Self.path("one", "sheet", "save"))
        let chain = Task { await session.run([ActionBinding(action: "wait"), ActionBinding(action: "after")], as: save) }
        #expect(await eventually { continuation != nil })
        session.store.set(false, at: "/ui/sheet")
        continuation?.resume()
        _ = await chain.value
        #expect(after == 0)
    }

    @Test func anItemSheetIsPresentedWhileItsItemIsSet() async {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["open", "sheet"]],
            "open": ["type": "Button", "props": ["label": "Open"], "on": ["press": ["action": "present", "params": ["sheet": "sheet", "item": ["id": "x", "name": "X"]]]]],
            "sheet": ["type": "Sheet", "props": ["item": ["$bindState": "/ui/editing"]], "children": ["name"]],
            "name": ["type": "Text", "props": ["content": ["$state": "/ui/editing/name"]]],
        ], state: ["ui": ["editing": .null]]), screenSemantics: true)
        #expect(session.renderPlan.instance(at: InstancePath(keys: ["root", "sheet", "name"])) == nil)
        await session.emit("press", from: "open")
        #expect(session.store.peek(at: "/ui/editing") == ["id": "x", "name": "X"])
        #expect(session.renderPlan.instance(at: InstancePath(keys: ["root", "sheet", "name"])) != nil)
        await session.perform("dismiss", params: ["sheet": "sheet"])
        #expect(session.store.peek(at: "/ui/editing") == .null)
        #expect(session.renderPlan.instance(at: InstancePath(keys: ["root", "sheet", "name"])) == nil)
        await session.perform("present", params: ["sheet": "sheet"])
        #expect(session.store.peek(at: "/ui/editing") == .null, "an item sheet needs its item")
    }

    @Test func presentRefusesAnUnknownSheet() async {
        let session = FormSession(spec: Self.spec(), screenSemantics: true)
        await session.perform("present", params: ["sheet": "nope"])
        await session.perform("present", params: ["sheet": "oneDraft"])
        #expect(session.store.peek(at: "/ui/sheet") == false)
    }

    // MARK: Scoped submit

    /// The sheet's Save validates the sheet's fields only, never the hidden tab's.
    @Test func submitValidatesTheScreenItIsOn() async {
        let session = FormSession(spec: Self.spec(sheet: true), screenSemantics: true)
        var sent = 0
        session.actions.register("submit") { _, _ in sent += 1 }
        let save = session.lifetime(at: Self.path("one", "sheet", "save"))
        await session.run([ActionBinding(action: "submit")], as: save)
        #expect(sent == 0)
        #expect(Self.sheetName(session)?.errors == ["Required"])
        #expect(!session.validation.field("/form/other").validated, "the other tab is not validated")
        session.store.set("Ann", at: "/form/name")
        await session.run([ActionBinding(action: "submit")], as: save)
        #expect(sent == 1, "the empty field in tab two does not block it")
    }

    /// From the root (no boundary) a submit covers what is shown: the selected tab, not the sheet.
    @Test func aHostSubmitCoversTheSelectedTabOnly() async {
        let session = FormSession(spec: Self.spec(selection: "one", sheet: true), screenSemantics: true)
        var sent = 0
        session.actions.register("submit") { _, _ in sent += 1 }
        await session.perform("submit")
        #expect(sent == 1, "tab one has no required field outside its sheet; tab two is not shown")
        session.store.set("two", at: "/nav/tab")
        await session.perform("submit")
        #expect(sent == 1)
        #expect(session.validation.field("/form/other").errors == ["Required"])
        #expect(Self.sheetName(session)?.validated == false, "the sheet is another screen")
    }

    /// An explicit scope names the element whose fields are validated.
    @Test func anExplicitScopeOverridesTheDefault() async {
        let session = FormSession(spec: Self.spec(selection: "one", sheet: true), screenSemantics: true)
        await session.perform("submit", params: ["scope": "sheet"])
        #expect(Self.sheetName(session)?.errors == ["Required"])
        #expect(!session.validation.field("/form/other").validated)
    }

    /// Even named, a scope in a tab that is not shown validates nothing there.
    @Test func aScopeInAHiddenTabNeverBlocks() async {
        let session = FormSession(spec: Self.spec(selection: "two", sheet: true), screenSemantics: true)
        var sent = 0
        session.actions.register("submit") { _, _ in sent += 1 }
        await session.perform("submit", params: ["scope": "sheet"])
        #expect(sent == 1)
        #expect(Self.sheetName(session)?.validated == false)
    }
}
