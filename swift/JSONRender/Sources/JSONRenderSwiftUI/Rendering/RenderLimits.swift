import SwiftUI

/// Bounds on how much of a spec a ``FormSession`` renders and runs, so a hostile or runaway
/// spec (deep nesting, huge child lists, or keys shared by many parents that multiply into huge
/// trees) cannot exhaust the stack or stall layout, validation or watchers.
///
/// The limits are traversal ceilings: they decide which elements render, not how long layout
/// takes. The defaults are chosen so the worst case they admit stays responsive: on the iOS 26
/// runtime, SwiftUI's layout time roughly doubles with each level of alternating
/// `HStack`/`VStack` nesting (and more with flexible frames), so the first layout of
/// `fixtures/benchmarks/alternating-stacks.json` cut at the default limits takes about 45 ms
/// (150 ms with a `frame` on every element) in a release build on an iOS 26.2 simulator, under a
/// 250 ms target. iOS 27 and macOS lay that shape out in roughly linear time. Hosts that trust
/// their specs can raise the limits.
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
    /// How many levels render, the root's included. Default 11.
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
    /// Default 4. Values below 0 are raised to 0 (no frame applies).
    public var maxNestedFrames: Int {
        didSet { if maxNestedFrames < 0 { maxNestedFrames = 0 } }
    }

    /// `maxDepth` and `maxElements` below 1 are raised to 1, `maxNestedFrames` below 0 to 0.
    public init(maxDepth: Int = 11, maxElements: Int = 10_000, maxNestedFrames: Int = 4) {
        self.maxDepth = max(1, maxDepth)
        self.maxElements = max(1, maxElements)
        self.maxNestedFrames = max(0, maxNestedFrames)
    }

    /// The default limits: 11 levels, 10,000 elements, 4 nested frames.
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
