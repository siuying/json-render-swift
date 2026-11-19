import SwiftUI

/// Maps catalog component type names to SwiftUI renderers.
///
/// Start from ``standard`` (forms) or ``screen`` (general screens) and override or add types:
/// ```swift
/// var registry = ComponentRegistry.standard
/// registry.register("Rating") { context in RatingView(context: context) }
/// ```
/// or, scoped to a view hierarchy, use `.jsonRenderComponent("Rating") { … }`.
public struct ComponentRegistry: Sendable {
    public typealias Renderer = @MainActor @Sendable (ComponentContext) -> AnyView

    private var renderers: [String: Renderer]
    /// Declared catalog contracts of the built-in renderers (see ``ComponentContract``).
    private(set) var contracts: [String: ComponentContract] = [:]
    /// Types whose renderer applies the style modifiers itself (e.g. inside a tappable area).
    private(set) var selfStyledTypes: Set<String> = []

    /// Whether the renderer applies the `swiftui-screen` style modifier props (`padding`,
    /// `frame`, `background`, `cornerRadius`, `foreground`, `opacity`, `accessibilityLabel`,
    /// `accessibilityHidden`) to every element, host components included. `true` for
    /// ``screen``, `false` for ``standard`` and a new registry.
    public var appliesStyleModifiers = false

    public init() {
        renderers = [:]
    }

    /// The registered type names.
    public var types: [String] { renderers.keys.sorted() }

    public func renderer(for type: String) -> Renderer? {
        renderers[type]
    }

    /// Registers (or replaces) the renderer for `type`.
    public mutating func register<Content: View>(
        _ type: String,
        @ViewBuilder content: @escaping @MainActor @Sendable (ComponentContext) -> Content
    ) {
        renderers[type] = { AnyView(content($0)) }
        contracts[type] = nil
        selfStyledTypes.remove(type)
    }

    /// Registers a built-in renderer with its declared contract.
    mutating func register<Content: View>(
        _ type: String,
        contract: ComponentContract,
        stylesItself: Bool = false,
        @ViewBuilder content: @escaping @MainActor @Sendable (ComponentContext) -> Content
    ) {
        register(type, content: content)
        contracts[type] = contract
        if stylesItself { selfStyledTypes.insert(type) }
    }

    public mutating func unregister(_ type: String) {
        renderers[type] = nil
        contracts[type] = nil
        selfStyledTypes.remove(type)
    }

    /// A copy with `type` registered.
    public func registering<Content: View>(
        _ type: String,
        @ViewBuilder content: @escaping @MainActor @Sendable (ComponentContext) -> Content
    ) -> ComponentRegistry {
        var copy = self
        copy.register(type, content: content)
        return copy
    }
}
