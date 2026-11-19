/// Which component types render their `children`: the one rule that decides whether an element's
/// child references are part of the ``RenderPlan``, so the renderer and the session (validation,
/// `submit`, `watch`) agree on it.
///
/// A ``ComponentRegistry`` derives it from its components: a built-in component renders children
/// when its catalog definition accepts them, a host component when it was registered with
/// `acceptsChildren: true` (the default), and an unregistered type, which renders a placeholder,
/// never does. Each ``JSONRenderView`` commits the policy of the registry it renders with to its
/// session, which plans with the ``union(_:)`` of the policies of its live views (``builtIn``
/// until the first one commits).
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

extension ChildPolicy {
    /// A policy that renders an element's children wherever any of `policies` does; `nil` for
    /// an empty list.
    static func union(_ policies: some Collection<ChildPolicy>) -> ChildPolicy? {
        guard let first = policies.first else { return nil }
        guard policies.count > 1 else { return first }
        // Types an explicit policy renders children of: registered and not childless.
        let explicit = policies.compactMap { policy in policy.registered.map { $0.subtracting(policy.childless) } }
        let rendered = explicit.reduce(into: Set<String>()) { $0.formUnion($1) }
        let open = policies.filter { $0.registered == nil }
        guard let firstOpen = open.first else {
            return ChildPolicy(childless: [], registered: rendered)
        }
        // An open policy renders every type outside its childless set.
        let childless = open.dropFirst().reduce(firstOpen.childless) { $0.intersection($1.childless) }
        return ChildPolicy(childless: childless.subtracting(rendered), registered: nil)
    }
}
