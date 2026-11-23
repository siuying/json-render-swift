import Foundation
import SwiftUI
import Testing
@testable import JSONRenderSwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// A tab that becomes visible appears (the tab view observes every tab's visibility).
extension HostedNavigationTests {
    // MARK: 2. A tab that becomes visible

    /// The second tab is hidden until `/unlocked` is set; the selection already names it. Setting
    /// `/unlocked` (nothing else the tab view reads changes) shows it.
    @Test func zTabThatBecomesVisibleAppears() async throws {
        let probes = Probes()
        let session = FormSession(spec: screenSpec([
            "tabs": ["type": "TabView", "props": ["selection": ["$bindState": "/nav/tab"]], "children": ["one", "two"]],
            "one": ["type": "Tab", "props": ["title": "One", "systemImage": "1.circle", "value": "one"], "children": ["oneProbe"]],
            "oneProbe": Self.probe("one"),
            "two": ["type": "Tab", "props": ["title": "Two", "systemImage": "2.circle", "value": "two"], "visible": ["$state": "/unlocked"], "children": ["twoProbe"]],
            "twoProbe": Self.probe("two"),
        ], root: "tabs", state: ["nav": ["tab": "two"], "unlocked": false]))
        let host = NavigationHost(JSONRenderView(session: session).jsonRenderRegistry(Self.registry(probes)))
        defer { host.close() }
        #expect(await host.until { probes.shown.contains("one") }, "the first visible tab shows while the selected one is hidden")
        #expect(session.shownTabs(at: InstancePath(keys: ["tabs"])).visible.count == 1)

        session.store.set(true, at: "/unlocked")
        #expect(session.shownTabs(at: InstancePath(keys: ["tabs"])).visible.count == 2)
        #if canImport(UIKit)
        // The tab bar gets the tab. The test host doesn't switch a tab bar controller to a tab
        // inserted in the same update; the demo app's UI tests check the content with real input
        // (NavigationUITests.testASelectedHiddenTabShowsOnceUnlocked).
        #expect(await host.until { (try? host.tabCount()) == 2 }, "the tab bar has both tabs")
        #else
        #expect(await host.until { probes.shown.contains("two") }, "the selected tab appears once visible: \(probes.shown)")

        // And goes again when hidden.
        session.store.set(false, at: "/unlocked")
        #expect(await host.until { probes.shown.contains("one") })
        #endif
    }
}

#if canImport(UIKit)
extension NavigationHost {
    /// How many tabs the first tab bar controller shows.
    func tabCount() throws -> Int {
        let tabs = try #require(Self.allControllers(UITabBarController.self, in: rootController).first)
        return tabs.tabs.isEmpty ? (tabs.viewControllers?.count ?? 0) : tabs.tabs.count
    }

    static func allControllers<T: UIViewController>(_ type: T.Type, in root: UIViewController) -> [T] {
        var found: [T] = []
        var pending: [UIViewController] = [root]
        while let controller = pending.popLast() {
            if let match = controller as? T { found.append(match) }
            pending += controller.children
            if let presented = controller.presentedViewController { pending.append(presented) }
        }
        return found
    }
}
#endif
