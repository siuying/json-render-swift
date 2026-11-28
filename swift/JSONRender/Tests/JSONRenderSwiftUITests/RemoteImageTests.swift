import CoreGraphics
import Foundation
import ImageIO
import Synchronization
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import JSONRenderSwiftUI

/// `Image` with a `url`: the URL policy for images, the loader hook and the decode limits.
@Suite("Remote images")
@MainActor
struct RemoteImageTests {
    /// A PNG of `width` × `height` pixels.
    nonisolated static func png(width: Int, height: Int) -> Data {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    /// URLs a loader was called with, from any thread.
    final class Requests: Sendable {
        private let urls = Mutex<[String]>([])
        func append(_ url: URL) { urls.withLock { $0.append(url.absoluteString) } }
        var values: [String] { urls.withLock { $0 } }
    }

    private func decision(_ link: String, _ policy: JSONRenderURLPolicy = .standard) -> JSONRenderURLPolicy.Decision {
        policy.decision(for: URL(string: link)!, from: .image)
    }

    @Test func theStandardPolicyLoadsOnlyHTTPSImages() {
        #expect(decision("https://images.example.com/a.jpg") == .allow)
        #expect(decision("HTTPS://EXAMPLE.COM/A.JPG") == .allow)
        for link in ["http://example.com/a.jpg", "file:///etc/passwd", "data:image/png;base64,AAAA", "javascript:alert(1)",
                     "ftp://example.com/a.jpg", "myapp://image", "https:relative", "relative/a.jpg", "//example.com/a.jpg"] {
            #expect(decision(link) == .reject, "\(link)")
        }
        // Links keep their own schemes.
        #expect(JSONRenderURLPolicy.standard.decision(for: URL(string: "http://example.com")!, from: .markdownLink) == .allow)
    }

    @Test func hostsCanRestrictImagesToHostsOrWidenTheSchemes() {
        let hosts = JSONRenderURLPolicy(allowedImageHosts: ["Example.com"])
        #expect(decision("https://example.com/a.jpg", hosts) == .allow)
        #expect(decision("https://cdn.example.com/a.jpg", hosts) == .allow)
        #expect(decision("https://badexample.com/a.jpg", hosts) == .reject)
        #expect(decision("https://example.com.evil.net/a.jpg", hosts) == .reject)
        #expect(decision("http://example.com/a.jpg", hosts) == .reject)

        let widened = JSONRenderURLPolicy(allowedImageSchemes: ["https", "HTTP"])
        #expect(decision("http://localhost:8080/a.png", widened) == .allow)
        #expect(decision("file:///a.png", widened) == .reject)

        let custom = JSONRenderURLPolicy { url, source in
            source == .image && url.host() == "photos.example" ? .allow : .reject
        }
        #expect(decision("http://photos.example/a.png", custom) == .allow)
        #expect(decision("https://example.com/a.png", custom) == .reject)
    }

    @Test func overlongURLsAreRefused() {
        let long = "https://example.com/" + String(repeating: "a", count: RemoteImage.maxURLLength)
        #expect(RemoteImage.allowedURL(long, policy: .standard) == nil)
        #expect(RemoteImage.allowedURL("https://example.com/a.png", policy: .standard) != nil)
        #expect(RemoteImage.allowedURL("not a url at all %%", policy: .standard) == nil)
        #expect(RemoteImage.allowedURL("javascript:alert(1)", policy: .standard) == nil)
    }

    @Test func fetchDecodesAndDownsamples() async throws {
        let url = URL(string: "https://example.com/a.png")!
        let small = try #require(await RemoteImage.fetch(url, with: JSONRenderImageLoader { _ in Self.png(width: 40, height: 20) }))
        #expect(small.cgImage.width == 40 && small.cgImage.height == 20)

        let large = try #require(await RemoteImage.fetch(url, with: JSONRenderImageLoader { _ in Self.png(width: 4_096, height: 1_024) }))
        #expect(max(large.cgImage.width, large.cgImage.height) == DecodedImage.maxDimension)
    }

    @Test func fetchFailsOnErrorsGarbageAndTimeouts() async {
        let url = URL(string: "https://example.com/a.png")!
        #expect(await RemoteImage.fetch(url, with: .disabled) == nil)
        #expect(await RemoteImage.fetch(url, with: JSONRenderImageLoader { _ in Data("<html>nope</html>".utf8) }) == nil)
        #expect(await RemoteImage.fetch(url, with: JSONRenderImageLoader { _ in Data() }) == nil)

        // A loader that ignores cancellation and never finishes in time.
        let slow = JSONRenderImageLoader(timeout: .milliseconds(100)) { _ in
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline { try? await Task.sleep(for: .milliseconds(10)) }
            return Self.png(width: 4, height: 4)
        }
        // The loader would return a valid image after 5 s; nil means the deadline won.
        #expect(await RemoteImage.fetch(url, with: slow) == nil)
    }

    @Test func imagesOverThePixelBudgetAreRefused() {
        // A PNG header claiming 10 000 × 10 000 pixels is refused before decoding.
        var header = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13])
        header.append(contentsOf: Array("IHDR".utf8))
        header.append(contentsOf: [0, 0, 0x27, 0x10, 0, 0, 0x27, 0x10, 8, 6, 0, 0, 0, 0, 0, 0, 0])
        #expect(DecodedImage(data: header) == nil)
        #expect(DecodedImage(data: Self.png(width: 10, height: 10)) != nil)
    }

    /// Lays `host` out and lets main-actor work (view tasks) run until `done` or about 2 s pass.
    /// The run loop alone does not run it: the test itself occupies the main actor.
    private func settle(_ host: ScreenHosting.Host, until done: () -> Bool) async throws {
        for _ in 0..<100 where !done() {
            host.layout(settle: 0)
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// The mounted `Image` reaches the environment's loader with allowed URLs only.
    @Test func mountedImagesLoadThroughTheEnvironmentLoader() async throws {
        let requests = Requests()
        let loader = JSONRenderImageLoader { url in
            requests.append(url)
            return Self.png(width: 8, height: 8)
        }
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["a", "b", "c", "d", "e"]],
            "a": ["type": "Image", "props": ["url": ["$state": "/photo"], "contentMode": "fill",
                                             "frame": ["maxWidth": 80, "maxHeight": 80], "cornerRadius": "full",
                                             "accessibilityLabel": "Avatar"]],
            "b": ["type": "Image", "props": ["url": "http://example.com/insecure.png", "systemName": "person"]],
            "c": ["type": "Image", "props": ["url": "javascript:alert(1)"]],
            "d": ["type": "Image", "props": ["url": 42, "systemName": "star"]],
            "e": ["type": "Image", "props": ["url": "https://example.com/e.png", "name": "Hero"]],
        ], state: ["photo": "https://example.com/a.png"]))
        let host = ScreenHosting.Host(
            JSONRenderView(session: session)
                .jsonRenderRegistry(.screen)
                .jsonRenderImageLoader(loader)
        )
        try await settle(host) { requests.values.count >= 2 }
        #expect(Set(requests.values) == ["https://example.com/a.png", "https://example.com/e.png"])

        // A new url loads; the old one is not fetched again.
        session.store.set(.string("https://example.com/b.png"), at: "/photo")
        try await settle(host) { requests.values.count >= 3 }
        #expect(requests.values.filter { $0 == "https://example.com/b.png" }.count == 1)
        #expect(requests.values.filter { $0 == "https://example.com/a.png" }.count == 1)
        host.close()
    }

    @Test func hostPoliciesStopImagesBeforeTheLoader() async throws {
        let requests = Requests()
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["tracker", "allowed"]],
            "tracker": ["type": "Image", "props": ["url": "https://tracker.example.net/pixel.png"]],
            "allowed": ["type": "Image", "props": ["url": "https://images.example.com/a.png"]],
        ]))
        let host = ScreenHosting.Host(
            JSONRenderView(session: session)
                .jsonRenderRegistry(.screen)
                .jsonRenderURLPolicy(JSONRenderURLPolicy(allowedImageHosts: ["images.example.com"]))
                .jsonRenderImageLoader(JSONRenderImageLoader { url in
                    requests.append(url)
                    throw URLError(.cancelled)
                })
        )
        try await settle(host) { !requests.values.isEmpty }
        try await Task.sleep(for: .milliseconds(100))
        #expect(requests.values == ["https://images.example.com/a.png"])
        host.close()
    }
}
