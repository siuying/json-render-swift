/// Which component types render their `children`: the one rule that decides whether an element's
/// child references are part of the ``RenderPlan``, so the renderer and the session (validation,
/// `submit`, `watch`) agree on it.
///
/// A ``ComponentRegistry`` derives it from its components: a built-in component renders children
/// when its catalog definition accepts them, a host component when it was registered with
/// `acceptsChildren: true` (the default), and an unregistered type, which renders a placeholder,
/// never does. A ``JSONRenderView`` hands the policy of the registry it renders with to its
/// session. Until then the session uses ``builtIn``.
struct ChildPolicy: Hashable, Sendable {
    /// Types that never render children.
    var childless: Set<String>
    /// Types that render at all; any other type renders nothing. `nil` when the registry is not
    /// known yet: every type outside ``childless`` may render children.
    var registered: Set<String>?

    func rendersChildren(_ type: String) -> Bool {
        if childless.contains(type) { return false }
        return registered?.contains(type) ?? true
    }

    /// Before any view has rendered the session: the built-in components that never render
    /// children (in either catalog) don't, every other type may.
    static let builtIn = ChildPolicy(
        childless: ComponentRegistry.standard.childlessTypes.union(ComponentRegistry.screen.childlessTypes),
        registered: nil
    )
}
