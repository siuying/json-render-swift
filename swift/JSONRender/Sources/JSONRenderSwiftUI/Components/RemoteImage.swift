import Foundation
import ImageIO
import OSLog
import SwiftUI
import Synchronization

/// Fetches the bytes of an `Image` `url`. The renderer decodes them at the size the image is
/// shown (with a pixel budget); a thrown error, undecodable data or a load slower than
/// ``timeout`` shows the image's failure state.
///
/// URLs reach the loader only after ``JSONRenderImagePolicy`` allows them (by default:
/// `https`). Install a loader for a view hierarchy with
/// ``SwiftUI/View/jsonRenderImageLoader(_:)``, e.g. to use the app's image cache, or to send
/// credentials to your own image server (the built-in loader never sends cookies or
/// credentials):
///
/// ```swift
/// static let imageLoader = JSONRenderImageLoader(id: "app-cache") { request in
///     try await imageCache.data(for: request.url)
/// }
/// ```
///
/// A loader that follows redirects itself should check each destination with
/// ``Request/permits(_:)``. Loaders should honour task cancellation: the load is cancelled when
/// the image leaves the screen or its `url`, policy or loader changes.
public struct JSONRenderImageLoader: Sendable {
    /// One image to load.
    public struct Request: Sendable {
        /// The URL the policy allowed.
        public let url: URL
        let check: @Sendable (URL) async -> Bool

        public init(url: URL, permits: @escaping @Sendable (URL) async -> Bool = { _ in true }) {
            self.url = url
            check = permits
        }

        /// Whether the environment's ``JSONRenderImagePolicy`` allows `url`, e.g. a redirect
        /// destination.
        public func permits(_ url: URL) async -> Bool {
            await check(url)
        }
    }

    public typealias Load = @Sendable (_ request: Request) async throws -> Data

    let load: Load
    /// Identity of the loader's behaviour: an image loads again when it changes.
    let id: String
    /// How long the renderer waits for one load before showing the failure state.
    public let timeout: Duration

    /// A loader with `load`. Images load again when `id` changes, so give a loader you create
    /// in a view's `body` a stable `id` (or store the loader); by default every instance is new.
    public init(id: String = UUID().uuidString, timeout: Duration = .seconds(20), _ load: @escaping Load) {
        self.load = load
        self.id = id
        self.timeout = timeout
    }

    /// Loads with ``session``, at most 10 MB per image, with a 15-second request timeout.
    public static let `default` = urlSession()

    /// The session of the built-in loader: no cookies, no credential storage, its own memory
    /// cache (20 MB), separate from `URLSession.shared`.
    public static let session = URLSession(configuration: sessionConfiguration())

    /// The configuration of ``session``.
    static func sessionConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCredentialStorage = nil
        configuration.urlCache = URLCache(memoryCapacity: 20_000_000, diskCapacity: 0)
        configuration.requestCachePolicy = .useProtocolCachePolicy
        configuration.httpMaximumConnectionsPerHost = 4
        return configuration
    }

    /// Loads with `session`: `GET` requests with `requestTimeout`, refusing non-2xx responses
    /// and bodies over `maxBytes`. Every redirect is checked with the image policy before it is
    /// followed, and authentication challenges other than server trust are refused, so no
    /// credentials are sent.
    public static func urlSession(
        _ session: URLSession = JSONRenderImageLoader.session,
        maxBytes: Int = 10_000_000,
        requestTimeout: TimeInterval = 15
    ) -> JSONRenderImageLoader {
        let id = session === JSONRenderImageLoader.session && maxBytes == 10_000_000 && requestTimeout == 15
            ? "default"
            : "urlSession:\(ObjectIdentifier(session).hashValue)|\(maxBytes)|\(requestTimeout)"
        return JSONRenderImageLoader(id: id) { request in
            var urlRequest = URLRequest(url: request.url, timeoutInterval: requestTimeout)
            urlRequest.setValue("image/*", forHTTPHeaderField: "Accept")
            let delegate = ImageTaskDelegate(permits: request.check)
            let (bytes, response) = try await session.bytes(for: urlRequest, delegate: delegate)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw URLError(.badServerResponse)
            }
            if response.expectedContentLength > Int64(maxBytes) { throw URLError(.dataLengthExceedsMaximum) }
            var data = Data()
            data.reserveCapacity(Int(max(min(response.expectedContentLength, Int64(maxBytes)), 0)))
            for try await byte in bytes {
                data.append(byte)
                if data.count > maxBytes { throw URLError(.dataLengthExceedsMaximum) }
            }
            try Task.checkCancellation()
            return data
        }
    }

    /// Never loads anything: every remote image shows its failure state (for previews,
    /// snapshots and offline modes).
    public static let disabled = JSONRenderImageLoader(id: "disabled") { _ in throw URLError(.cancelled) }
}

/// Re-applies the image policy to redirects and never answers credential challenges.
final class ImageTaskDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let permits: @Sendable (URL) async -> Bool

    init(permits: @escaping @Sendable (URL) async -> Bool) {
        self.permits = permits
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
    ) async -> URLRequest? {
        guard let url = request.url, await permits(url) else { return nil }
        return request
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            return (.performDefaultHandling, nil)
        }
        return (.rejectProtectionSpace, nil)
    }
}

extension EnvironmentValues {
    /// The loader `swiftui-screen` `Image` elements fetch their `url` with (see
    /// ``JSONRenderImageLoader``).
    @Entry public var jsonRenderImageLoader: JSONRenderImageLoader = .default

    /// Test hook: told each remote image's source and phase whenever it changes.
    @Entry var jsonRenderRemoteImageObserver: RemoteImageObserver? = nil
}

/// Told each remote image's source and phase whenever it changes (tests).
final class RemoteImageObserver: Sendable {
    let changed: @MainActor @Sendable (String, RemoteImage.Phase?) -> Void

    init(_ changed: @escaping @MainActor @Sendable (String, RemoteImage.Phase?) -> Void) {
        self.changed = changed
    }
}

extension View {
    /// Sets the loader `Image` elements fetch remote images with.
    public func jsonRenderImageLoader(_ loader: JSONRenderImageLoader) -> some View {
        environment(\.jsonRenderImageLoader, loader)
    }
}

/// A decoded image, downsampled for display. CGImage is immutable, so it is safe to hand
/// across actors.
struct DecodedImage: @unchecked Sendable {
    let cgImage: CGImage

    /// Images with more pixels than this (width × height, read from the header) are refused
    /// before decoding.
    static let maxPixels = 40_000_000
    /// The longest side, in pixels, images are downsampled to at most.
    static let maxDimension = 2_048

    /// Decodes `data` at the size that covers `target` pixels for the content mode (never
    /// larger than the image or ``maxDimension``). `nil` when ImageIO cannot read `data` or the
    /// image is over ``maxPixels``.
    init?(data: Data, target: CGSize = CGSize(width: maxDimension, height: maxDimension), fill: Bool = false) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let widthNumber = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let heightNumber = properties[kCGImagePropertyPixelHeight] as? NSNumber
        else { return nil }
        var width = widthNumber.doubleValue, height = heightNumber.doubleValue
        guard width > 0, height > 0, width * height <= Double(Self.maxPixels) else { return nil }
        // EXIF orientations 5-8 swap the sides of the displayed image.
        if let orientation = properties[kCGImagePropertyOrientation] as? NSNumber, orientation.intValue >= 5 {
            swap(&width, &height)
        }
        let scaleX = max(target.width, 1) / width, scaleY = max(target.height, 1) / height
        let scale = fill ? max(scaleX, scaleY) : min(scaleX, scaleY)
        let longest = max(width, height)
        let maxPixelSize = Int(min((longest * scale).rounded(.up), longest, Double(Self.maxDimension)))
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(maxPixelSize, 1),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        cgImage = image
    }

    /// Bytes the decoded bitmap takes (at most about 16 MB: 2,048 × 2,048 pixels × 4 bytes).
    var cost: Int { cgImage.bytesPerRow * cgImage.height }
}

/// Bounds how many remote images load and decode at the same time, across all views.
final class ImageLoadLimiter: Sendable {
    static let shared = ImageLoadLimiter(permits: 4)

    private struct State {
        var available: Int
        var next: UInt64 = 0
        var waiting: [UInt64] = []
        var continuations: [UInt64: CheckedContinuation<Bool, Never>] = [:]
        /// Acquires cancelled before they started waiting.
        var cancelled: Set<UInt64> = []
        /// Acquires that have not been granted or refused yet.
        var pending: Set<UInt64> = []
    }

    private let state: Mutex<State>

    init(permits: Int) {
        state = Mutex(State(available: max(permits, 1)))
    }

    /// Waits for a permit; `false` when the task is cancelled first. Call ``release()`` after a
    /// `true`.
    func acquire() async -> Bool {
        let id = state.withLock { state -> UInt64 in
            state.next += 1
            state.pending.insert(state.next)
            return state.next
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let ready = state.withLock { state -> Bool? in
                    if state.cancelled.remove(id) != nil {
                        state.pending.remove(id)
                        return false
                    }
                    if state.available > 0 {
                        state.available -= 1
                        state.pending.remove(id)
                        return true
                    }
                    state.waiting.append(id)
                    state.continuations[id] = continuation
                    return nil
                }
                if let ready { continuation.resume(returning: ready) }
            }
        } onCancel: {
            let continuation = state.withLock { state -> CheckedContinuation<Bool, Never>? in
                if let continuation = state.continuations.removeValue(forKey: id) {
                    state.waiting.removeAll { $0 == id }
                    state.pending.remove(id)
                    return continuation
                }
                if state.pending.contains(id) { state.cancelled.insert(id) }
                return nil
            }
            continuation?.resume(returning: false)
        }
    }

    func release() {
        let next = state.withLock { state -> CheckedContinuation<Bool, Never>? in
            guard !state.waiting.isEmpty else {
                state.available += 1
                return nil
            }
            let id = state.waiting.removeFirst()
            state.pending.remove(id)
            return state.continuations.removeValue(forKey: id)
        }
        next?.resume(returning: true)
    }

    /// Permits free right now (for tests).
    var available: Int { state.withLock { $0.available } }
}

/// The remote half of `Image`: a placeholder while `source` loads, the image once decoded, and
/// the failure state (the `systemName` symbol, else `photo` on a surface fill) when the URL is
/// refused, the load fails or times out, or the data is not an image.
///
/// A load is identified by the URL, the image policy and the loader (its id and timeout): when
/// any of them changes, the running load is cancelled and the previous result is no longer
/// shown. The laid-out size decides the decode size. A new size decodes again from the image's
/// bytes when they were kept (up to ``maxKeptBytes``), or else loads them again; the current
/// image stays meanwhile, and stays if that fails.
///
/// There is no shared cache of decoded images: what a loader returns depends on the policy and
/// on whatever authorization it uses, so pixels are kept only by the view that loaded them.
struct RemoteImage: View {
    /// Longest `url` accepted, in UTF-8 bytes (before and after percent-encoding).
    static let maxURLLength = 2_048
    /// Largest source an image keeps to decode again at a new size without loading it again.
    static let maxKeptBytes = 4_000_000

    let source: String
    let fallbackSymbol: String?
    let contentMode: SwiftUI.ContentMode

    @Environment(\.jsonRenderImagePolicy) private var policy
    @Environment(\.jsonRenderImageLoader) private var loader
    @Environment(\.jsonRenderTheme) private var theme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.jsonRenderRemoteImageObserver) private var observer
    @State private var size: CGSize?
    @State private var loaded: Loaded?

    enum Phase: Sendable {
        case image(DecodedImage)
        case failed
    }

    struct Identity: Hashable {
        let source: String
        let policy: String
        let loader: String
    }

    struct LoadKey: Hashable {
        let identity: Identity
        /// Target size in pixels, rounded up to 64; `nil` before layout.
        let target: CGSize?
        let fill: Bool

        func hash(into hasher: inout Hasher) {
            hasher.combine(identity)
            hasher.combine(target?.width)
            hasher.combine(target?.height)
            hasher.combine(fill)
        }
    }

    private struct Loaded {
        let key: LoadKey
        let phase: Phase
        /// The source bytes of a loaded image, when at most ``maxKeptBytes``.
        let data: Data?
    }

    private var identity: Identity {
        Identity(source: source, policy: policy.id, loader: "\(loader.id)|\(loader.timeout)")
    }

    private var loadKey: LoadKey {
        LoadKey(identity: identity, target: size.map { Self.bucket($0, scale: displayScale) }, fill: contentMode == .fill)
    }

    /// `size` points at `scale`, rounded up to multiples of 64 pixels, at least 64 and at most
    /// ``DecodedImage/maxDimension`` per side.
    static func bucket(_ size: CGSize, scale: CGFloat) -> CGSize {
        func side(_ points: CGFloat) -> CGFloat {
            let pixels = points.isFinite ? max(points * max(scale, 1), 1) : CGFloat(DecodedImage.maxDimension)
            return min(max((pixels / 64).rounded(.up) * 64, 64), CGFloat(DecodedImage.maxDimension))
        }
        return CGSize(width: side(size.width), height: side(size.height))
    }

    var body: some View {
        content
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            // The key is captured when the task is created, so it always matches the task's id.
            .task(id: loadKey) { [key = loadKey] in await load(key) }
    }

    @ViewBuilder private var content: some View {
        switch loaded?.key.identity == identity ? loaded?.phase : nil {
        case .image(let image):
            Image(image.cgImage, scale: displayScale, label: Text(verbatim: ""))
                .resizable()
                .aspectRatio(contentMode: contentMode)
        case .failed:
            if let fallbackSymbol, SymbolImage.exists(fallbackSymbol) {
                Image(systemName: fallbackSymbol)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                theme.colors[.surface]
                    .overlay {
                        Image(systemName: "photo")
                            .imageScale(.large)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement()
                    .accessibilityAddTraits(.isImage)
            }
        case nil:
            theme.colors[.surfaceSecondary]
                .overlay { ProgressView() }
                .accessibilityElement()
                .accessibilityAddTraits(.isImage)
        }
    }

    /// The URL to load: at most ``maxURLLength`` UTF-8 bytes as written and once encoded, and
    /// allowed by `policy`.
    static func allowedURL(_ source: String, policy: JSONRenderImagePolicy) -> URL? {
        guard source.utf8.count <= maxURLLength, let url = URL(string: source),
              url.absoluteString.utf8.count <= maxURLLength else {
            Logger.jsonRender.warning("Image url is not a valid URL (or longer than \(maxURLLength) bytes)")
            return nil
        }
        return policy.permits(url) ? url : nil
    }

    private func load(_ key: LoadKey) async {
        if let loaded, loaded.key.identity != key.identity {
            // A new URL, policy or loader: never show the previous result.
            self.loaded = nil
            observer?.changed(source, nil)
        }
        guard let target = key.target else { return }
        if let loaded, loaded.key == key { return }
        if let loaded, case .image(let current) = loaded.phase {
            // Same image at a new size or content mode: decode again, keeping the current image
            // (and keeping it if this fails).
            let image: (image: DecodedImage, data: Data)?
            if let data = loaded.data {
                image = await Self.decode(data, target: target, fill: key.fill).map { ($0, data) }
            } else if let request = request(for: key) {
                image = await Self.fetch(request, with: loader, target: target, fill: key.fill)
            } else {
                image = nil
            }
            guard !Task.isCancelled else { return }
            if let image {
                finish(key, .image(image.image), data: image.data)
            } else {
                self.loaded = Loaded(key: key, phase: .image(current), data: loaded.data)
            }
            return
        }
        // A failed image doesn't retry for a new size.
        if let loaded, case .failed = loaded.phase { return }
        guard let request = request(for: key) else {
            finish(key, .failed, data: nil)
            return
        }
        let image = await Self.fetch(request, with: loader, target: target, fill: key.fill)
        guard !Task.isCancelled else { return }
        if let image {
            finish(key, .image(image.image), data: image.data)
        } else {
            finish(key, .failed, data: nil)
        }
    }

    /// The request for `key`'s URL, when the policy allows it; redirects are checked with the
    /// same policy.
    private func request(for key: LoadKey) -> JSONRenderImageLoader.Request? {
        let policy = policy
        guard let url = Self.allowedURL(key.identity.source, policy: policy) else { return nil }
        return JSONRenderImageLoader.Request(url: url) { redirect in
            await MainActor.run { policy.permits(redirect) }
        }
    }

    private func finish(_ key: LoadKey, _ phase: Phase, data: Data?) {
        loaded = Loaded(key: key, phase: phase, data: data.flatMap { $0.count <= Self.maxKeptBytes ? $0 : nil })
        observer?.changed(key.identity.source, phase)
    }

    /// Loads and decodes off the main actor, at most ``ImageLoadLimiter`` loads at a time,
    /// giving up after the loader's timeout. Returns the image and its source bytes.
    @concurrent
    static func fetch(
        _ request: JSONRenderImageLoader.Request,
        with loader: JSONRenderImageLoader,
        target: CGSize = CGSize(width: DecodedImage.maxDimension, height: DecodedImage.maxDimension),
        fill: Bool = false,
        limiter: ImageLoadLimiter = .shared
    ) async -> (image: DecodedImage, data: Data)? {
        guard await limiter.acquire() else { return nil }
        defer { limiter.release() }
        guard !Task.isCancelled,
              let data = await withDeadline(loader.timeout, { [load = loader.load] in try await load(request) }),
              !Task.isCancelled,
              let image = DecodedImage(data: data, target: target, fill: fill)
        else { return nil }
        return (image, data)
    }

    /// Decodes kept bytes at a new size off the main actor, sharing the limiter with loads.
    @concurrent
    static func decode(
        _ data: Data, target: CGSize, fill: Bool, limiter: ImageLoadLimiter = .shared
    ) async -> DecodedImage? {
        guard await limiter.acquire() else { return nil }
        defer { limiter.release() }
        guard !Task.isCancelled else { return nil }
        return DecodedImage(data: data, target: target, fill: fill)
    }

    /// Runs `operation`, giving up after `timeout` (or on cancellation) without waiting for an
    /// operation that ignores cancellation; such an operation finishes detached.
    static func withDeadline(_ timeout: Duration, _ operation: @escaping @Sendable () async throws -> Data) async -> Data? {
        let once = Once()
        let work = Task { once.resume(try? await operation()) }
        let timer = Task {
            try? await Task.sleep(for: timeout)
            once.resume(nil)
        }
        return await withTaskCancellationHandler {
            let result = await once.value()
            work.cancel()
            timer.cancel()
            return result
        } onCancel: {
            once.resume(nil)
        }
    }

    /// A value delivered at most once, awaitable once.
    private final class Once: Sendable {
        private struct State {
            var value: Data??
            var waiter: CheckedContinuation<Data?, Never>?
        }

        private let state = Mutex(State())

        func resume(_ data: Data?) {
            let waiter = state.withLock { state -> CheckedContinuation<Data?, Never>? in
                guard state.value == nil else { return nil }
                state.value = .some(data)
                defer { state.waiter = nil }
                return state.waiter
            }
            waiter?.resume(returning: data)
        }

        func value() async -> Data? {
            await withCheckedContinuation { continuation in
                let ready = state.withLock { state -> Data?? in
                    if let value = state.value { return value }
                    state.waiter = continuation
                    return nil
                }
                if let ready { continuation.resume(returning: ready) }
            }
        }
    }
}
