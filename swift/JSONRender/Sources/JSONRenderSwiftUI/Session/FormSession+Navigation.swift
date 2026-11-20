import Foundation
import OSLog

/// One write a navigation action makes: to state, or to an unbound prop of an instance (a
/// `TabView` whose `selection` binds nothing).
enum NavigationWrite {
    case state(pointer: String, value: JSONValue?)
    case local(InstancePath, prop: String, value: JSONValue)
}

extension FormSession {
    // MARK: Navigation actions

    /// Performs a navigation action the way the built-in does: `push`, `pop`, `popToRoot`,
    /// `selectTab`, `present` or `dismiss`, each a write to the navigation state the spec declares
    /// (a stack's `path`, a tab view's `selection`, a sheet's `isPresented` or `item`).
    ///
    /// For host handlers that intercept a navigation action (registered under its name, they take
    /// precedence over the built-in): the params they get name the resolved target (`stack`,
    /// `tabView` or `sheet`), so passing them on performs the navigation the spec asked for.
    /// Without a target key, the first planned stack, tab view or sheet is used.
    /// - Throws: ``NavigationError`` when the action can't be performed (an unknown route or tab,
    ///   no stack or sheet to act on, a path at its maximum length).
    public func navigate(_ action: String, params: [String: JSONValue]) throws {
        let write = try navigationWrite(action, params: params, trigger: nil)
        apply(write)
    }

    /// The params a host handler for a navigation action gets: `params` with the target the
    /// built-in would act on (`stack`, `tabView` or `sheet`) filled in when it is missing.
    func navigationParams(_ action: String, params: [String: JSONValue], trigger: InstancePath?) -> [String: JSONValue] {
        var params = params
        let plan = renderPlan
        let origin = trigger.flatMap(plan.instance(at:))
        switch action {
        case "push", "pop", "popToRoot":
            if params["stack"] == nil, let stack = target(type: NavigationElements.stack, key: nil, near: origin, in: plan) {
                params["stack"] = .string(plan.instances[stack].key)
            }
        case "selectTab":
            if params["tabView"] == nil, let tabView = target(type: NavigationElements.tabView, key: nil, near: origin, in: plan) {
                params["tabView"] = .string(plan.instances[tabView].key)
            }
        case "dismiss":
            if params["sheet"] == nil, let origin, let sheet = enclosing(NavigationElements.sheet, of: origin, in: plan) {
                params["sheet"] = .string(plan.instances[sheet].key)
            }
        default:
            break
        }
        return params
    }

    /// The write a navigation action makes, validated against the plan and the spec.
    /// - Parameter trigger: the instance that started the action; its nearest stack, tab view or
    ///   sheet is the target unless the params name one.
    func navigationWrite(_ action: String, params: [String: JSONValue], trigger: InstancePath?) throws -> NavigationWrite {
        guard let spec = storedSpecValue else { throw NavigationError("\(action): no spec") }
        let plan = renderPlan
        let origin = trigger.flatMap(plan.instance(at:))
        // A chain whose screen is gone acts only on targets it names (fail closed).
        if trigger != nil, origin == nil, !Self.namesTarget(action, params) {
            throw NavigationError("\(action): the screen that started it is gone")
        }
        let state = store.peek(at: "") ?? .object([:])
        switch action {
        case "push", "pop", "popToRoot":
            guard let stack = target(type: NavigationElements.stack, key: params["stack"]?.stringValue, near: origin, in: plan) else {
                throw NavigationError("\(action): no NavigationStack\(params["stack"]?.stringValue.map { " \"\($0)\"" } ?? "")")
            }
            guard let source = plan.source(of: stack), source.kind == .navigationStack else {
                throw NavigationError("\(action): the stack's path binds no state array")
            }
            let entries = state.value(at: source.pointer)?.arrayValue ?? []
            switch action {
            case "push":
                guard let route = params["route"]?.stringValue, !route.isEmpty else { throw NavigationError("push: no route") }
                guard let element = spec.elements[plan.instances[stack].key],
                      NavigationElements.destination(for: route, in: element, spec: spec) != nil else {
                    throw NavigationError("push: unknown route \"\(route)\"")
                }
                guard entries.count < NavigationElements.maxPathLength else {
                    throw NavigationError("push: the path already has \(entries.count) entries")
                }
                let id = params["id"]?.stringValue ?? UUID().uuidString
                if entries.contains(where: { $0[NavigationElements.entryKey]?.stringValue == id }) {
                    throw NavigationError("push: an entry with id \"\(id)\" is already on the path")
                }
                var entry: [String: JSONValue] = ["id": .string(id), "route": .string(route)]
                if let routeParams = params["params"], routeParams != .null { entry["params"] = routeParams }
                return .state(pointer: source.pointer, value: .array(entries + [.object(entry)]))
            case "pop":
                let count = max(1, Int(params["count"]?.doubleValue ?? 1))
                return .state(pointer: source.pointer, value: .array(Array(entries.dropLast(count))))
            default:
                return .state(pointer: source.pointer, value: .array([]))
            }

        case "selectTab":
            guard let tab = params["tab"], tab != .null else { throw NavigationError("selectTab: no tab") }
            guard let tabView = target(type: NavigationElements.tabView, key: params["tabView"]?.stringValue, near: origin, in: plan),
                  let element = spec.elements[plan.instances[tabView].key] else {
                throw NavigationError("selectTab: no TabView")
            }
            let values = element.children.compactMap { key -> JSONValue? in
                guard let child = spec.elements[key], child.type == NavigationElements.tab else { return nil }
                return NavigationElements.tabValue(key: key, element: child)
            }
            guard let value = values.first(where: { JS.toString($0) == JS.toString(tab) }) else {
                throw NavigationError("selectTab: unknown tab \(JS.toString(tab))")
            }
            if let pointer = NavigationElements.boundPointer("selection", of: element, scope: scope(of: tabView, in: plan, state: state)) {
                return .state(pointer: pointer, value: value)
            }
            return .local(plan.path(to: tabView), prop: "selection", value: value)

        case "present":
            guard let key = params["sheet"]?.stringValue,
                  let sheet = target(type: NavigationElements.sheet, key: key, near: origin, in: plan) else {
                throw NavigationError("present: no Sheet\(params["sheet"]?.stringValue.map { " \"\($0)\"" } ?? "")")
            }
            return try presentationWrite(sheet, present: true, item: params["item"], in: plan, spec: spec, state: state)

        case "dismiss":
            if let sheet = params["sheet"]?.stringValue.flatMap({ target(type: NavigationElements.sheet, key: $0, near: origin, in: plan) })
                ?? origin.flatMap({ enclosing(NavigationElements.sheet, of: $0, in: plan) }) {
                return try presentationWrite(sheet, present: false, item: nil, in: plan, spec: spec, state: state)
            }
            guard params["sheet"] == nil else { throw NavigationError("dismiss: no Sheet \"\(params["sheet"]?.stringValue ?? "")\"") }
            // Not in a sheet: leave the screen the action is on.
            guard let origin, let screen = enclosing(NavigationElements.destination, of: origin, in: plan),
                  let stack = plan.instances[screen].parent, let source = plan.source(of: stack),
                  let index = plan.instances[screen].scope?.index else {
                throw NavigationError("dismiss: nothing to dismiss")
            }
            let entries = state.value(at: source.pointer)?.arrayValue ?? []
            return .state(pointer: source.pointer, value: .array(Array(entries.prefix(index))))

        default:
            throw NavigationError("\(action): not a navigation action")
        }
    }

    /// Performs a navigation write (as the caller's handle, see ``write(as:_:)``).
    func apply(_ write: NavigationWrite) {
        switch write {
        case .state(let pointer, let value):
            store.set(value, at: pointer)
        case .local(let path, let prop, let value):
            lifetime(at: path).set(value, for: prop)
        }
    }

    /// Presents or dismisses a sheet through the prop it binds: `isPresented` to `true` or
    /// `false`; `item` to the presented item (`item`) or `null`.
    private func presentationWrite(
        _ sheet: Int, present: Bool, item: JSONValue?, in plan: RenderPlan, spec: Spec, state: JSONValue
    ) throws -> NavigationWrite {
        let key = plan.instances[sheet].key
        guard let element = spec.elements[key] else { throw NavigationError("Sheet \"\(key)\" is gone") }
        let scope = scope(of: sheet, in: plan, state: state)
        if let pointer = NavigationElements.boundPointer("item", of: element, scope: scope) {
            guard present else { return .state(pointer: pointer, value: .null) }
            guard let item, item != .null else { throw NavigationError("present: Sheet \"\(key)\" binds item; pass the item to present") }
            return .state(pointer: pointer, value: item)
        }
        guard let pointer = NavigationElements.boundPointer("isPresented", of: element, scope: scope) else {
            throw NavigationError("Sheet \"\(key)\": isPresented binds no state")
        }
        return .state(pointer: pointer, value: .bool(present))
    }

    /// Whether `params` name the action's target (a key, never resolved from the trigger).
    private static func namesTarget(_ action: String, _ params: [String: JSONValue]) -> Bool {
        switch action {
        case "push", "pop", "popToRoot": params["stack"]?.stringValue != nil
        case "selectTab": params["tabView"]?.stringValue != nil
        case "present", "dismiss": params["sheet"]?.stringValue != nil
        default: false
        }
    }

    // MARK: Rendering

    /// The path a rendered `NavigationStack` shows: one step per planned entry of its path (the
    /// entry's destination and identity; an entry whose route no destination declares has an empty
    /// key). Observes the path in state, so the stack re-renders when it changes.
    func navigationPath(of stack: InstancePath) -> [InstancePath.Step] {
        let plan = renderPlan
        guard let spec = storedSpecValue, let instance = plan.instance(at: stack), let source = plan.source(of: instance),
              source.kind == .navigationStack, let element = spec.elements[plan.instances[instance].key] else { return [] }
        let entries = store.value(at: source.pointer)?.arrayValue ?? []
        return source.items.enumerated().map { index, identity in
            let route = index < entries.count ? entries[index]["route"]?.stringValue : nil
            return InstancePath.Step(key: route.flatMap { NavigationElements.destination(for: $0, in: element, spec: spec) } ?? "", item: identity)
        }
    }

    /// The system popped a rendered stack's screens (the back button or gesture) down to `count`
    /// entries: writes the path, as the stack's handle. A longer path is never written from the view.
    func setNavigationPath(count: Int, of stack: InstancePath, as lifetime: InstanceLifetime) {
        let plan = renderPlan
        guard lifetime.isLive, let instance = plan.instance(at: stack), let source = plan.source(of: instance),
              source.kind == .navigationStack, let entries = store.peek(at: source.pointer)?.arrayValue,
              count < min(entries.count, source.items.count) else { return }
        write(as: lifetime) { store.set(.array(Array(entries.prefix(count))), at: source.pointer) }
    }

    // MARK: Targets

    /// The planned instance of `type` (with element key `key`, when given) nearest to `origin`: the
    /// one sharing the deepest ancestor with it (an enclosing one first), else the first in render
    /// order.
    func target(type: String, key: String?, near origin: Int?, in plan: RenderPlan) -> Int? {
        guard let spec = storedSpecValue else { return nil }
        let candidates: [Int]
        if let key {
            guard spec.elements[key]?.type == type else { return nil }
            candidates = plan.instancesByKey[key] ?? []
        } else {
            candidates = plan.instances.indices.filter { spec.elements[plan.instances[$0].key]?.type == type }
        }
        guard let origin, candidates.count > 1 else { return candidates.first }
        var depth: [Int: Int] = [:]
        var chain: [Int] = []
        var current: Int? = origin
        while let index = current {
            chain.append(index)
            current = plan.instances[index].parent
        }
        for (offset, index) in chain.reversed().enumerated() { depth[index] = offset }
        var best: (instance: Int, depth: Int)?
        for candidate in candidates {
            var current: Int? = candidate
            while let index = current, depth[index] == nil { current = plan.instances[index].parent }
            let shared = current.flatMap { depth[$0] } ?? -1
            if best == nil || shared > best!.depth { best = (candidate, shared) }
        }
        return best?.instance
    }

    /// The nearest instance of `type` enclosing `instance` (itself included).
    func enclosing(_ type: String, of instance: Int, in plan: RenderPlan) -> Int? {
        guard let spec = storedSpecValue else { return nil }
        var current: Int? = instance
        while let index = current {
            if spec.elements[plan.instances[index].key]?.type == type { return index }
            current = plan.instances[index].parent
        }
        return nil
    }

    /// The repeat scope `instance` resolves bindings in (its item read from `state`).
    func scope(of instance: Int, in plan: RenderPlan, state: JSONValue) -> RepeatScope? {
        plan.instances[instance].scope?.repeatScope(in: state)
    }
}
