import OSLog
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
public struct RenderLimits: Sendable, Hashable {
    /// How many levels render, the root's included. Default 32.
    public var maxDepth: Int
    /// Element instances that render, counting an element once per place it appears.
    /// The same number bounds the child references that render nothing (a key repeated in
    /// one `children` list, a missing key, a reference cycle). Default 10,000.
    public var maxElements: Int

    /// Limits below 1 are raised to 1.
    public init(maxDepth: Int = 32, maxElements: Int = 10_000) {
        self.maxDepth = max(1, maxDepth)
        self.maxElements = max(1, maxElements)
    }

    /// The default limits: 32 levels, 10,000 elements.
    public static let standard = RenderLimits()
}

/// Which parts of a spec fit in ``RenderLimits``, computed once per spec and limits. It is the
/// one traversal of the element graph: the renderer draws what it lists, and the session
/// validates and runs watchers for the elements it lists that are visible.
///
/// The walk is iterative and visits each element instance (an element once per place it
/// appears) in pre-order, stopping at `maxElements` instances or `maxElements` child references
/// that render nothing. That leaves, along the path to the last visited reference, each
/// ancestor with a prefix of its `children` list, so the plan stores those prefix lengths.
struct RenderPlan: Equatable {
    enum Truncation: Equatable {
        /// Children below `maxDepth` were not rendered.
        case depth
        /// Children after the `maxElements`-th instance were not rendered.
        case elements
        /// Children after the `maxElements`-th child reference that renders nothing were not
        /// rendered.
        case references
    }

    /// One rendered place of an element.
    struct Instance: Equatable {
        let key: String
        /// Index of the parent instance in ``RenderPlan/instances``; `nil` for the root.
        let parent: Int?
    }

    let limits: RenderLimits
    /// Rendered instances in pre-order (the root first; a parent precedes its children).
    private(set) var instances: [Instance] = []
    /// Element path (root key … element key) → length of the prefix of its `children` list
    /// that renders (duplicates in the prefix render once). Only cut elements are listed.
    private(set) var childLimits: [[String]: Int] = [:]
    private(set) var truncations: Set<Truncation> = []
    /// Child references visited that render nothing (repeated, missing or cyclic keys).
    private(set) var skippedReferences = 0

    /// Instances that render.
    var elementCount: Int { instances.count }

    init(spec: Spec?, limits: RenderLimits) {
        self.limits = limits
        guard let spec, let root = spec.root, spec.elements[root] != nil else { return }

        struct Frame {
            let instance: Int
            let children: [String]
            var next = 0
            /// Keys already visited in this children list: a repeated key renders once.
            var seen: Set<String> = []
        }
        instances.append(Instance(key: root, parent: nil))
        var onPath: Set<String> = [root]
        var stack = [Frame(instance: 0, children: spec.elements[root]?.children ?? [])]
        while var top = stack.popLast() {
            guard top.next < top.children.count else {
                onPath.remove(instances[top.instance].key)
                continue
            }
            if stack.count + 1 >= limits.maxDepth {
                truncations.insert(.depth)
                onPath.remove(instances[top.instance].key)
                continue
            }
            let child = top.children[top.next]
            let renders = spec.elements[child] != nil && !onPath.contains(child) && !top.seen.contains(child)
            if renders ? instances.count == limits.maxElements : skippedReferences == limits.maxElements {
                truncations.insert(renders ? .elements : .references)
                stack.append(top)
                // The top frame's current reference is the first dropped one; every lower
                // frame has already moved past its partly rendered current child.
                for frame in stack {
                    childLimits[path(to: frame.instance)] = frame.next
                }
                break
            }
            top.next += 1
            guard renders else {
                // Missing keys (still streaming), cycles and repeated keys render nothing.
                skippedReferences += 1
                stack.append(top)
                continue
            }
            top.seen.insert(child)
            stack.append(top)
            instances.append(Instance(key: child, parent: top.instance))
            onPath.insert(child)
            stack.append(Frame(instance: instances.count - 1, children: spec.elements[child]?.children ?? []))
        }
        if !truncations.isEmpty {
            let rendered = instances.count
            Logger.jsonRender.warning(
                "Spec exceeds render limits (maxDepth \(limits.maxDepth), maxElements \(limits.maxElements)); rendering \(rendered) elements"
            )
        }
    }

    /// Element keys from the root to `instance`.
    private func path(to instance: Int) -> [String] {
        var path: [String] = []
        var current: Int? = instance
        while let index = current {
            path.append(instances[index].key)
            current = instances[index].parent
        }
        return path.reversed()
    }

    /// How many entries of the `children` list of the element at `path` render; `nil` for all
    /// of them. Children of an element `maxDepth` levels down never render.
    func childLimit(at path: [String]) -> Int? {
        if path.count >= limits.maxDepth { return 0 }
        return childLimits[path]
    }

    /// The elements that mount with `state`: rendered instances whose own and ancestors'
    /// `visible` conditions pass (every rendered instance when `includeHidden`), in render
    /// order, each key once. These are the elements that take part in validation and watchers.
    func mountedElements(
        in spec: Spec, state: JSONValue, includeHidden: Bool = false
    ) -> [(key: String, element: Element)] {
        var mounted = [Bool](repeating: false, count: instances.count)
        var visibility: [String: Bool] = [:]
        var listed: Set<String> = []
        var result: [(key: String, element: Element)] = []
        for (index, instance) in instances.enumerated() {
            guard instance.parent.map({ mounted[$0] }) ?? true, let element = spec.elements[instance.key] else { continue }
            let visible = includeHidden || visibility[instance.key] ?? {
                let visible = Visibility.evaluate(element.visible, state: state)
                visibility[instance.key] = visible
                return visible
            }()
            guard visible else { continue }
            mounted[index] = true
            if listed.insert(instance.key).inserted { result.append((instance.key, element)) }
        }
        return result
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
