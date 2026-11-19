import OSLog
import SwiftUI

/// Bounds on how much of a spec ``JSONRenderView`` renders, so a hostile or runaway spec
/// (deep nesting, or keys shared by many parents that multiply into huge trees) cannot
/// exhaust the stack or stall layout.
///
/// Elements are counted in render order (depth-first, children in order) from the root,
/// hidden ones included. Past a limit the renderer stops descending and draws a placeholder
/// (a caption in DEBUG builds, nothing in release builds) in place of the cut-off children.
///
/// ```swift
/// JSONRenderView(session: session)
///     .jsonRenderLimits(RenderLimits(maxDepth: 16, maxElements: 2_000))
/// ```
public struct RenderLimits: Sendable, Hashable {
    /// How many levels render, the root's included. Default 32.
    public var maxDepth: Int
    /// Element instances that render, counting an element once per place it appears.
    /// Default 10,000.
    public var maxElements: Int

    /// Limits below 1 are raised to 1.
    public init(maxDepth: Int = 32, maxElements: Int = 10_000) {
        self.maxDepth = max(1, maxDepth)
        self.maxElements = max(1, maxElements)
    }

    /// The default limits: 32 levels, 10,000 elements.
    public static let standard = RenderLimits()
}

/// Which parts of a spec fit in ``RenderLimits``, computed once per spec and limits.
///
/// Rendering cuts the tree in pre-order: once `maxElements` instances have been visited, every
/// later instance is dropped. That leaves, along the path to the last rendered instance, each
/// ancestor with a prefix of its children, so the plan only stores those prefix lengths.
struct RenderPlan: Equatable {
    enum Truncation: Equatable {
        /// Children below `maxDepth` were not rendered.
        case depth
        /// Children after the `maxElements`-th instance were not rendered.
        case elements
    }

    let limits: RenderLimits
    /// Element path (root key … element key) → number of its unique children that render.
    private(set) var childLimits: [[String]: Int] = [:]
    private(set) var truncations: Set<Truncation> = []
    /// Instances that render.
    private(set) var elementCount = 0

    init(spec: Spec?, limits: RenderLimits) {
        self.limits = limits
        guard let spec, let root = spec.root, spec.elements[root] != nil else { return }

        struct Frame {
            let path: [String]
            let children: [String]
            var next = 0
        }
        elementCount = 1
        var stack = [Frame(path: [root], children: Self.children(of: root, in: spec))]
        while var top = stack.popLast() {
            guard top.next < top.children.count else { continue }
            if top.path.count >= limits.maxDepth {
                truncations.insert(.depth)
                continue
            }
            let child = top.children[top.next]
            top.next += 1
            stack.append(top)
            // Missing keys (still streaming) and reference cycles render nothing.
            guard spec.elements[child] != nil, !top.path.contains(child) else { continue }
            if elementCount == limits.maxElements {
                truncations.insert(.elements)
                for (index, frame) in stack.enumerated() {
                    // The top frame's current child is the first dropped one; every lower
                    // frame's current child is partly rendered.
                    childLimits[frame.path] = index == stack.count - 1 ? frame.next - 1 : frame.next
                }
                break
            }
            elementCount += 1
            stack.append(Frame(path: top.path + [child], children: Self.children(of: child, in: spec)))
        }
        if !truncations.isEmpty {
            let rendered = elementCount
            Logger.jsonRender.warning(
                "Spec exceeds render limits (maxDepth \(limits.maxDepth), maxElements \(limits.maxElements)); rendering \(rendered) elements"
            )
        }
    }

    /// An element's children in render order: duplicate keys render once.
    static func children(of key: String, in spec: Spec) -> [String] {
        var seen: Set<String> = []
        return (spec.elements[key]?.children ?? []).filter { seen.insert($0).inserted }
    }

    /// How many of the unique children of the element at `path` render; `nil` for all of them.
    /// Children of an element `maxDepth` levels down never render.
    func childLimit(at path: [String]) -> Int? {
        if path.count >= limits.maxDepth { return 0 }
        return childLimits[path]
    }
}

extension EnvironmentValues {
    /// Rendering limits for ``JSONRenderView``.
    @Entry public var jsonRenderLimits: RenderLimits = .standard
}

extension View {
    /// Sets the depth and element budgets ``JSONRenderView`` renders a spec within.
    public func jsonRenderLimits(_ limits: RenderLimits) -> some View {
        environment(\.jsonRenderLimits, limits)
    }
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
