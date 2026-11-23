import Foundation
import SwiftUI
import Testing
@testable import JSONRenderSwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Real SwiftUI navigation driving the session, on macOS and iOS: pushing and popping (by action,
/// by the system back button, by the host writing the path), switching tabs, presenting and
/// dismissing sheets. A `Probe` component records which screens are on screen.
@Suite("Navigation: hosted", .serialized)
@MainActor
struct HostedNavigationTests {
    /// Which probes are on screen, by their `id` prop. Tracked per probe view, so a view that
    /// appears before the one it replaces disappears (a rebuilt stack) keeps its id shown.
    final class Probes {
        private var views: [UUID: String] = [:]
        var shown: Set<String> { Set(views.values) }
        func appeared(_ id: String, view: UUID) { views[view] = id }
        func disappeared(view: UUID) { views[view] = nil }
    }

    /// A probe's view: reports its appearance under its own identity.
    private struct ProbeView: View {
        let id: String
        let probes: Probes
        @State private var view = UUID()

        var body: some View {
            Text(id)
                .onAppear { probes.appeared(id, view: view) }
                .onDisappear { probes.disappeared(view: view) }
        }
    }

    static func registry(_ probes: Probes) -> ComponentRegistry {
        ComponentRegistry.screen.registering("Probe", acceptsChildren: false) { context in
            ProbeView(id: context.props.string("id") ?? "", probes: probes)
        }
    }

    static func probe(_ id: String) -> JSONValue {
        ["type": "Probe", "props": ["id": .string(id)]]
    }

    // MARK: Stack

    static func stackSpec() -> Spec {
        screenSpec([
            "stack": ["type": "NavigationStack", "props": ["path": ["$bindState": "/nav/path"], "title": "Home"], "children": ["home", "detail"]],
            "home": ["type": "VStack", "children": ["homeProbe", "open"]],
            "homeProbe": probe("home"),
            "open": ["type": "Button", "props": ["label": "Open"], "on": ["press": ["action": "push", "params": ["route": "detail", "params": ["name": "Zed"]]]]],
            "detail": ["type": "NavigationDestination", "props": ["route": "detail", "title": ["$item": "params/name"]], "children": ["detailProbe", "draft"]],
            "detailProbe": probe("detail"),
            "draft": ["type": "TextField", "props": ["label": "Draft"]],
        ], root: "stack", state: ["nav": ["path": []]])
    }

    /// Tapping a `NavigationLink` row pushes its route with its row's params.
    @Test func aLinkPushesItsRoute() async throws {
        let probes = Probes()
        let session = FormSession(spec: screenSpec([
            "stack": ["type": "NavigationStack", "props": ["path": ["$bindState": "/nav/path"]], "children": ["rows", "detail"]],
            "rows": ["type": "VStack", "repeat": ["statePath": "/items", "key": "id"], "children": ["link"]],
            "link": ["type": "NavigationLink", "props": ["route": "detail", "label": ["$item": "name"], "params": ["id": ["$item": "id"]]]],
            "detail": ["type": "NavigationDestination", "props": ["route": "detail"], "children": ["detailProbe"]],
            "detailProbe": ["type": "Probe", "props": ["id": ["$item": "params/id"]]],
        ], root: "stack", state: ["nav": ["path": []], "items": [["id": "a", "name": "Alpha"], ["id": "b", "name": "Beta"]]]))
        let host = NavigationHost(JSONRenderView(session: session).jsonRenderRegistry(Self.registry(probes)))
        defer { host.close() }
        #if canImport(UIKit)
        // SwiftUI vends no accessibility elements to a unit-test process on iOS: run what the
        // link runs, from its row.
        #expect(await host.until { session.renderPlan.instancesByKey["link"]?.count == 2 })
        // The view has rendered the session with the screen registry (screen semantics).
        #expect(await host.until { session.hasScreenSemantics })
        let link = session.lifetime(at: InstancePath(scope: .main, steps: [.init(key: "stack"), .init(key: "rows"), .init(key: "link", item: .key("b", occurrence: 0))]))
        await session.run([ActionBinding(action: "push", params: ["route": "detail", "params": ["id": ["$item": "id"]]])], as: link)
        #else
        try await host.press(buttonLabeled: "Beta")
        #endif
        #expect(await host.until { session.store.peek(at: "/nav/path/0/params") == ["id": "b"] })
        #expect(await host.until { probes.shown.contains("b") })
    }

    @Test func pushAndPopByActionAndBySystemBack() async throws {
        let probes = Probes()
        let session = FormSession(spec: Self.stackSpec())
        let host = NavigationHost(JSONRenderView(session: session).jsonRenderRegistry(Self.registry(probes)))
        defer { host.close() }
        #expect(await host.until { probes.shown.contains("home") })

        // Push by the button's action.
        await session.emit("press", from: "open")
        #expect(await host.until { probes.shown.contains("detail") })
        let id = try #require(session.store.peek(at: "/nav/path/0/id")?.stringValue)
        let draft = session.lifetime(at: NavigationTests.screen(id, "draft"))
        draft.set("half typed", for: "value")

        // Pop by the system back button: the path is written back and the screen evicted.
        try await host.goBack()
        #expect(await host.until { session.store.peek(at: "/nav/path") == [] })
        #expect(!draft.isLive)
        #expect(await host.until { !probes.shown.contains("detail") })

        // A deep link: the host writes the path.
        session.store.set([NavigationTests.entry("deep", name: "Deep")], at: "/nav/path")
        #expect(await host.until { probes.shown.contains("detail") })
        await session.perform("pop")
        #expect(await host.until { !probes.shown.contains("detail") })
    }

    // MARK: Sheets

    /// A sheet presented by `item` and dismissed by the system writes `null` back (and a bound
    /// `isPresented` `false`).
    @Test func anItemSheetDismissalWritesBack() async throws {
        let probes = Probes()
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["rootProbe", "sheet"]],
            "rootProbe": Self.probe("root"),
            "sheet": ["type": "Sheet", "props": ["item": ["$bindState": "/ui/editing"], "isPresented": ["$bindState": "/ui/shown"]], "children": ["sheetProbe"]],
            "sheetProbe": Self.probe("sheet"),
        ], state: ["ui": ["editing": ["id": "x"], "shown": true]]))
        let host = NavigationHost(JSONRenderView(session: session).jsonRenderRegistry(Self.registry(probes)))
        defer { host.close() }
        #if canImport(UIKit)
        // The iOS test host never attaches a presented sheet: dismiss as the sheet's Cancel does,
        // once the view has rendered the session with the screen registry (screen semantics).
        #expect(await host.until { session.hasScreenSemantics })
        await session.perform("dismiss", params: ["sheet": "sheet"])
        session.store.set(false, at: "/ui/shown")
        #else
        #expect(await host.until { probes.shown.contains("sheet") })
        try await host.dismissSheet()
        #endif
        #expect(await host.until { session.store.peek(at: "/ui/editing") == .null })
        #expect(session.store.peek(at: "/ui/shown") == false)
    }

    @Test func aSystemDismissalEvictsTheSheetAndHaltsItsChain() async throws {
        let probes = Probes()
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["rootProbe", "sheet"]],
            "rootProbe": Self.probe("root"),
            "sheet": ["type": "Sheet", "props": ["isPresented": ["$bindState": "/ui/sheet"], "title": "Edit"], "children": ["sheetProbe", "draft", "slow"]],
            "sheetProbe": Self.probe("sheet"),
            "draft": ["type": "TextField", "props": ["label": "Draft"]],
            "slow": ["type": "Button", "props": ["label": "Slow"], "on": ["press": [["action": "wait"], ["action": "after"]]]],
        ], state: ["ui": ["sheet": false]]))
        var continuation: CheckedContinuation<Void, Never>?
        var after = 0
        session.actions.register("wait") { _, _ in await withCheckedContinuation { continuation = $0 } }
        session.actions.register("after") { _, _ in after += 1 }
        let host = NavigationHost(NavigationStack { JSONRenderView(session: session).jsonRenderRegistry(Self.registry(probes)) })
        defer { host.close() }
        #expect(await host.until { probes.shown.contains("root") })

        await session.perform("present", params: ["sheet": "sheet"])
        #if !canImport(UIKit)
        #expect(await host.until { probes.shown.contains("sheet") })
        #endif
        let draft = session.lifetime(at: InstancePath(keys: ["root", "sheet", "draft"]))
        draft.set("unsaved", for: "value")
        let slow = session.lifetime(at: InstancePath(keys: ["root", "sheet", "slow"]))
        let chain = Task { await session.run(session.spec!.elements["slow"]!.on["press"]!, as: slow) }
        #expect(await host.until { continuation != nil })

        #if canImport(UIKit)
        session.store.set(false, at: "/ui/sheet")
        #else
        try await host.dismissSheet()
        #endif
        #expect(await host.until { session.store.peek(at: "/ui/sheet") == false })
        #expect(!draft.isLive)
        continuation?.resume()
        _ = await chain.value
        #expect(after == 0, "the chain from the dismissed sheet halts")
    }
}

extension HostedNavigationTests {
    // MARK: Sidebar

    /// The sidebar list selects natively: selecting a row writes the selection, dispatches `press`
    /// with the row's item, and the detail shows that item.
    @Test func aSidebarSelectsNatively() async throws {
        let probes = Probes()
        var json = try Fixtures.json("screens/master-detail.json")
        json = json.setting(["press": ["action": "picked", "params": ["contact": ["id": ["$item": "id"]]]]], at: "/elements/sidebar/on")
        json = json.setting(["type": "Probe", "props": ["id": ["$item": "id"]]], at: "/elements/detail-role")
        #if !canImport(UIKit)
        // On an iPhone the split view collapses and shows the detail while something is selected,
        // so only the Mac starts with a selection (the fixture seeds none).
        json = json.setting("c1", at: "/state/ui/selectedId")
        #endif
        let session = FormSession(spec: Spec(json: json))
        var picked: [JSONValue] = []
        session.actions.register("picked") { params, _ in picked.append(params["contact"]?["id"] ?? .null) }
        let host = NavigationHost(JSONRenderView(session: session).jsonRenderRegistry(Self.registry(probes)))
        defer { host.close() }
        #if !canImport(UIKit)
        #expect(await host.until { probes.shown.contains("c1") })
        #endif
        #if canImport(UIKit)
        // A synthesized collection-view selection doesn't reach SwiftUI in the iOS test host: the
        // native binding's write and press are tested in NavigationRenderingTests.
        session.store.set("c2", at: "/ui/selectedId")
        #else
        try await host.selectSidebarRow(1)
        #expect(await host.until { session.store.peek(at: "/ui/selectedId") == "c2" })
        #expect(await host.until { picked == ["c2"] })
        #endif
        #expect(await host.until { probes.shown.contains("c2") })
    }
}

extension HostedNavigationTests {
    // On macOS 26 the tab bar is not driven: synthesizing input on it (an accessibility press, a
    // mouse event) makes the test process exit silently a little later. There the tab is switched
    // through the selection state; on iOS through the tab bar controller.

    // MARK: Tabs

    @Test func zTabSwitchKeepsAnUnboundDraft() async throws {
        let probes = Probes()
        let session = FormSession(spec: screenSpec([
            "tabs": ["type": "TabView", "props": ["selection": ["$bindState": "/nav/tab"]], "children": ["one", "two"]],
            "one": ["type": "Tab", "props": ["title": "One", "systemImage": "1.circle", "value": "one"], "children": ["oneBody"]],
            "oneBody": ["type": "VStack", "children": ["oneProbe", "draft"]],
            "oneProbe": Self.probe("one"),
            "draft": ["type": "TextField", "props": ["label": "Draft"]],
            "two": ["type": "Tab", "props": ["title": "Two", "systemImage": "2.circle", "value": "two"], "children": ["twoProbe"]],
            "twoProbe": Self.probe("two"),
        ], root: "tabs", state: ["nav": ["tab": "one"]]))
        let host = NavigationHost(JSONRenderView(session: session).jsonRenderRegistry(Self.registry(probes)))
        defer { host.close() }
        #expect(await host.until { probes.shown.contains("one") })
        let draft = session.lifetime(at: InstancePath(keys: ["tabs", "one", "oneBody", "draft"]))
        draft.set("kept across tabs", for: "value")

        #if canImport(UIKit)
        try await host.selectTab(titled: "Two")
        #else
        session.store.set("two", at: "/nav/tab")
        #endif
        #expect(await host.until { session.store.peek(at: "/nav/tab") == "two" })
        #expect(await host.until { probes.shown.contains("two") })
        #expect(draft.isLive && draft.value("value") == "kept across tabs")

        await session.perform("selectTab", params: ["tab": "one"])
        #expect(await host.until { probes.shown.contains("one") })
        #expect(session.lifetime(at: InstancePath(keys: ["tabs", "one", "oneBody", "draft"])).value("value") == "kept across tabs")
    }

}

extension HostedNavigationTests {
    // MARK: Sheet content

    /// A sheet's content renders in its own presentation with the session, registry and plan of the
    /// view presenting it: its probe appears, its field shows and writes state, and it takes over
    /// presenting the session's dialogs while it is on top.
    @Test func aSheetsContentRendersInItsPresentation() async throws {
        let probes = Probes()
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["rootProbe", "sheet"]],
            "rootProbe": Self.probe("root"),
            "sheet": ["type": "Sheet", "props": ["isPresented": ["$bindState": "/ui/sheet"], "title": "Edit"], "children": ["sheetProbe", "nameProbe", "confirm"]],
            "sheetProbe": Self.probe("sheet"),
            "nameProbe": ["type": "Probe", "props": ["id": ["$template": "name=${/form/name}"]]],
            "confirm": ["type": "Button", "props": ["label": "Confirm"], "on": ["press": [
                "action": "setState", "params": ["statePath": "/confirmed", "value": true], "confirm": ["title": "Sure?", "message": "Really"],
            ]]],
        ], state: ["ui": ["sheet": false], "form": ["name": "Ada"]]))
        let host = NavigationHost(JSONRenderView(session: session).jsonRenderRegistry(Self.registry(probes)))
        defer { host.close() }
        #expect(await host.until { probes.shown.contains("root") })
        #expect(await host.until { session.dialogPresenters.count == 1 }, "\(session.dialogPresenters)")

        session.store.set(true, at: "/ui/sheet")
        #if canImport(UIKit)
        let content = try await host.showPresentedContent()
        #endif
        #expect(await host.until { probes.shown.contains("sheet") }, "the sheet's content renders with the registry")
        #expect(await host.until { probes.shown.contains("name=Ada") }, "and reads the session's state")
        #expect(await host.until { session.dialogPresenters.count == 2 }, "the sheet presents dialogs while on top")

        // A confirmation asked for in the sheet is presented by the sheet.
        let chain = Task { await session.emit("press", from: "confirm", origin: session.lifetime(at: InstancePath(keys: ["root", "sheet", "confirm"]))) }
        #expect(await host.until { session.confirmation != nil })
        #if !canImport(UIKit)
        #expect(await host.until { host.window.attachedSheet?.attachedSheet != nil }, "the alert hangs off the sheet")
        #endif
        session.resolveConfirmation(true)
        await chain.value
        #expect(session.store.peek(at: "/confirmed") == true)

        session.store.set(false, at: "/ui/sheet")
        #if canImport(UIKit)
        // What a finished dismissal does with the presented view.
        content.removeFromSuperview()
        #endif
        #expect(await host.until { session.dialogPresenters.count == 1 }, "the view presents dialogs again")
    }

    // MARK: Stream versus back

    /// The system's back is on its way when the stream replaces the path: the late write-back about
    /// the old path writes nothing, and the stack shows the streamed path.
    @Test func aBackAfterTheStreamReplacedThePathWritesNothing() async throws {
        let probes = Probes()
        // Each screen's probe is its entry's id.
        let session = FormSession(spec: Spec(json: Self.stackSpec().json.setting(["type": "Probe", "props": ["id": ["$item": "id"]]], at: "/elements/detailProbe")))
        let host = NavigationHost(JSONRenderView(session: session).jsonRenderRegistry(Self.registry(probes)))
        defer { host.close() }
        #expect(await host.until { probes.shown.contains("home") })
        session.store.set([NavigationTests.entry("a", name: "A"), NavigationTests.entry("b", name: "B")], at: "/nav/path")
        #expect(await host.until { probes.shown.contains("b") })
        #if canImport(UIKit)
        #expect(await host.until { (try? host.navigationDepth()) == 3 })
        // In one turn: UIKit pops the screen it shows, then the stream replaces the path before
        // SwiftUI delivers the pop (SwiftUI then applies it to the new path).
        try host.popNow()
        #expect(session.store.peek(at: "/nav/path")?.arrayValue?.count == 2, "SwiftUI hasn't delivered the pop yet")
        #else
        try await host.goBack()
        #endif
        session.store.set([NavigationTests.entry("c", name: "C"), NavigationTests.entry("d", name: "D")], at: "/nav/path")
        await host.settle(seconds: 1)
        let ids = session.store.peek(at: "/nav/path")?.arrayValue?.compactMap { $0["id"]?.stringValue }
        #expect(ids == ["c", "d"], "a back about [a, b] is not applied to [c, d]: \(String(describing: ids))")
        // On macOS the back press is applied at once (it is no late callback there), and the stream
        // replaces the path while the stack's pop transition runs: the stack is rebuilt from the
        // session's path once the transition is over.
        #expect(await host.until { probes.shown.contains("d") }, "the stack shows the session's path: \(probes.shown)")
    }
}

#if os(macOS)
extension HostedNavigationTests {
    // MARK: Sidebar rows

    /// Rows sharing a value (duplicate keys) and rows beside sections are selected by the table and
    /// write their values.
    @Test func aSidebarSelectsDuplicateAndDirectRows() async throws {
        let session = FormSession(spec: screenSpec([
            "split": ["type": "NavigationSplitView", "children": ["side", "detail"]],
            "side": ["type": "List", "props": ["selection": ["$bindState": "/ui/selected"]], "children": ["all", "dupes"]],
            "all": ["type": "Text", "props": ["content": "All"]],
            "dupes": ["type": "Section", "props": ["header": "Groups"], "children": ["row"], "repeat": ["statePath": "/items", "key": "group"]],
            "row": ["type": "Text", "props": ["content": ["$item": "n"]]],
            "detail": ["type": "Text", "props": ["content": ["$template": "selected ${/ui/selected}"]]],
        ], root: "split", state: ["ui": ["selected": .null], "items": [["group": "x", "n": "a"], ["group": "x", "n": "b"]]]))
        let host = NavigationHost(JSONRenderView(session: session).jsonRenderRegistry(.screen))
        defer { host.close() }
        try await host.selectSidebarRow(0)
        #expect(await host.until { session.store.peek(at: "/ui/selected") == "all" }, "a direct row beside a section")
        let rows = try await host.sidebarRowCount()
        try await host.selectSidebarRow(rows - 1)
        #expect(await host.until { session.store.peek(at: "/ui/selected") == "x" }, "the second of two rows sharing a value")
    }
}
#endif

/// A window hosting a view, with the platform's way of going back, switching tabs and dismissing
/// a sheet as the system does.
@MainActor
final class NavigationHost {
    #if canImport(UIKit)
    private let window: UIWindow
    private let controller: UIHostingController<AnyView>
    /// The hosting controller (for view-hierarchy checks).
    var rootController: UIViewController { controller }
    #else
    let window: NSWindow
    private let view: NSHostingView<AnyView>
    #endif

    init(_ root: some View) {
        let frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        #if canImport(UIKit)
        controller = UIHostingController(rootView: AnyView(root))
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: frame)
        window.frame = frame
        window.rootViewController = controller
        window.makeKeyAndVisible()
        #else
        _ = NSApplication.shared
        // SwiftUI vends accessibility nodes (the toolbar's back button, the tab bar) once an
        // assistive client asks for the enhanced interface.
        _ = NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true as NSNumber, with: "AXEnhancedUserInterface")
        view = NSHostingView(rootView: AnyView(root))
        view.frame = frame
        window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        window.makeKeyAndOrderFront(nil)
        #endif
    }

    /// Runs the main run loop until `condition` holds (at most five seconds).
    func until(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<250 {
            if condition() { return true }
            #if canImport(UIKit)
            controller.view.layoutIfNeeded()
            #else
            view.layoutSubtreeIfNeeded()
            #endif
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    /// Runs the main run loop for `seconds`, laying out.
    func settle(seconds: Double) async {
        for _ in 0..<Int(seconds / 0.02) {
            #if canImport(UIKit)
            controller.view.layoutIfNeeded()
            #else
            view.layoutSubtreeIfNeeded()
            #endif
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// The system back button (macOS) or the navigation controller popping (iOS).
    func goBack() async throws {
        #if canImport(UIKit)
        let navigation = try #require(await find { Self.all(UINavigationController.self, in: self.controller).first { $0.viewControllers.count > 1 } })
        navigation.popViewController(animated: false)
        #else
        let back = try #require(await find {
            self.window.toolbar?.items.first { $0.itemIdentifier.rawValue == "com.apple.SwiftUI.navigationStack.back" }?.view
        })
        let button: NSObject = try #require(await find { Self.accessibilityButton(in: back) })
        _ = button.perform(NSSelectorFromString("accessibilityPerformPress"))
        #endif
    }

    #if !canImport(UIKit)
    /// Selects row `index` of the first natively selecting list (a sidebar) as the table does for
    /// a click.
    func selectSidebarRow(_ index: Int) async throws {
        let table = try #require(await find {
            Self.subviews(of: self.view).compactMap { $0 as? NSTableView }.first { $0.numberOfRows > index }
        })
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
    }

    /// The rows of the first natively selecting list's table (section headers included).
    func sidebarRowCount() async throws -> Int {
        try #require(await find { Self.subviews(of: self.view).compactMap { $0 as? NSTableView }.first { $0.numberOfRows > 0 } }).numberOfRows
    }
    #endif

    #if !canImport(UIKit)
    private static func subviews(of root: NSView) -> [NSView] {
        var found: [NSView] = []
        var pending = [root]
        while let view = pending.popLast() { found.append(view); pending += view.subviews }
        return found
    }
    #endif

    #if canImport(UIKit)
    /// Selects the tab titled `title` as UIKit handles a tap on the tab bar: asks the controller's
    /// delegate (SwiftUI) whether to select it, selects it and tells the delegate. SwiftUI uses
    /// `UITab`s on some iOS versions and view controllers with tab bar items on others (iOS 26.1);
    /// both are handled.
    func selectTab(titled title: String) async throws {
        let tabs = try #require(await find { Self.all(UITabBarController.self, in: self.controller).first })
        if let tab = tabs.tabs.first(where: { $0.title == title }) {
            let previous = tabs.selectedTab
            if tabs.delegate?.tabBarController?(tabs, shouldSelectTab: tab) != false {
                tabs.selectedTab = tab
                tabs.delegate?.tabBarController?(tabs, didSelectTab: tab, previousTab: previous)
            }
            return
        }
        let controllers = tabs.viewControllers ?? []
        let selected = try #require(controllers.first { $0.tabBarItem.title == title }, "tabs \(controllers.map { $0.tabBarItem.title ?? "-" })")
        if tabs.delegate?.tabBarController?(tabs, shouldSelect: selected) != false {
            tabs.selectedViewController = selected
            tabs.delegate?.tabBarController?(tabs, didSelect: selected)
        }
    }

    /// The controller presented over the host (a sheet's), if any.
    var presented: UIViewController? { controller.presentedViewController }

    /// Lays out the presented controller's view in the host's window. In the SwiftPM test bundle's
    /// host process UIKit starts a presentation (the host controller gets a presented controller)
    /// but its transition never runs, so the presented content is never attached to a window,
    /// whether or not the process reports a window scene; this puts it there, so its views render
    /// and appear as they would once presented. The presented controller never appears (no
    /// `viewDidAppear`), so a sheet's dialog presenter never becomes ready here.
    @discardableResult
    func showPresentedContent() async throws -> UIView {
        let presented = try #require(await find { self.controller.presentedViewController })
        presented.view.frame = window.bounds
        window.addSubview(presented.view)
        presented.view.layoutIfNeeded()
        return presented.view
    }

    /// How many screens the first navigation controller holds.
    func navigationDepth() throws -> Int {
        try #require(Self.all(UINavigationController.self, in: controller).max { $0.viewControllers.count < $1.viewControllers.count }).viewControllers.count
    }

    /// Pops the top screen of the first navigation controller with more than one, right now, with
    /// the animation the back button uses (UIKit starts the popped screen's disappearance at once).
    /// SwiftUI learns of the pop in a later update.
    func popNow() throws {
        let navigation = try #require(Self.all(UINavigationController.self, in: controller).first { $0.viewControllers.count > 1 })
        navigation.popViewController(animated: true)
    }
    #endif



    #if !canImport(UIKit)
    /// Presses the button labelled `label` as an assistive client does.
    func press(buttonLabeled label: String) async throws {
        let node = try #require(await find { Self.accessibilityNodes(in: self.view).first {
            $0.responds(to: NSSelectorFromString("accessibilityRole")) && $0.value(forKey: "accessibilityRole") as? String == "AXButton"
                && $0.value(forKey: "accessibilityLabel") as? String == label
        } })
        _ = node.perform(NSSelectorFromString("accessibilityPerformPress"))
    }
    #endif

    #if !canImport(UIKit)
    /// Dismisses the presented sheet as the system does (Escape).
    func dismissSheet() async throws {
        try #require(await find { self.window.attachedSheet }).cancelOperation(nil)
    }
    #endif

    func close() {
        #if canImport(UIKit)
        controller.presentedViewController?.dismiss(animated: false)
        controller.rootView = AnyView(EmptyView())
        controller.view.layoutIfNeeded()
        window.isHidden = true
        #else
        if let sheet = window.attachedSheet { window.endSheet(sheet) }
        view.rootView = AnyView(EmptyView())
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        window.orderOut(nil)
        #endif
    }

    private func find<T>(_ lookup: () -> T?) async -> T? {
        for _ in 0..<250 {
            if let found = lookup() { return found }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return lookup()
    }

    #if canImport(UIKit)
    private static func all<T: UIViewController>(_ type: T.Type, in root: UIViewController) -> [T] {
        var found: [T] = []
        var pending: [UIViewController] = [root]
        while let controller = pending.popLast() {
            if let match = controller as? T { found.append(match) }
            pending += controller.children
            if let presented = controller.presentedViewController { pending.append(presented) }
        }
        return found
    }
    #else
    static func accessibilityNodes(in root: NSObject) -> [NSObject] {
        var result: [NSObject] = []
        var pending: [NSObject] = [root]
        var seen = Set<ObjectIdentifier>()
        while let node = pending.popLast() {
            guard seen.insert(ObjectIdentifier(node)).inserted else { continue }
            result.append(node)
            if node.responds(to: NSSelectorFromString("accessibilityChildren")) {
                pending += node.value(forKey: "accessibilityChildren") as? [NSObject] ?? []
            }
            pending += (node as? NSView)?.subviews ?? []
        }
        return result
    }

    private static func accessibilityButton(in root: NSObject) -> NSObject? {
        accessibilityNodes(in: root).first {
            $0.responds(to: NSSelectorFromString("accessibilityRole")) && $0.value(forKey: "accessibilityRole") as? String == "AXButton"
        }
    }
    #endif
}

#if os(macOS)
extension NSWindow {
    /// A left click at a point on screen, delivered through the window like a user's. The mouse-up
    /// is queued first: a control that tracks the mouse (a table row) reads it from the queue.
    func click(atScreenPoint point: NSPoint) {
        let location = convertPoint(fromScreen: point)
        func event(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
            )
        }
        guard let down = event(.leftMouseDown), let up = event(.leftMouseUp) else { return }
        NSApp.postEvent(up, atStart: false)
        sendEvent(down)
    }
}
#endif

