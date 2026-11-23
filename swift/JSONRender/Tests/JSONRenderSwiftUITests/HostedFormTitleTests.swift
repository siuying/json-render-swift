import Foundation
import SwiftUI
import Testing
@testable import JSONRenderSwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// A `Form`'s title: as before in forms, left to its screen in screens when it has none.
extension HostedNavigationTests {
    // MARK: 10. A Form's title

    /// Forms: a `Form` sets the title, an empty one when it has none (as at `fdc07f2`, where an
    /// untitled `Form` blanked the host's title).
    @Test func aFormsFormSetsItsTitleAsBefore() async throws {
        let form = { (props: JSONValue) in
            Spec(json: ["root": "form", "elements": ["form": ["type": "Form", "props": props, "children": ["t"]], "t": ["type": "Text", "props": ["content": "x"]]]])
        }
        for (props, expected) in [(JSONValue.object([:]), ""), (["title": "Mine"], "Mine")] {
            let session = FormSession(spec: form(props))
            let host = NavigationHost(NavigationStack { JSONRenderView(session: session).navigationTitle("Host") })
            #expect(await host.until { session.dialogPresenters.count == 1 })
            await host.settle(seconds: 0.5)
            #expect(try host.navigationTitle() == expected, "\(props)")
            host.close()
        }
    }

    /// Screens: a `Form` without a title on a pushed screen leaves the screen's title.
    @Test func aScreenFormWithoutATitleKeepsTheScreensTitle() async throws {
        let probes = Probes()
        let session = FormSession(spec: screenSpec([
            "stack": ["type": "NavigationStack", "props": ["path": ["$bindState": "/nav/path"], "title": "Home"], "children": ["home", "detail"]],
            "home": ["type": "Text", "props": ["content": "Home"]],
            "detail": ["type": "NavigationDestination", "props": ["route": "detail", "title": "Detail"], "children": ["form"]],
            "form": ["type": "Form", "children": ["detailProbe"]],
            "detailProbe": Self.probe("detail"),
        ], root: "stack", state: ["nav": ["path": [NavigationTests.entry("a")]]]))
        let host = NavigationHost(JSONRenderView(session: session).jsonRenderRegistry(Self.registry(probes)))
        defer { host.close() }
        #expect(await host.until { probes.shown.contains("detail") })
        #expect(await host.until { (try? host.navigationTitle()) == "Detail" }, "\(String(describing: try? host.navigationTitle()))")
    }
}

extension NavigationHost {
    /// The title of the screen shown on top.
    func navigationTitle() throws -> String {
        #if canImport(UIKit)
        let navigation = try #require(Self.allControllers(UINavigationController.self, in: rootController).max { $0.viewControllers.count < $1.viewControllers.count })
        return navigation.topViewController?.navigationItem.title ?? ""
        #else
        return window.title
        #endif
    }
}
