import SwiftUI

/// Bounds on how much of a spec a ``FormSession`` renders and runs, so a hostile or runaway
/// spec (deep nesting, huge child lists, or keys shared by many parents that multiply into huge
/// trees) cannot exhaust the stack or stall layout, validation or watchers.
///
/// Elements are counted in render order (depth-first, children in order) from the root,
/// hidden ones included. Past a limit the renderer stops descending and draws a placeholder
/// (a caption in DEBUG builds, nothing in release builds) in place of the cut-off children.
/// Cut-off elements take no part in validation, `submit` or `watch` either.
///
/// The limits belong to the session, so rendering, validation and watchers always agree:
/// ```swift
/// let session = FormSession(spec: spec, renderLimits: RenderLimits(maxDepth: 16, maxElements: 2_000))
/// ```
/// Values below 1 are raised to 1, whether passed to the initializer or set later, so the
/// limits cannot be switched off; a host that trusts its specs raises them instead.
public struct RenderLimits: Sendable, Hashable {
    /// How many levels render, the root's included. Default 32.
    public var maxDepth: Int {
        didSet { if maxDepth < 1 { maxDepth = 1 } }
    }
    /// Element instances that render, counting an element once per place it appears.
    /// The same number bounds the child references that render nothing (a key repeated in
    /// one `children` list, a missing key, a reference cycle). Default 10,000.
    public var maxElements: Int {
        didSet { if maxElements < 1 { maxElements = 1 } }
    }

    /// Limits below 1 are raised to 1.
    public init(maxDepth: Int = 32, maxElements: Int = 10_000) {
        self.maxDepth = max(1, maxDepth)
        self.maxElements = max(1, maxElements)
    }

    /// The default limits: 32 levels, 10,000 elements.
    public static let standard = RenderLimits()
}

/// Drawn in place of children cut off by ``RenderLimits`` (DEBUG builds only).
struct RenderLimitPlaceholder: View {
    var body: some View {
        #if DEBUG
        Label("Not rendered: the spec exceeds the render limits", systemImage: "exclamationmark.triangle")
            .font(.caption)
            .foregroundStyle(.secondary)
        #endif
    }
}
