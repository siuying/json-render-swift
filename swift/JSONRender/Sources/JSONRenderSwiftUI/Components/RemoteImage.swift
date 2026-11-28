import Foundation
import ImageIO
import OSLog
import SwiftUI
import Synchronization

/// Fetches the bytes of an `Image` `url`. The renderer decodes them (downsampled, with a pixel
/// budget); a thrown error, undecodable data or a load slower than ``timeout`` shows the
/// image's failure state.
///
/// URLs reach the loader only after ``JSONRenderURLPolicy`` allows them (by default: `https`).
/// Install a loader for a view hierarchy with ``SwiftUI/View/jsonRenderImageLoader(_:)``, e.g. to
/// use the app's image cache or add headers:
///
/// ```swift
/// JSONRenderView(session: session)
///     .jsonRenderImageLoader(JSONRenderImageLoader { url in
///         try await imageCache.data(for: url)
///     })
/// ```
///
/// Loaders should honour task cancellation: the load is cancelled when the image leaves the
/// screen or its `url` changes.
public struct JSONRenderImageLoader: Sendable {
    public typealias Load = @Sendable (_ url: URL) async throws -> Data

    let load: Load
    /// How long the renderer waits for one load before showing the failure state.
    public var timeout: Duration

    public init(timeout: Duration = .seconds(20), _ load: @escaping Load) {
        self.load = load
        self.timeout = timeout
    }

    /// Loads with `URLSession.shared` (so responses go through the shared `URLCache`), at most
    /// 10 MB per image, with a 15-second request timeout.
    public static let `default` = urlSession()

    /// Loads with `session`: `GET` requests with `requestTimeout`, refusing non-2xx responses
    /// and bodies over `maxBytes`.
    public static func urlSession(
        _ session: URLSession = .shared,
        maxBytes: Int = 10_000_000,
        requestTimeout: TimeInterval = 15
    ) -> JSONRenderImageLoader {
        JSONRenderImageLoader { url in
            var request = URLRequest(url: url, timeoutInterval: requestTimeout)
            request.setValue("image/*", forHTTPHeaderField: "Accept")
            let (bytes, response) = try await session.bytes(for: request)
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
            return data
        }
    }

    /// Never loads anything: every remote image shows its failure state (for previews,
    /// snapshots and offline modes).
    public static let disabled = JSONRenderImageLoader { _ in throw URLError(.cancelled) }
}

extension EnvironmentValues {
    /// The loader `swiftui-screen` `Image` elements fetch their `url` with (see
    /// ``JSONRenderImageLoader``).
    @Entry public var jsonRenderImageLoader: JSONRenderImageLoader = .default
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
    /// The longest side, in pixels, images are downsampled to.
    static let maxDimension = 2_048

    /// `nil` when ImageIO cannot read `data` or the image is over ``maxPixels``.
    init?(data: Data) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
              width.doubleValue > 0, height.doubleValue > 0,
              width.doubleValue * height.doubleValue <= Double(Self.maxPixels)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: min(Self.maxDimension, max(width.intValue, height.intValue)),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        cgImage = image
    }
}

/// The remote half of `Image`: a placeholder while `source` loads, the image once decoded, and
/// the failure state (the `systemName` symbol, else `photo` on a surface fill) when the URL is
/// refused, the load fails or times out, or the data is not an image.
struct RemoteImage: View {
    /// Longest `url` accepted, in characters.
    static let maxURLLength = 2_048

    let source: String
    let fallbackSymbol: String?
    let contentMode: SwiftUI.ContentMode

    @Environment(\.jsonRenderURLPolicy) private var policy
    @Environment(\.jsonRenderImageLoader) private var loader
    @Environment(\.jsonRenderTheme) private var theme
    @State private var loaded: (source: String, phase: Phase)?

    enum Phase {
        case image(DecodedImage)
        case failed
    }

    var body: some View {
        content
            .task(id: source) { await load() }
    }

    @ViewBuilder private var content: some View {
        switch loaded?.source == source ? loaded?.phase : nil {
        case .image(let image):
            Image(image.cgImage, scale: 1, label: Text(verbatim: ""))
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

    /// The URL to load: at most ``maxURLLength`` characters, and allowed by `policy`.
    static func allowedURL(_ source: String, policy: JSONRenderURLPolicy) -> URL? {
        guard source.count <= maxURLLength, let url = URL(string: source) else {
            Logger.jsonRender.warning("Image url is not a valid URL (or longer than \(maxURLLength) characters)")
            return nil
        }
        return policy.permits(url, from: .image) ? url : nil
    }

    private func load() async {
        if loaded?.source == source { return }
        let source = source
        guard let url = Self.allowedURL(source, policy: policy) else {
            loaded = (source, .failed)
            return
        }
        let image = await Self.fetch(url, with: loader)
        guard !Task.isCancelled else { return }
        loaded = (source, image.map(Phase.image) ?? .failed)
    }

    /// Loads and decodes `url` off the main actor, giving up after the loader's timeout.
    @concurrent
    static func fetch(_ url: URL, with loader: JSONRenderImageLoader) async -> DecodedImage? {
        guard let data = await withDeadline(loader.timeout, { [load = loader.load] in try await load(url) }) else {
            return nil
        }
        return DecodedImage(data: data)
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
