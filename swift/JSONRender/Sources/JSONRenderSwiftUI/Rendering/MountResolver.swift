/// Answers whether plan instances mount with one state: an instance mounts when its element and
/// every ancestor's element are visible (with their repeat item's scope, and the item filter of
/// their `repeat` parent). Answers are memoized, so checking any set of instances costs at most
/// one visibility evaluation per instance on their paths.
struct MountResolver {
    let plan: RenderPlan
    let spec: Spec
    let state: JSONValue
    private var mounted: [Int: Bool] = [:]
    /// Visibility of elements outside any repeat item (the same everywhere they render).
    private var visible: [String: Bool] = [:]
    /// Instances whose visibility was evaluated (each at most once).
    private(set) var evaluated = 0

    init(plan: RenderPlan, spec: Spec, state: JSONValue) {
        self.plan = plan
        self.spec = spec
        self.state = state
    }

    mutating func isMounted(_ instance: Int) -> Bool {
        // Walk up to the first ancestor with a known answer (or past the root), then resolve
        // the chain downwards.
        var chain: [Int] = []
        var current: Int? = instance
        var parentMounted = true
        while let index = current {
            if let known = mounted[index] {
                parentMounted = known
                break
            }
            chain.append(index)
            current = plan.instances[index].parent
        }
        for index in chain.reversed() {
            evaluated += 1
            parentMounted = parentMounted && isVisible(index)
            mounted[index] = parentMounted
        }
        return parentMounted
    }

    /// Whether any instance of `key` mounts.
    mutating func isMounted(key: String) -> Bool {
        plan.instancesByKey[key]?.contains { isMounted($0) } ?? false
    }

    /// The first instance of `watcher` that mounts, in render order.
    mutating func firstMounted(_ watcher: RenderPlan.WatcherID) -> Int? {
        plan.watcherInstances[watcher]?.first { isMounted($0) }
    }

    private mutating func isVisible(_ index: Int) -> Bool {
        let instance = plan.instances[index]
        guard let element = spec.elements[instance.key] else { return false }
        guard let itemScope = instance.scope else {
            if let known = visible[instance.key] { return known }
            let result = Visibility.evaluate(ElementVisibility.condition(of: element, inRepeat: false), state: state)
            visible[instance.key] = result
            return result
        }
        let scope = itemScope.repeatScope(in: state)
        guard Visibility.evaluate(ElementVisibility.condition(of: element, inRepeat: true), state: state, scope: scope) else {
            return false
        }
        return plan.itemFilter(of: index).map { Visibility.evaluate($0, state: state, scope: scope) } ?? true
    }
}

/// The `visible` condition that gates an element itself.
enum ElementVisibility {
    /// A `repeat` element outside any repeat item is gated by the part of its condition that
    /// doesn't read `$item`/`$index`; the rest filters its items (core `splitRepeatVisibility`).
    static func condition(of element: Element, inRepeat: Bool) -> JSONValue? {
        guard element.repeat != nil, !inRepeat else { return element.visible }
        return Visibility.splitRepeat(element.visible).container
    }
}
