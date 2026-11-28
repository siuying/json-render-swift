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
        let view = JSONRenderView(session: session)
            .jsonRenderRegistry(registry)
            .jsonRenderTheme(theme)
            .onJSONRenderAction("submit") { _, _ in }
        // A spec that brings its own navigation is not wrapped in another.
        if bringsNavigation(session) {
            layout(settle: settle, view)
        } else {
            layout(settle: settle, NavigationStack { view })
        }
    }

    /// Whether `session`'s root is an app-structure container (a stack, tabs or a split view).
    static func bringsNavigation(_ session: FormSession) -> Bool {
        let type = session.spec?.rootElement?.type
        return ["NavigationStack", "TabView", "NavigationSplitView"].contains(type ?? "")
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
        private let controller: UIHostingController<AnyView>
        #else
        private let window: NSWindow
        private let view: NSHostingView<AnyView>
        #endif

        init(_ root: some View) {
            let frame = CGRect(x: 0, y: 0, width: 390, height: 844)
            #if canImport(UIKit)
            controller = UIHostingController(rootView: AnyView(root))
            window = UIWindow(frame: frame)
            window.rootViewController = controller
            window.isHidden = false
            controller.view.frame = frame
            #else
            view = NSHostingView(rootView: AnyView(root))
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

        /// Scrolls the first scroll view in the hierarchy to `fraction` (0 top, 1 bottom) of its
        /// content and lays out.
        func scroll(to fraction: CGFloat) {
            #if canImport(UIKit)
            var pending: [UIView] = [controller.view]
            while let candidate = pending.popLast() {
                if let scrollView = candidate as? UIScrollView {
                    // Lists estimate their content size; scroll until the offset settles.
                    var previous = CGFloat.nan
                    for _ in 0..<20 {
                        let maxY = max(0, scrollView.contentSize.height - scrollView.bounds.height)
                        let target = maxY * fraction
                        if target == previous { break }
                        previous = target
                        scrollView.setContentOffset(CGPoint(x: 0, y: target), animated: false)
                        layout()
                    }
                    break
                }
                pending.insert(contentsOf: candidate.subviews, at: 0)
            }
            #else
            var pending: [NSView] = [view]
            while let candidate = pending.popLast() {
                if let scrollView = candidate as? NSScrollView, let document = scrollView.documentView {
                    let maxY = max(0, document.frame.height - scrollView.contentView.bounds.height)
                    let y = document.isFlipped ? maxY * fraction : maxY * (1 - fraction)
                    scrollView.contentView.scroll(to: CGPoint(x: 0, y: y))
                    scrollView.reflectScrolledClipView(scrollView.contentView)
                    break
                }
                pending.insert(contentsOf: candidate.subviews, at: 0)
            }
            #endif
            layout()
            layout()
        }

        /// Removes the views (releasing their state) and hides the window.
        func close() {
            #if canImport(UIKit)
            controller.rootView = AnyView(EmptyView())
            controller.view.layoutIfNeeded()
            // UIKit hosting finishes removing views on the next run-loop pass.
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            controller.view.layoutIfNeeded()
            window.isHidden = true
            #else
            view.rootView = AnyView(EmptyView())
            view.layoutSubtreeIfNeeded()
            window.orderOut(nil)
            #endif
        }
    }

    /// Lays `root` out, then removes it, so its views are gone (and their state released)
    /// before the next mount.
    private static func layout(settle: TimeInterval, _ root: some View) {
        let frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        #if canImport(UIKit)
        let controller = UIHostingController(rootView: AnyView(root))
        let window = UIWindow(frame: frame)
        window.rootViewController = controller
        window.isHidden = false
        controller.view.frame = frame
        controller.view.layoutIfNeeded()
        _ = controller.sizeThatFits(in: frame.size)
        // UIKit hosting runs onChange(initial:) / onAppear actions on the next run-loop pass.
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        controller.view.layoutIfNeeded()
        if settle > 0 {
            RunLoop.main.run(until: Date().addingTimeInterval(settle))
            controller.view.layoutIfNeeded()
        }
        controller.rootView = AnyView(EmptyView())
        controller.view.layoutIfNeeded()
        // UIKit hosting finishes removing views on the next run-loop pass.
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        controller.view.layoutIfNeeded()
        window.isHidden = true
        #else
        let view = NSHostingView(rootView: AnyView(root))
        view.frame = frame
        // In a window, as in an app: view actions (onAppear, onChange(initial:)) need one.
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        // Let deferred onChange(initial:) / onAppear actions run, as an app's run loop would.
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        view.layoutSubtreeIfNeeded()
        if settle > 0 {
            RunLoop.main.run(until: Date().addingTimeInterval(settle))
            view.layoutSubtreeIfNeeded()
        }
        view.rootView = AnyView(EmptyView())
        view.layoutSubtreeIfNeeded()
        window.contentView = nil
        #endif
    }
}

/// A one-element screen spec.
func screenSpec(_ elements: [String: JSONValue], root: String = "root", state: JSONValue = [:]) -> Spec {
    Spec(json: ["root": .string(root), "elements": .object(elements), "state": state])
}

/// Waits until no watcher chain of `session` runs any more, by awaiting the chains themselves: no
/// deadline and no polling, so a main actor that other suites hold for a long time only makes it
/// slower. A chain that commits starts the next run before it ends, so the session has a running
/// chain until its cascade is over. `bound` is checked before each wait (a count of commits or
/// runs the test allows): once it fails, as with a broken cascade limit, the cascade is ended (a
/// new root cancels every chain) and the result is `false`, so a runaway loop fails the test
/// instead of hanging it. Returns whether the cascade ended within `bound`.
@MainActor
func watchersSettle(_ session: FormSession, within bound: () -> Bool = { true }) async -> Bool {
    while let chain = session.watchTasks.values.first {
        guard bound() else {
            session.spec = nil
            return false
        }
        await chain.task.value
    }
    return bound()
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
