import CoreGraphics
import Foundation
import ImageIO
import Synchronization
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import JSONRenderSwiftUI

/// A PNG of `width` × `height` pixels.
func remoteImagePNG(width: Int, height: Int) -> Data {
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

/// Strings recorded from any thread.
final class SendableLog: Sendable {
    private let entries = Mutex<[String]>([])
    func append(_ entry: String) { entries.withLock { $0.append(entry) } }
    var values: [String] { entries.withLock { $0 } }
}

/// `Image` with a `url`: the image policy, the URL limits, decoding and the limiter.
@Suite("Remote images")
@MainActor
struct RemoteImageTests {
    private func decision(_ link: String, _ policy: JSONRenderImagePolicy = .standard) -> JSONRenderImagePolicy.Decision {
        policy.decision(for: URL(string: link)!)
    }

    private func request(_ url: String = "https://example.com/a.png") -> JSONRenderImageLoader.Request {
        JSONRenderImageLoader.Request(url: URL(string: url)!)
    }

    @Test func theStandardPolicyLoadsOnlyHTTPSImages() {
        #expect(decision("https://images.example.com/a.jpg") == .allow)
        #expect(decision("HTTPS://EXAMPLE.COM/A.JPG") == .allow)
        for link in ["http://example.com/a.jpg", "file:///etc/passwd", "data:image/png;base64,AAAA", "javascript:alert(1)",
                     "ftp://example.com/a.jpg", "myapp://image", "https:relative", "relative/a.jpg", "//example.com/a.jpg"] {
            #expect(decision(link) == .reject, "\(link)")
        }
        #expect(decision("https://example.com/a.png", .none) == .reject)
    }

    @Test func hostsCanRestrictImagesToHostsOrWidenTheSchemes() {
        let hosts = JSONRenderImagePolicy(allowedHosts: ["Example.com"])
        #expect(decision("https://example.com/a.jpg", hosts) == .allow)
        #expect(decision("https://cdn.example.com/a.jpg", hosts) == .allow)
        #expect(decision("https://badexample.com/a.jpg", hosts) == .reject)
        #expect(decision("https://example.com.evil.net/a.jpg", hosts) == .reject)
        #expect(decision("http://example.com/a.jpg", hosts) == .reject)

        let widened = JSONRenderImagePolicy(allowedSchemes: ["https", "HTTP"])
        #expect(decision("http://localhost:8080/a.png", widened) == .allow)
        #expect(decision("file:///a.png", widened) == .reject)

        let custom = JSONRenderImagePolicy { url in url.host() == "photos.example" ? .allow : .reject }
        #expect(decision("http://photos.example/a.png", custom) == .allow)
        #expect(decision("https://example.com/a.png", custom) == .reject)
    }

    /// Equal scheme-based policies share an identity, so recreating one in `body` doesn't reload.
    @Test func policyAndLoaderIdentities() {
        #expect(JSONRenderImagePolicy(allowedHosts: ["a.com", "b.com"]).id == JSONRenderImagePolicy(allowedHosts: ["B.com", "a.com"]).id)
        #expect(JSONRenderImagePolicy().id != JSONRenderImagePolicy(allowedHosts: ["a.com"]).id)
        #expect(JSONRenderImagePolicy(id: "x") { _ in .allow }.id == JSONRenderImagePolicy(id: "x") { _ in .reject }.id)
        #expect(JSONRenderImagePolicy { _ in .allow }.id != JSONRenderImagePolicy { _ in .allow }.id)
        #expect(JSONRenderImageLoader.default.id == JSONRenderImageLoader.urlSession().id)
        #expect(JSONRenderImageLoader.urlSession(maxBytes: 5).id != JSONRenderImageLoader.default.id)
        #expect(JSONRenderImageLoader.disabled.id != JSONRenderImageLoader.default.id)
    }

    /// Link policies never see image URLs, so a closure that routes app links can't be
    /// triggered by rendering an `Image`.
    @Test func linkPoliciesNeverSeeImageURLs() async throws {
        let seen = SendableLog()
        let session = FormSession(spec: screenSpec([
            "root": ["type": "Image", "props": ["url": "myapp://pay?amount=100", "frame": ["maxWidth": 40, "maxHeight": 40]]],
        ]))
        let host = ScreenHosting.Host(
            JSONRenderView(session: session)
                .jsonRenderRegistry(.screen)
                .jsonRenderURLPolicy(JSONRenderURLPolicy { url, _ in
                    seen.append(url.absoluteString)
                    return .handled
                })
                .jsonRenderImageLoader(.disabled)
        )
        for _ in 0..<10 {
            host.layout(settle: 0)
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(seen.values.isEmpty)
        host.close()
    }

    @Test func urlLengthIsBoundInUTF8BytesBeforeAndAfterEncoding() {
        let base = "https://example.com/"
        #expect(RemoteImage.allowedURL(base + String(repeating: "a", count: 2_000), policy: .standard) != nil)
        #expect(RemoteImage.allowedURL(base + String(repeating: "a", count: RemoteImage.maxURLLength), policy: .standard) == nil)
        // 1,100 characters but 2,200 bytes.
        #expect(RemoteImage.allowedURL(base + String(repeating: "é", count: 1_100), policy: .standard) == nil)
        // 700 bytes as written, over 2,048 once each space is percent-encoded.
        let spaces = base + String(repeating: " ", count: 700)
        if let url = URL(string: spaces) {
            #expect(url.absoluteString.utf8.count > RemoteImage.maxURLLength)
        }
        #expect(RemoteImage.allowedURL(spaces, policy: .standard) == nil)
        #expect(RemoteImage.allowedURL("javascript:alert(1)", policy: .standard) == nil)
    }

    @Test func decodesAtTheDisplayedSize() throws {
        let png = remoteImagePNG(width: 4_000, height: 1_000)
        // Fit in 200 × 200 px: the long side becomes 200.
        let fit = try #require(DecodedImage(data: png, target: CGSize(width: 200, height: 200)))
        #expect(fit.cgImage.width == 200 && fit.cgImage.height == 50)
        // Fill 200 × 200 px: the short side must cover 200, so the long side is 800.
        let fill = try #require(DecodedImage(data: png, target: CGSize(width: 200, height: 200), fill: true))
        #expect(fill.cgImage.width == 800 && fill.cgImage.height == 200)
        // Never above 2,048 or the original size.
        let huge = try #require(DecodedImage(data: png, target: CGSize(width: 2_048, height: 2_048), fill: true))
        #expect(huge.cgImage.width == 2_048)
        let small = try #require(DecodedImage(data: remoteImagePNG(width: 40, height: 20), target: CGSize(width: 2_048, height: 2_048)))
        #expect(small.cgImage.width == 40)
        #expect(RemoteImage.bucket(CGSize(width: 96, height: 96), scale: 3) == CGSize(width: 320, height: 320))
        #expect(RemoteImage.bucket(CGSize(width: 0, height: CGFloat.infinity), scale: 2) == CGSize(width: 64, height: 2_048))
    }

    @Test func fetchFailsOnErrorsGarbageAndTimeouts() async {
        #expect(await RemoteImage.fetch(request(), with: .disabled) == nil)
        #expect(await RemoteImage.fetch(request(), with: JSONRenderImageLoader { _ in Data("<html>nope</html>".utf8) }) == nil)
        #expect(await RemoteImage.fetch(request(), with: JSONRenderImageLoader { _ in Data() }) == nil)

        // A loader that ignores cancellation and would return a valid image after 5 s; nil
        // means the deadline won.
        let slow = JSONRenderImageLoader(timeout: .milliseconds(100)) { _ in
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline { try? await Task.sleep(for: .milliseconds(10)) }
            return remoteImagePNG(width: 4, height: 4)
        }
        #expect(await RemoteImage.fetch(request(), with: slow) == nil)
    }

    @Test func imagesOverThePixelBudgetAreRefused() {
        // A PNG header claiming 10 000 × 10 000 pixels is refused before decoding.
        var header = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13])
        header.append(contentsOf: Array("IHDR".utf8))
        header.append(contentsOf: [0, 0, 0x27, 0x10, 0, 0, 0x27, 0x10, 8, 6, 0, 0, 0, 0, 0, 0, 0])
        #expect(DecodedImage(data: header) == nil)
        #expect(DecodedImage(data: remoteImagePNG(width: 10, height: 10)) != nil)
    }

    /// Each decoded image is bounded by the decode size, whatever the source.
    @Test func decodedPixelsAreCapped() throws {
        let image = try #require(DecodedImage(data: remoteImagePNG(width: 6_000, height: 6_000), fill: true))
        #expect(image.cgImage.width <= DecodedImage.maxDimension && image.cgImage.height <= DecodedImage.maxDimension)
        #expect(image.cost <= DecodedImage.maxDimension * DecodedImage.maxDimension * 4)
    }

    @Test func theLimiterBoundsConcurrentLoads() async throws {
        let limiter = ImageLoadLimiter(permits: 2)
        let running = Mutex(0), peak = Mutex(0)
        let loader = JSONRenderImageLoader { _ in
            let now = running.withLock { $0 += 1; return $0 }
            peak.withLock { $0 = max($0, now) }
            try await Task.sleep(for: .milliseconds(30))
            running.withLock { $0 -= 1 }
            return remoteImagePNG(width: 4, height: 4)
        }
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<6 {
                group.addTask {
                    _ = await RemoteImage.fetch(
                        JSONRenderImageLoader.Request(url: URL(string: "https://example.com/\(index).png")!),
                        with: loader, limiter: limiter)
                }
            }
        }
        #expect(peak.withLock { $0 } == 2)
        #expect(limiter.available == 2)

        // A cancelled waiter gives up without taking a permit.
        #expect(await limiter.acquire())
        #expect(await limiter.acquire())
        let waiter = Task { await limiter.acquire() }
        try await Task.sleep(for: .milliseconds(20))
        waiter.cancel()
        #expect(await waiter.value == false)
        limiter.release()
        limiter.release()
        #expect(limiter.available == 2)
    }
}

// MARK: - The built-in transport

/// Serves canned responses to the image session in tests, by URL.
final class ImageStubProtocol: URLProtocol, @unchecked Sendable {
    enum Reply: Sendable {
        case image(Data, declaredLength: Bool)
        case redirect(String)
        case hang
    }

    static let replies = Mutex<[String: Reply]>([:])
    static let requested = SendableLog()
    static let stopped = SendableLog()

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host()?.hasSuffix(".stub") == true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        Self.requested.append(url.absoluteString)
        switch Self.replies.withLock({ $0[url.absoluteString] }) {
        case .image(let data, let declared)?:
            var headers = ["Content-Type": "image/png"]
            if declared { headers["Content-Length"] = "\(data.count)" }
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            // In chunks, as a stream.
            for start in stride(from: 0, to: data.count, by: 1_024) {
                client?.urlProtocol(self, didLoad: data.subdata(in: start..<min(start + 1_024, data.count)))
            }
            client?.urlProtocolDidFinishLoading(self)
        case .redirect(let target)?:
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: target)!), redirectResponse: response)
            // When the redirect is refused, the 302 itself is the response, as from a server.
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        case .hang?:
            break
        case nil:
            let response = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: [:])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {
        Self.stopped.append(request.url!.absoluteString)
    }
}

@Suite("Remote image transport", .serialized)
struct RemoteImageTransportTests {
    static let session: URLSession = {
        let configuration = JSONRenderImageLoader.sessionConfiguration()
        configuration.protocolClasses = [ImageStubProtocol.self]
        return URLSession(configuration: configuration)
    }()

    private func load(
        _ url: String, maxBytes: Int = 10_000_000, permits: @escaping @Sendable (URL) async -> Bool = { _ in true }
    ) async throws -> Data {
        let loader = JSONRenderImageLoader.urlSession(Self.session, maxBytes: maxBytes)
        return try await loader.load(JSONRenderImageLoader.Request(url: URL(string: url)!, permits: permits))
    }

    @Test func theSessionSendsNoCookiesOrCredentials() {
        let configuration = JSONRenderImageLoader.session.configuration
        #expect(configuration.httpCookieStorage == nil)
        #expect(configuration.httpShouldSetCookies == false)
        #expect(configuration.urlCredentialStorage == nil)
        #expect(JSONRenderImageLoader.session !== URLSession.shared)
        #expect(configuration.urlCache != nil && configuration.urlCache !== URLCache.shared)
    }

    @Test func redirectsAreCheckedWithThePolicyBeforeTheyAreFollowed() async throws {
        let png = remoteImagePNG(width: 8, height: 8)
        ImageStubProtocol.replies.withLock {
            $0["https://cdn.stub/ok.png"] = .image(png, declaredLength: true)
            $0["https://evil.stub/secret.png"] = .image(png, declaredLength: true)
            $0["https://cdn.stub/to-ok"] = .redirect("https://cdn.stub/ok.png")
            $0["https://cdn.stub/to-evil"] = .redirect("https://evil.stub/secret.png")
        }
        // The renderer passes the image policy here (on the main actor); a plain check keeps this
        // test independent of main-actor load from other suites.
        let permits: @Sendable (URL) async -> Bool = { url in url.host() == "cdn.stub" }

        #expect(try await load("https://cdn.stub/to-ok", permits: permits) == png)
        let start = ContinuousClock.now
        await #expect(throws: URLError.self) { try await load("https://cdn.stub/to-evil", permits: permits) }
        // Refused at the redirect (the 302 is the final response), not by a timeout.
        #expect(ContinuousClock.now - start < .seconds(10))
        #expect(!ImageStubProtocol.requested.values.contains("https://evil.stub/secret.png"))
    }

    @Test func bodiesOverTheByteLimitAreRefused() async throws {
        let png = remoteImagePNG(width: 64, height: 64)
        #expect(png.count > 200)
        ImageStubProtocol.replies.withLock {
            $0["https://cdn.stub/declared.png"] = .image(png, declaredLength: true)
            $0["https://cdn.stub/streamed.png"] = .image(png, declaredLength: false)
        }
        for url in ["https://cdn.stub/declared.png", "https://cdn.stub/streamed.png"] {
            await #expect(throws: URLError.self, "\(url)") { try await load(url, maxBytes: 200) }
            #expect(try await load(url, maxBytes: png.count) == png, "\(url)")
        }
        await #expect(throws: URLError.self) { try await load("https://cdn.stub/missing.png") }
    }

    @Test func cancellingALoadStopsTheRequest() async throws {
        ImageStubProtocol.replies.withLock { $0["https://cdn.stub/hang.png"] = .hang }
        let task = Task { try await load("https://cdn.stub/hang.png") }
        for _ in 0..<200 where !ImageStubProtocol.requested.values.contains("https://cdn.stub/hang.png") {
            try await Task.sleep(for: .milliseconds(10))
        }
        task.cancel()
        await #expect(throws: (any Error).self) { try await task.value }
        for _ in 0..<200 where !ImageStubProtocol.stopped.values.contains("https://cdn.stub/hang.png") {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(ImageStubProtocol.stopped.values.contains("https://cdn.stub/hang.png"))
    }
}

// MARK: - Mounted images

/// The environment a mounted test changes while images load.
@Observable
@MainActor
final class RemoteImageEnvironment {
    var policy: JSONRenderImagePolicy = .standard
    var loader: JSONRenderImageLoader
    init(loader: JSONRenderImageLoader) { self.loader = loader }
}

/// Phases each remote image reported, by source.
@MainActor
final class RemoteImagePhases {
    var phases: [String: [String]] = [:]
    private(set) lazy var observer = RemoteImageObserver { [weak self] source, phase in
        let name = switch phase {
        case .image: "image"
        case .failed: "failed"
        case nil: "loading"
        }
        self?.phases[source, default: []].append(name)
    }

    func last(_ source: String) -> String? { phases[source]?.last }
}

private struct RemoteImageRoot: View {
    let session: FormSession
    let environment: RemoteImageEnvironment
    let observer: RemoteImageObserver

    var body: some View {
        JSONRenderView(session: session)
            .jsonRenderRegistry(.screen)
            .jsonRenderImagePolicy(environment.policy)
            .jsonRenderImageLoader(environment.loader)
            .environment(\.jsonRenderRemoteImageObserver, observer)
    }
}

@Suite("Mounted remote images", .serialized)
@MainActor
struct MountedRemoteImageTests {
    /// Lays `host` out and lets main-actor work (view tasks) run until `done` or about 4 s pass.
    /// The run loop alone does not run it: the test itself occupies the main actor.
    private func settle(_ host: ScreenHosting.Host, until done: () -> Bool) async throws {
        for _ in 0..<200 where !done() {
            host.layout(settle: 0)
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func mount(_ session: FormSession, _ environment: RemoteImageEnvironment, _ phases: RemoteImagePhases) -> ScreenHosting.Host {
        ScreenHosting.Host(RemoteImageRoot(session: session, environment: environment, observer: phases.observer))
    }

    @Test func imagesLoadThroughTheEnvironmentLoaderWhenAllowed() async throws {
        let requests = SendableLog()
        let environment = RemoteImageEnvironment(loader: JSONRenderImageLoader { request in
            requests.append(request.url.absoluteString)
            return remoteImagePNG(width: 8, height: 8)
        })
        let phases = RemoteImagePhases()
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["a", "b", "c", "d", "e"]],
            "a": ["type": "Image", "props": ["url": ["$state": "/photo"], "contentMode": "fill",
                                             "frame": ["maxWidth": 80, "maxHeight": 80], "cornerRadius": "full"]],
            "b": ["type": "Image", "props": ["url": "http://example.com/insecure.png", "systemName": "person"]],
            "c": ["type": "Image", "props": ["url": "javascript:alert(1)"]],
            "d": ["type": "Image", "props": ["url": 42, "systemName": "star"]],
            // name with url: the bundled image (or fallback) shows and nothing is fetched.
            "e": ["type": "Image", "props": ["url": "https://example.com/e.png", "name": "Hero", "systemName": "star"]],
        ], state: ["photo": "https://example.com/a.png"]))
        let host = mount(session, environment, phases)
        try await settle(host) { phases.last("https://example.com/a.png") == "image" && phases.last("javascript:alert(1)") == "failed" }
        #expect(phases.last("https://example.com/a.png") == "image")
        #expect(phases.last("http://example.com/insecure.png") == "failed")
        #expect(phases.last("javascript:alert(1)") == "failed")
        #expect(phases.phases["https://example.com/e.png"] == nil)
        #expect(requests.values == ["https://example.com/a.png"])

        // A new url loads; the old one is not fetched again.
        session.store.set(.string("https://example.com/b.png"), at: "/photo")
        try await settle(host) { phases.last("https://example.com/b.png") == "image" }
        #expect(requests.values == ["https://example.com/a.png", "https://example.com/b.png"])
        host.close()
    }

    /// With nothing offered (a fixed-size host), an image with an `aspectRatio` is the same
    /// size while it loads, once it loads and when it fails: the box doesn't take the ideal size
    /// of whichever phase shows.
    @Test func anUnconstrainedRatioBoxKeepsItsSizeThroughEveryPhase() async throws {
        let environment = RemoteImageEnvironment(loader: JSONRenderImageLoader { request in
            guard request.url.lastPathComponent == "wide.png" else { throw URLError(.fileDoesNotExist) }
            return remoteImagePNG(width: 300, height: 40)
        })
        let phases = RemoteImagePhases()
        final class Sizes { var values: [CGSize] = [] }
        let sizes = Sizes()
        let session = FormSession(spec: screenSpec(
            ["root": ["type": "Image", "props": ["url": ["$state": "/photo"], "systemName": "person.crop.circle.fill",
                                                "contentMode": "fill", "aspectRatio": 2]]],
            state: ["photo": "https://images.example.com/wide.png"]
        ))
        let host = ScreenHosting.Host(
            RemoteImageRoot(session: session, environment: environment, observer: phases.observer)
                .fixedSize()
                .onGeometryChange(for: CGSize.self) { $0.size } action: { sizes.values.append($0) }
        )
        defer { host.close() }
        host.layout()
        let loading = try #require(sizes.values.last)
        try await settle(host) { phases.last("https://images.example.com/wide.png") == "image" }
        #expect(phases.last("https://images.example.com/wide.png") == "image")
        let loaded = try #require(sizes.values.last)

        session.store.set("https://images.example.com/missing.png", at: "/photo")
        try await settle(host) { phases.last("https://images.example.com/missing.png") == "failed" }
        #expect(phases.last("https://images.example.com/missing.png") == "failed")
        let failed = try #require(sizes.values.last)

        let expected = CGSize(width: AspectRatioLayout.unconstrainedWidth, height: AspectRatioLayout.unconstrainedWidth / 2)
        #expect(loading == expected)
        #expect(loaded == expected)
        #expect(failed == expected)
    }

    /// The profile fixture's avatar loads from the checked-in asset through an injected loader.
    @Test func theProfileFixtureLoadsItsAvatar() async throws {
        let asset = try Data(contentsOf: Fixtures.root.deletingLastPathComponent().appendingPathComponent("assets/avatar.png"))
        let requests = SendableLog()
        let environment = RemoteImageEnvironment(loader: JSONRenderImageLoader { request in
            requests.append(request.url.absoluteString)
            guard request.url.lastPathComponent == "avatar.png" else { throw URLError(.fileDoesNotExist) }
            return asset
        })
        let phases = RemoteImagePhases()
        let json = try Fixtures.json("screens/profile.json")
        let avatar = try #require(json["state"]?["user"]?["avatarURL"]?.stringValue)
        let session = FormSession(spec: Spec(json: json))
        let host = mount(session, environment, phases)
        try await settle(host) { phases.last(avatar) == "image" || phases.last(avatar) == "failed" }
        #expect(phases.last(avatar) == "image")
        #expect(requests.values == [avatar])
        host.close()
    }

    /// Changing the policy while a load runs cancels it and shows the fallback. (Headless tests
    /// get no accessibility tree; `NavigationUITests.testRefusedRemoteImagesShowTheirLabelledFallback`
    /// checks the fallback's label in the demo app.)
    @Test func changingThePolicyDuringALoadCancelsItAndShowsTheFallback() async throws {
        let events = SendableLog()
        let environment = RemoteImageEnvironment(loader: JSONRenderImageLoader(id: "slow") { _ in
            events.append("start")
            do {
                try await Task.sleep(for: .seconds(30))
            } catch {
                events.append("cancelled")
                throw error
            }
            return remoteImagePNG(width: 8, height: 8)
        })
        let phases = RemoteImagePhases()
        let url = "https://images.example.com/avatar.png"
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["title", "avatar"]],
            "title": ["type": "Text", "props": ["content": "Profile"]],
            "avatar": ["type": "Image", "props": ["url": .string(url), "systemName": "person.crop.circle.fill",
                                                  "frame": ["maxWidth": 96, "maxHeight": 96], "accessibilityLabel": "Avatar"]],
        ]))
        let host = mount(session, environment, phases)
        try await settle(host) { events.values.contains("start") }
        #expect(events.values == ["start"])

        environment.policy = JSONRenderImagePolicy(allowedHosts: ["cdn.example.com"])
        try await settle(host) { phases.last(url) == "failed" && events.values.contains("cancelled") }
        #expect(phases.last(url) == "failed")
        #expect(events.values == ["start", "cancelled"])

        // Allowed again: a fresh load starts for the new identity.
        environment.policy = .standard
        try await settle(host) { events.values.count >= 3 }
        #expect(events.values.last == "start")
        host.close()
    }

    /// A loader that serves `first` once and then fails, counting its calls.
    private func onceLoader(_ first: Data, calls: SendableLog) -> JSONRenderImageLoader {
        JSONRenderImageLoader(id: "once") { request in
            calls.append(request.url.absoluteString)
            guard calls.values.count == 1 else { throw URLError(.notConnectedToInternet) }
            return first
        }
    }

    private func modeSpec(_ url: String) -> Spec {
        screenSpec([
            "root": ["type": "Image", "props": ["url": .string(url), "contentMode": ["$state": "/mode"],
                                                "frame": ["maxWidth": 80, "maxHeight": 40]]],
        ], state: ["mode": "fit"])
    }

    /// A new decode size reuses the kept source bytes: no second load, and the image updates.
    @Test func resizingDecodesKeptBytesAgain() async throws {
        let calls = SendableLog()
        let environment = RemoteImageEnvironment(loader: onceLoader(remoteImagePNG(width: 300, height: 100), calls: calls))
        let phases = RemoteImagePhases()
        let url = "https://example.com/kept.png"
        let session = FormSession(spec: modeSpec(url))
        let host = mount(session, environment, phases)
        try await settle(host) { phases.last(url) == "image" }
        session.store.set(.string("fill"), at: "/mode")
        try await settle(host) { phases.phases[url]?.count == 2 }
        #expect(phases.phases[url] == ["image", "image"])
        #expect(calls.values.count == 1)
        host.close()
    }

    /// A source too large to keep is loaded again for a new size; when that load fails, the
    /// image already shown stays instead of the failure state.
    @Test func aFailedResizeKeepsTheLastGoodImage() async throws {
        // Random pixels barely compress, so this PNG is over the kept-bytes limit.
        let side = 1_300
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        var generator = SystemRandomNumberGenerator()
        for index in pixels.indices { pixels[index] = UInt8.random(in: 0...255, using: &generator) }
        let context = try #require(CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        CGImageDestinationFinalize(destination)
        let large = data as Data
        try #require(large.count > RemoteImage.maxKeptBytes)

        let calls = SendableLog()
        let environment = RemoteImageEnvironment(loader: onceLoader(large, calls: calls))
        let phases = RemoteImagePhases()
        let url = "https://example.com/large.png"
        let session = FormSession(spec: modeSpec(url))
        let host = mount(session, environment, phases)
        try await settle(host) { phases.last(url) == "image" }
        let loadsBefore = calls.values.count
        session.store.set(.string("fill"), at: "/mode")
        try await settle(host) { calls.values.count > loadsBefore }
        // Let the failed reload finish. (The laid-out size can also change once the image
        // shows, which reloads too; every reload after the first fails.)
        for _ in 0..<10 {
            host.layout(settle: 0)
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(calls.values.count >= 2)
        #expect(phases.phases[url] == ["image"])
        host.close()
    }

    /// Tightening the policy after an image loaded hides it: nothing decoded under the old policy
    /// is shown again.
    @Test func tighteningThePolicyHidesALoadedImage() async throws {
        let environment = RemoteImageEnvironment(loader: JSONRenderImageLoader(id: "ok") { _ in remoteImagePNG(width: 8, height: 8) })
        let phases = RemoteImagePhases()
        let url = "https://cdn.example.com/a.png"
        let session = FormSession(spec: screenSpec([
            "root": ["type": "Image", "props": ["url": .string(url), "frame": ["maxWidth": 40, "maxHeight": 40]]],
        ]))
        let host = mount(session, environment, phases)
        try await settle(host) { phases.last(url) == "image" }
        environment.policy = JSONRenderImagePolicy(allowedHosts: ["images.example.com"])
        try await settle(host) { phases.last(url) == "failed" }
        #expect(phases.phases[url] == ["image", "loading", "failed"])
        host.close()
    }

    /// Nothing decoded is shared between views: a new view asks the loader again, even with the
    /// same loader id (an authenticated loader may now answer for another account).
    @Test func decodedImagesAreNotSharedBetweenViews() async throws {
        let calls = SendableLog()
        let loader = JSONRenderImageLoader(id: "account") { request in
            calls.append(request.url.absoluteString)
            return remoteImagePNG(width: 8, height: 8)
        }
        let url = "https://example.com/me/avatar.png"
        for round in 1...2 {
            let phases = RemoteImagePhases()
            let session = FormSession(spec: screenSpec([
                "root": ["type": "Image", "props": ["url": .string(url), "frame": ["maxWidth": 40, "maxHeight": 40]]],
            ]))
            let host = mount(session, RemoteImageEnvironment(loader: loader), phases)
            try await settle(host) { phases.last(url) == "image" }
            #expect(calls.values.count == round)
            host.close()
        }
    }

    /// Changing the loader while the URL stays the same loads again with the new loader.
    @Test func changingTheLoaderReloads() async throws {
        let environment = RemoteImageEnvironment(loader: .disabled)
        let phases = RemoteImagePhases()
        let url = "https://example.com/same.png"
        let session = FormSession(spec: screenSpec([
            "root": ["type": "Image", "props": ["url": .string(url), "frame": ["maxWidth": 40, "maxHeight": 40]]],
        ]))
        let host = mount(session, environment, phases)
        try await settle(host) { phases.last(url) == "failed" }
        #expect(phases.last(url) == "failed")
        environment.loader = JSONRenderImageLoader(id: "working") { _ in remoteImagePNG(width: 8, height: 8) }
        try await settle(host) { phases.last(url) == "image" }
        #expect(phases.phases[url]?.suffix(2) == ["loading", "image"])
        host.close()
    }
}
