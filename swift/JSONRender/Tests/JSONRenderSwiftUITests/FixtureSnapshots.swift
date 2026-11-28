import Foundation
import SwiftUI
import Testing
@testable import JSONRenderSwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Writes a PNG of every screen fixture to `$JSONRENDER_SNAPSHOT_DIR` for looking at them
/// (opt-in: skipped unless the variable is set). Not an assertion of pixels.
@Suite("Fixture snapshots", .enabled(if: ProcessInfo.processInfo.environment["JSONRENDER_SNAPSHOT_DIR"] != nil))
@MainActor
struct FixtureSnapshots {
    @Test(arguments: ScreenRenderingTests.files)
    func snapshot(_ path: String) throws {
        let directory = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["JSONRENDER_SNAPSHOT_DIR"]))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let session = FormSession(spec: Spec(json: try Fixtures.json(path)))
        let view = JSONRenderView(session: session).jsonRenderRegistry(.screen)
        // A spec that brings its own navigation is not wrapped in another.
        let root = ScreenHosting.bringsNavigation(session) ? AnyView(view) : AnyView(NavigationStack { view })
        let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        #if canImport(UIKit)
        let platform = "ios"
        #else
        let platform = "macos"
        #endif
        try write(root, to: directory.appendingPathComponent("\(name)-\(platform).png"))
    }

    private func write(_ root: some View, to url: URL) throws {
        let frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        #if canImport(UIKit)
        let controller = UIHostingController(rootView: root)
        // A window in the runner's scene renders; a scene-less one stays blank.
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: frame)
        window.frame = frame
        window.rootViewController = controller
        window.isHidden = false
        controller.view.frame = frame
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        controller.view.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(bounds: frame).image { context in
            if !controller.view.drawHierarchy(in: frame, afterScreenUpdates: true) {
                controller.view.layer.render(in: context.cgContext)
            }
        }
        try #require(image.pngData()).write(to: url)
        window.isHidden = true
        #else
        let view = NSHostingView(rootView: root)
        // Keep the phone-sized frame: by default the view (and its window) take the content's
        // ideal size.
        view.sizingOptions = []
        view.frame = frame
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        window.orderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        view.layoutSubtreeIfNeeded()
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        try #require(rep.representation(using: .png, properties: [:])).write(to: url)
        window.orderOut(nil)
        #endif
    }
}
