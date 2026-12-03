import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// `Image` — `systemName` (SF Symbol), `name` (an image in the app bundle), `url` (a remote
/// image), `contentMode` (fit/fill). Resizable: it scales to the frame it is given.
///
/// `name` is looked up in ``SwiftUI/EnvironmentValues/jsonRenderImageBundle`` and names that
/// look like paths or URLs are refused. `url` goes through ``JSONRenderImagePolicy`` (`https`
/// only by default) and loads with the environment's ``JSONRenderImageLoader`` (see
/// ``RemoteImage``). An element with both `name` and `url` (which validation rejects, but a
/// streamed spec can render) shows `name` and never fetches. A missing asset or failed load
/// falls back to `systemName`, then to a placeholder symbol.
struct ImageComponent: View {
    let context: ComponentContext
    @Environment(\.jsonRenderImageBundle) private var bundle

    private enum ContentMode: String, CaseIterable {
        case fit, fill
    }

    nonisolated static let contract = ComponentContract(props: ["systemName": [], "name": [], "url": [], "contentMode": ContentMode.names])

    /// Whether an element of `type` with `props` shows a remote image (`url` without `name`).
    nonisolated static func loadsRemotely(type: String, props: Props) -> Bool {
        type == "Image" && props.string("url") != nil && props.string("name") == nil
    }

    var body: some View {
        let props = context.props
        let contentMode: SwiftUI.ContentMode = props.enum("contentMode", as: ContentMode.self) == .fill ? .fill : .fit
        let name = props.string("name"), systemName = props.string("systemName")
        if let url = props.string("url"), name == nil {
            RemoteImage(source: url, fallbackSymbol: systemName, contentMode: contentMode)
        } else {
            image(name: name, systemName: systemName)
                .resizable()
                .aspectRatio(contentMode: contentMode)
        }
    }

    private func image(name: String?, systemName: String?) -> Image {
        if let name, BundledImage.exists(name, in: bundle) {
            return Image(name, bundle: bundle)
        }
        if let systemName, SymbolImage.exists(systemName) {
            return Image(systemName: systemName)
        }
        return Image(systemName: "photo")
    }
}

/// An SF Symbol, or a placeholder symbol when the name is unknown (SwiftUI otherwise draws
/// nothing).
struct SymbolImage: View {
    let name: String?

    var body: some View {
        if let name, Self.exists(name) {
            Image(systemName: name)
        } else {
            Image(systemName: "questionmark.square.dashed")
        }
    }

    static func exists(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 200 else { return false }
        #if canImport(UIKit)
        return UIImage(systemName: name) != nil
        #elseif canImport(AppKit)
        return NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil
        #else
        return true
        #endif
    }
}

/// Bundled image lookup that refuses names shaped like paths or URLs.
enum BundledImage {
    /// An asset or bundled image name: no leading `/` or `~`, no `..` segment, no `\` or `:`.
    /// Asset catalog folder namespaces (`Icons/star`) are allowed.
    static func isAllowedName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 200,
              !name.hasPrefix("/"), !name.hasPrefix("~"),
              !name.contains("\\"), !name.contains(":") else { return false }
        return !name.split(separator: "/", omittingEmptySubsequences: false).contains { $0 == ".." || $0.isEmpty }
    }

    static func exists(_ name: String, in bundle: Bundle) -> Bool {
        guard isAllowedName(name) else { return false }
        #if canImport(UIKit)
        return UIImage(named: name, in: bundle, with: nil) != nil
        #elseif canImport(AppKit)
        return bundle.image(forResource: name) != nil
        #else
        return false
        #endif
    }
}

extension EnvironmentValues {
    /// The bundle `swiftui-screen` `Image` elements load named images from. Defaults to the
    /// main bundle.
    @Entry public var jsonRenderImageBundle: Bundle = .main
}

extension View {
    /// Sets the bundle `Image` elements load named images from (for assets in a framework or
    /// package bundle).
    public func jsonRenderImageBundle(_ bundle: Bundle) -> some View {
        environment(\.jsonRenderImageBundle, bundle)
    }
}
