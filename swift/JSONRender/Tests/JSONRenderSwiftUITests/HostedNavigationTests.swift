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
    /// Which probes are on screen, by their `id` prop.
    final class Probes {
        var shown: Set<String> = []
    }

    private static func registry(_ probes: Probes) -> ComponentRegistry {
        ComponentRegistry.screen.registering("Probe", acceptsChildren: false) { context in
            let id = context.props.string("id") ?? ""
            Text(id)
                .onAppear { probes.shown.insert(id) }
                .onDisappear { probes.shown.remove(id) }
        }
    }

    private static func probe(_ id: String) -> JSONValue {
        ["type": "Probe", "props": ["id": .string(id)]]
    }

    // MARK: Stack

    private static func stackSpec() -> Spec {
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

    // MARK: Tabs

    @Test func aTabSwitchKeepsAnUnboundDraft() async throws {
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

        try await host.selectTab(titled: "Two")
        #expect(await host.until { session.store.peek(at: "/nav/tab") == "two" })
        #expect(await host.until { probes.shown.contains("two") })
        #expect(draft.isLive && draft.value("value") == "kept across tabs")

        await session.perform("selectTab", params: ["tab": "one"])
        #expect(await host.until { probes.shown.contains("one") })
        #expect(session.lifetime(at: InstancePath(keys: ["tabs", "one", "oneBody", "draft"])).value("value") == "kept across tabs")
    }

    // MARK: Sheets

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
        #expect(await host.until { probes.shown.contains("sheet") })
        let draft = session.lifetime(at: InstancePath(keys: ["root", "sheet", "draft"]))
        draft.set("unsaved", for: "value")
        let slow = session.lifetime(at: InstancePath(keys: ["root", "sheet", "slow"]))
        let chain = Task { await session.run(session.spec!.elements["slow"]!.on["press"]!, as: slow) }
        #expect(await host.until { continuation != nil })

        try await host.dismissSheet()
        #expect(await host.until { session.store.peek(at: "/ui/sheet") == false })
        #expect(!draft.isLive)
        continuation?.resume()
        _ = await chain.value
        #expect(after == 0, "the chain from the dismissed sheet halts")
    }
}

/// A window hosting a view, with the platform's way of going back, switching tabs and dismissing
/// a sheet as the system does.
@MainActor
final class NavigationHost {
    #if canImport(UIKit)
    private let window: UIWindow
    private let controller: UIHostingController<AnyView>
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

    /// Selects the tab titled `title` as a tap on the tab bar does.
    func selectTab(titled title: String) async throws {
        #if canImport(UIKit)
        let tabs = try #require(await find { Self.all(UITabBarController.self, in: self.controller).first })
        let index = try #require(tabs.tabBar.items?.firstIndex { $0.title == title })
        let target = try #require(tabs.viewControllers?[index])
        if tabs.delegate?.tabBarController?(tabs, shouldSelect: target) != false {
            tabs.selectedIndex = index
            tabs.delegate?.tabBarController?(tabs, didSelect: target)
        }
        #else
        let bar = try #require(await find {
            self.window.toolbar?.items.first { $0.label == "Navigation Tab Bar" }?.view
        })
        let radio = try #require(await find { Self.accessibilityNodes(in: bar).first { node in
            node.responds(to: NSSelectorFromString("accessibilityRole"))
                && node.value(forKey: "accessibilityRole") as? String == "AXRadioButton"
                && node.value(forKey: "accessibilityLabel") as? String == title
        } })
        // A click, as the user makes it: an accessibility press on the tab bar leaves AppKit in a
        // state that ends the process once a sheet is presented later (macOS 26).
        let frame = try #require(radio.value(forKey: "accessibilityFrame") as? NSRect)
        window.click(atScreenPoint: NSPoint(x: frame.midX, y: frame.midY))
        #endif
    }

    /// Dismisses the presented sheet as the system does (a swipe on iOS, Escape on macOS).
    func dismissSheet() async throws {
        #if canImport(UIKit)
        let presented = try #require(await find { self.controller.presentedViewController })
        let presentation = try #require(presented.presentationController)
        presented.dismiss(animated: false)
        presentation.delegate?.presentationControllerDidDismiss?(presentation)
        #else
        try #require(await find { self.window.attachedSheet }).cancelOperation(nil)
        #endif
    }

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
    /// A left click at a point on screen, delivered through the window like a user's.
    func click(atScreenPoint point: NSPoint) {
        let location = convertPoint(fromScreen: point)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let event = NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
            ) {
                sendEvent(event)
            }
        }
    }
}
#endif
