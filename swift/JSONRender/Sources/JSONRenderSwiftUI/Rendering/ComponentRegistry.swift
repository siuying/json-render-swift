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
    /// Registered types that never render their `children`.
    private(set) var childlessTypes: Set<String> = []

    /// Whether the renderer applies the `swiftui-screen` style modifier props (`padding`,
    /// `frame`, `background`, `cornerRadius`, `foreground`, `opacity`, `accessibilityLabel`,
    /// `accessibilityHidden`) to every element, host components included. `true` for
    /// ``screen``, `false` for ``standard`` and a new registry.
    public var appliesStyleModifiers = false

    /// Whether a ``JSONRenderView`` rendering a session with this registry gives the session screen
    /// semantics (``FormSession/hasScreenSemantics``): the navigation actions, their `$target`
    /// interception params, and `submit`'s screen scope. `true` for ``screen``, `false` for
    /// ``standard`` and a new registry.
    public var hasScreenSemantics = false

    public init() {
        renderers = [:]
    }

    /// The registered type names.
    public var types: [String] { renderers.keys.sorted() }

    public func renderer(for type: String) -> Renderer? {
        renderers[type]
    }

    /// Registers (or replaces) the renderer for `type`.
    ///
    /// - Parameter acceptsChildren: whether the component renders its element's `children`
    ///   (through ``ComponentContext/children``). Children of a component that doesn't are not
    ///   rendered, validated or watched, and don't count against ``RenderLimits``; its
    ///   ``ComponentContext/children`` is empty.
    public mutating func register<Content: View>(
        _ type: String,
        acceptsChildren: Bool = true,
        @ViewBuilder content: @escaping @MainActor @Sendable (ComponentContext) -> Content
    ) {
        renderers[type] = { AnyView(content($0)) }
        contracts[type] = nil
        selfStyledTypes.remove(type)
        if acceptsChildren { childlessTypes.remove(type) } else { childlessTypes.insert(type) }
    }

    /// Registers a built-in renderer with its declared contract.
    mutating func register<Content: View>(
        _ type: String,
        contract: ComponentContract,
        stylesItself: Bool = false,
        @ViewBuilder content: @escaping @MainActor @Sendable (ComponentContext) -> Content
    ) {
        register(type, acceptsChildren: contract.acceptsChildren, content: content)
        contracts[type] = contract
        if stylesItself { selfStyledTypes.insert(type) }
    }

    public mutating func unregister(_ type: String) {
        renderers[type] = nil
        contracts[type] = nil
        selfStyledTypes.remove(type)
        childlessTypes.remove(type)
    }

    /// A copy with `type` registered (see ``register(_:acceptsChildren:content:)``).
    public func registering<Content: View>(
        _ type: String,
        acceptsChildren: Bool = true,
        @ViewBuilder content: @escaping @MainActor @Sendable (ComponentContext) -> Content
    ) -> ComponentRegistry {
        var copy = self
        copy.register(type, acceptsChildren: acceptsChildren, content: content)
        return copy
    }

    /// Whether `type` renders its element's `children` with this registry.
    public func rendersChildren(of type: String) -> Bool {
        childPolicy.rendersChildren(type)
    }

    /// Which types render their children (see ``ChildPolicy``).
    var childPolicy: ChildPolicy {
        ChildPolicy(childless: childlessTypes, registered: Set(renderers.keys))
    }
}
