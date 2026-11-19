import SwiftUI

/// Bounds on how much of a spec a ``FormSession`` renders and runs, so a hostile or runaway
/// spec (deep nesting, huge child lists, or keys shared by many parents that multiply into huge
/// trees) cannot exhaust the stack or stall layout, validation or watchers.
///
/// The limits are traversal ceilings: they decide which elements render, not how long layout
/// takes. Deep nesting of alternating `HStack`/`VStack` can still lay out slowly within them
/// (notably on the iOS 26 runtime); lower the limits if that matters for your specs, or raise
/// them for trusted specs that nest deeper.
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
    /// How many levels render, the root's included. Default 16.
    public var maxDepth: Int {
        didSet { if maxDepth < 1 { maxDepth = 1 } }
    }
    /// Element instances that render, counting an element once per place it appears.
    /// The same number bounds the child references that render nothing (a key repeated in
    /// one `children` list, a missing key, a reference cycle). Default 10,000.
    public var maxElements: Int {
        didSet { if maxElements < 1 { maxElements = 1 } }
    }
    /// How many `frame` style modifiers apply along one path from the root (screen registry): a
    /// frame inside this many applied frames is ignored (logged in DEBUG builds). Only frames
    /// that apply count; an unset expression, `null` or a value without a valid size is no frame.
    /// Default 8. Values below 0 are raised to 0 (no frame applies).
    public var maxNestedFrames: Int {
        didSet { if maxNestedFrames < 0 { maxNestedFrames = 0 } }
    }

    /// `maxDepth` and `maxElements` below 1 are raised to 1, `maxNestedFrames` below 0 to 0.
    public init(maxDepth: Int = 16, maxElements: Int = 10_000, maxNestedFrames: Int = 8) {
        self.maxDepth = max(1, maxDepth)
        self.maxElements = max(1, maxElements)
        self.maxNestedFrames = max(0, maxNestedFrames)
    }

    /// The default limits: 16 levels, 10,000 elements, 8 nested frames.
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
