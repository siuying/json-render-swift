import SwiftUI

/// Bounds on how much of a spec a ``FormSession`` renders and runs: how many element instances
/// render, how deep they nest, and how many watcher runs one change sets off, so a hostile or
/// runaway spec (deep nesting, huge child lists, or keys shared by many parents that multiply
/// into huge trees) cannot exhaust the stack or make that work grow past them. They cap counts
/// and depth, not time: laying out what renders, a validation check or a watcher's handler can
/// still take long.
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
///
/// ``maxCascadeRuns`` bounds work rather than traversal: how many `watch` runs one outside event
/// may set off in total (see the property).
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
    /// How many `frame` and `aspectRatio` style modifiers apply along one path from the root
    /// (screen registry); an element with both counts once. Inside this many, an element's
    /// frame and aspect ratio are ignored (logged in DEBUG builds). Only those that apply count;
    /// an unset expression, `null` or a value without a valid size or ratio is none.
    /// Default 8. Values below 0 are raised to 0 (no frame applies).
    public var maxNestedFrames: Int {
        didSet { if maxNestedFrames < 0 { maxNestedFrames = 0 } }
    }

    /// How many `watch` runs one cascade may start in total. A cascade is everything one change from
    /// outside the watchers (user input, a host write, a stream update, an event's chain) sets off:
    /// the watchers it triggers, the watchers their changes trigger, and so on, across awaits and
    /// nested chains. Once a cascade has started this many runs, no watcher starts again in it (a
    /// diagnostic is logged once); state stays as the last chain left it, and the next change from
    /// outside starts a new cascade. It counts runs, not watchers, so watchers that keep getting
    /// new identities (a pushed screen re-pushing itself) stop too; one change watched by every row
    /// of a list is one run per row. The same number bounds the `appear` and `disappear` runs of one
    /// ``LifecycleCascade``. Default 1,000; values below 1 are raised to 1.
    public var maxCascadeRuns: Int {
        didSet { if maxCascadeRuns < 1 { maxCascadeRuns = 1 } }
    }

    /// `maxDepth`, `maxElements` and `maxCascadeRuns` below 1 are raised to 1, `maxNestedFrames`
    /// below 0 to 0.
    public init(maxDepth: Int = 16, maxElements: Int = 10_000, maxNestedFrames: Int = 8, maxCascadeRuns: Int = 1_000) {
        self.maxDepth = max(1, maxDepth)
        self.maxElements = max(1, maxElements)
        self.maxNestedFrames = max(0, maxNestedFrames)
        self.maxCascadeRuns = max(1, maxCascadeRuns)
    }

    /// Whether `other` plans the same instances (every limit but ``maxCascadeRuns``).
    func plansLike(_ other: RenderLimits) -> Bool {
        maxDepth == other.maxDepth && maxElements == other.maxElements && maxNestedFrames == other.maxNestedFrames
    }

    /// The default limits: 16 levels, 10,000 elements, 8 nested frames, 1,000 watcher runs per
    /// cascade.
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
