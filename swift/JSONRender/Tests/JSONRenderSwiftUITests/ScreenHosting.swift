import SwiftUI
@testable import JSONRenderSwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Mounts views in a real hosting view and forces layout, so every component body runs.
@MainActor
enum ScreenHosting {
    /// Renders `session` with `registry` (screen components by default) in a 390×844 host;
    /// `limits` replaces the session's ``RenderLimits``.
    /// `settle` keeps the host on screen and runs the main run loop that long, so updates
    /// SwiftUI defers to the next pass happen too.
    static func mount(
        _ session: FormSession,
        registry: ComponentRegistry = .screen,
        limits: RenderLimits? = nil,
        theme: JSONRenderTheme = .standard,
        settle: TimeInterval = 0
    ) {
        if let limits { session.renderLimits = limits }
        layout(settle: settle,
            NavigationStack {
                JSONRenderView(session: session)
                    .jsonRenderRegistry(registry)
                    .jsonRenderTheme(theme)
                    .onJSONRenderAction("submit") { _, _ in }
            }
        )
    }

    /// The size a view wants (ideal size in both axes).
    static func fittingSize(_ view: some View) -> CGSize {
        #if canImport(UIKit)
        let controller = UIHostingController(rootView: view.fixedSize())
        return controller.sizeThatFits(in: CGSize(width: 10_000, height: 10_000))
        #else
        return NSHostingView(rootView: view.fixedSize()).fittingSize
        #endif
    }

    /// The fitting size of `session`'s root element rendered with `registry`.
    static func fittingSize(
        _ session: FormSession, registry: ComponentRegistry = .screen, theme: JSONRenderTheme = .standard
    ) -> CGSize {
        fittingSize(JSONRenderView(session: session).jsonRenderRegistry(registry).jsonRenderTheme(theme))
    }

    /// Mounts `session` and keeps it on screen until ``Host/close()``, so tests can change
    /// state or the spec between layout passes.
    static func host(_ session: FormSession, registry: ComponentRegistry = .screen) -> Host {
        Host(NavigationStack {
            JSONRenderView(session: session).jsonRenderRegistry(registry)
        })
    }

    /// A view kept on screen across layout passes.
    @MainActor
    final class Host {
        #if canImport(UIKit)
        private let window: UIWindow
        private let controller: UIViewController
        #else
        private let window: NSWindow
        private let view: NSView
        #endif

        init(_ root: some View) {
            let frame = CGRect(x: 0, y: 0, width: 390, height: 844)
            #if canImport(UIKit)
            controller = UIHostingController(rootView: root)
            window = UIWindow(frame: frame)
            window.rootViewController = controller
            window.isHidden = false
            controller.view.frame = frame
            #else
            view = NSHostingView(rootView: root)
            view.frame = frame
            window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = view
            #endif
            layout()
        }

        /// Runs the main run loop for `settle` seconds and lays the view out.
        func layout(settle: TimeInterval = 0.05) {
            RunLoop.main.run(until: Date().addingTimeInterval(settle))
            #if canImport(UIKit)
            controller.view.layoutIfNeeded()
            #else
            view.layoutSubtreeIfNeeded()
            #endif
        }

        func close() {
            #if canImport(UIKit)
            window.isHidden = true
            #else
            window.orderOut(nil)
            #endif
        }
    }

    private static func layout(settle: TimeInterval, _ root: some View) {
        let frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        #if canImport(UIKit)
        let controller = UIHostingController(rootView: root)
        let window = UIWindow(frame: frame)
        window.rootViewController = controller
        window.isHidden = false
        controller.view.frame = frame
        controller.view.layoutIfNeeded()
        _ = controller.sizeThatFits(in: frame.size)
        if settle > 0 {
            RunLoop.main.run(until: Date().addingTimeInterval(settle))
            controller.view.layoutIfNeeded()
        }
        window.isHidden = true
        #else
        let view = NSHostingView(rootView: root)
        view.frame = frame
        view.layoutSubtreeIfNeeded()
        if settle > 0 {
            RunLoop.main.run(until: Date().addingTimeInterval(settle))
            view.layoutSubtreeIfNeeded()
        }
        #endif
    }
}

/// A one-element screen spec.
func screenSpec(_ elements: [String: JSONValue], root: String = "root", state: JSONValue = [:]) -> Spec {
    Spec(json: ["root": .string(root), "elements": .object(elements), "state": state])
}

/// Waits until `condition` holds, yielding and then sleeping briefly between checks, for at most
/// `timeout`. Returns whether it held, so a dropped watcher or action fails instead of hanging.
@MainActor
func eventually(timeout: Duration = .seconds(10), _ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    var attempts = 0
    while !condition() {
        guard ContinuousClock.now < deadline else { return false }
        attempts += 1
        if attempts < 1_000 {
            await Task.yield()
        } else {
            try? await Task.sleep(for: .milliseconds(1))
        }
    }
    return true
}
