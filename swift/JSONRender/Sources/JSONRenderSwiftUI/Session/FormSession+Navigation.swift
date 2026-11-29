import Foundation
import OSLog

/// One write a navigation action makes: to state, or to an unbound prop of an instance (a
/// `TabView` whose `selection` binds nothing).
enum NavigationWrite {
    case state(pointer: String, value: JSONValue?)
    /// Several state writes made in one commit.
    case states([(pointer: String, value: JSONValue?)])
    case local(InstancePath, prop: String, value: JSONValue)
}

extension FormSession {
    // MARK: Navigation actions

    /// Performs a navigation action the way the built-in does: `push`, `pop`, `popToRoot`,
    /// `selectTab`, `present` or `dismiss`, each a write to the navigation state the spec declares
    /// (a stack's `path`, a tab view's `selection`, a sheet's `isPresented` or `item`). The stack
    /// actions need a session with screen semantics (``hasScreenSemantics``): without them a
    /// `NavigationStack`'s path is not planned as navigation and they throw.
    ///
    /// For host handlers that intercept a navigation action (registered under its name, they take
    /// precedence over the built-in): the params they get carry the target the built-in resolved
    /// for the instance that ran the action, as `$target` (an opaque token for that exact stack, tab
    /// view, sheet or pushed screen) and, for reading, its element key (`stack`, `tabView` or
    /// `sheet`). Passing those params on, unchanged, performs exactly that navigation, even after
    /// the handler awaited; once that instance is gone (its screen popped, its sheet dismissed) it
    /// throws instead of acting on another one. When the built-in resolved no target for the
    /// action, `$target` says so and passing it on throws too, even if a target appeared while the
    /// handler awaited. Params without `$target` (a host navigating on its own) resolve the target
    /// from the params alone: the named element's first planned instance, else the first planned
    /// stack, tab view or sheet.
    /// - Throws: ``NavigationError`` when the action can't be performed (an unknown route or tab,
    ///   no stack or sheet to act on, a target that is gone, a path at its maximum length, a
    ///   `push` whose `id` is already on the path, an invalid `count`, a stack path or sheet that
    ///   binds no state).
    public func navigate(_ action: String, params: [String: JSONValue]) throws {
        var params = params
        var pinned: InstanceLifetime?
        if let token = params.removeValue(forKey: Self.targetParam) {
            if token == .string(Self.unresolvedTarget) {
                throw NavigationError("\(action): it had no target when it was intercepted")
            }
            guard let id = token.stringValue.flatMap(UInt64.init), let lifetime = localValues.live(id) else {
                throw NavigationError("\(action): its target is gone")
            }
            pinned = lifetime
        }
        let write = try navigationWrite(action, params: params, trigger: nil, pinned: pinned)
        apply(write)
    }

    /// The param naming the exact instance a host handler's navigation acts on (``navigate(_:params:)``).
    static let targetParam = "$target"
    /// The `$target` of an intercepted action whose target didn't resolve: ``navigate(_:params:)``
    /// refuses it.
    static let unresolvedTarget = "unresolved"

    /// The params a host handler for a navigation action gets: `params` with the target the
    /// built-in resolves for `trigger` (``navigationTarget(_:params:origin:in:)``) as `$target`, and
    /// its element key (`stack`, `tabView` or `sheet`) filled in when it is missing. When no target
    /// resolves (nothing to act on, or the instance that started the chain is gone and the params
    /// name no target), `$target` is ``unresolvedTarget``: passed on, ``navigate(_:params:)``
    /// throws as the built-in would have, even when a target appeared while the handler awaited.
    func navigationParams(_ action: String, params: [String: JSONValue], trigger: InstancePath?) -> [String: JSONValue] {
        var params = params
        params[Self.targetParam] = .string(Self.unresolvedTarget)
        let plan = renderPlan
        let origin = trigger.flatMap(plan.instance(at:))
        guard trigger == nil || origin != nil || Self.namesTarget(action, params),
              let target = try? navigationTarget(action, params: params, origin: origin, in: plan) else { return params }
        let key = plan.instances[target].key
        switch storedSpecValue?.elements[key]?.type {
        case NavigationElements.stack?: if params["stack"] == nil { params["stack"] = .string(key) }
        case NavigationElements.tabView?: if params["tabView"] == nil { params["tabView"] = .string(key) }
        case NavigationElements.sheet?: if params["sheet"] == nil { params["sheet"] = .string(key) }
        default: break
        }
        params[Self.targetParam] = .string(String(lifetime(at: plan.path(to: target)).id))
        return params
    }

    /// The instance a navigation action acts on: for `push`, `pop` and `popToRoot` the stack named
    /// by `stack`, else the one nearest `origin`; for `selectTab` the tab view named by `tabView`,
    /// else the nearest; for `present` the sheet named by `sheet`; for `dismiss` the sheet named by
    /// `sheet` (which must be there), else the sheet `origin` is in, else the pushed screen it is on.
    func navigationTarget(_ action: String, params: [String: JSONValue], origin: Int?, in plan: RenderPlan) throws -> Int {
        let named = { (param: String) -> String? in params[param].flatMap { $0 == .null ? nil : ($0.stringValue ?? $0.jsonString()) } }
        let describe = { (param: String) in named(param).map { " \"\($0)\"" } ?? "" }
        switch action {
        case "push", "pop", "popToRoot":
            guard let stack = target(type: NavigationElements.stack, key: named("stack"), near: origin, in: plan) else {
                throw NavigationError("\(action): no NavigationStack\(describe("stack"))")
            }
            return stack
        case "selectTab":
            guard let tabView = target(type: NavigationElements.tabView, key: named("tabView"), near: origin, in: plan) else {
                throw NavigationError("selectTab: no TabView\(describe("tabView"))")
            }
            return tabView
        case "present":
            guard let key = named("sheet"), let sheet = target(type: NavigationElements.sheet, key: key, near: origin, in: plan) else {
                throw NavigationError("present: no Sheet\(describe("sheet"))")
            }
            return sheet
        case "dismiss":
            // A named sheet must be there: never fall back to another one.
            if let key = named("sheet") {
                guard let sheet = target(type: NavigationElements.sheet, key: key, near: origin, in: plan) else {
                    throw NavigationError("dismiss: no Sheet\(describe("sheet"))")
                }
                return sheet
            }
            guard let origin,
                  let target = enclosing(NavigationElements.sheet, of: origin, in: plan) ?? enclosing(NavigationElements.destination, of: origin, in: plan)
            else { throw NavigationError("dismiss: nothing to dismiss") }
            return target
        default:
            throw NavigationError("\(action): not a navigation action")
        }
    }

    /// The write a navigation action makes, validated against the plan and the spec.
    /// - Parameters:
    ///   - trigger: the instance that started the action; the target is resolved from it
    ///     (``navigationTarget(_:params:origin:in:)``).
    ///   - pinned: the target's lifetime, when a host passes on the target it was given: acts on
    ///     that instance only, while it lives.
    func navigationWrite(
        _ action: String, params: [String: JSONValue], trigger: InstancePath?, pinned: InstanceLifetime? = nil
    ) throws -> NavigationWrite {
        guard let spec = storedSpecValue else { throw NavigationError("\(action): no spec") }
        let plan = renderPlan
        let origin = trigger.flatMap(plan.instance(at:))
        // A chain whose screen is gone acts only on targets it names (fail closed).
        if trigger != nil, origin == nil, !Self.namesTarget(action, params) {
            throw NavigationError("\(action): the screen that started it is gone")
        }
        let target: Int
        if let pinned {
            guard pinned.isLive, let instance = plan.instance(at: pinned.path), Self.canTarget(action, type: spec.elements[pinned.path.steps.last?.key ?? ""]?.type) else {
                throw NavigationError("\(action): its target is gone")
            }
            target = instance
        } else {
            target = try navigationTarget(action, params: params, origin: origin, in: plan)
        }
        let state = store.peek(at: "") ?? .object([:])
        let element = spec.elements[plan.instances[target].key]
        switch action {
        case "push", "pop", "popToRoot":
            guard let source = plan.source(of: target), source.kind == .navigationStack, let element else {
                throw NavigationError("\(action): the stack's path binds no state array")
            }
            let entries = state.value(at: source.pointer)?.arrayValue ?? []
            switch action {
            case "push":
                guard let route = params["route"]?.stringValue, !route.isEmpty else { throw NavigationError("push: no route") }
                guard NavigationElements.destination(for: route, in: element, spec: spec) != nil else {
                    throw NavigationError("push: unknown route \"\(route)\"")
                }
                guard entries.count < NavigationElements.maxPathLength else {
                    throw NavigationError("push: the path already has \(entries.count) entries")
                }
                // Ids compare as the plan identifies entries (`1` and `"1"` are one id).
                let id = params["id"].flatMap { NavigationElements.entryID($0) } ?? UUID().uuidString
                if entries.contains(where: { NavigationElements.entryID(of: $0) == id }) {
                    throw NavigationError("push: an entry with id \"\(id)\" is already on the path")
                }
                var entry: [String: JSONValue] = ["id": .string(id), "route": .string(route)]
                if let routeParams = params["params"], routeParams != .null { entry["params"] = routeParams }
                return .state(pointer: source.pointer, value: .array(entries + [.object(entry)]))
            case "pop":
                let count = try Self.popCount(params["count"])
                return .state(pointer: source.pointer, value: .array(Array(entries.dropLast(count))))
            default:
                return .state(pointer: source.pointer, value: .array([]))
            }

        case "selectTab":
            guard let tab = params["tab"], tab != .null else { throw NavigationError("selectTab: no tab") }
            guard let element else { throw NavigationError("selectTab: no TabView") }
            let values = element.children.compactMap { key -> JSONValue? in
                guard let child = spec.elements[key], child.type == NavigationElements.tab else { return nil }
                return NavigationElements.tabValue(key: key, element: child)
            }
            guard let value = values.first(where: { JS.toString($0) == JS.toString(tab) }) else {
                throw NavigationError("selectTab: unknown tab \(JS.toString(tab))")
            }
            if let pointer = NavigationElements.boundPointer("selection", of: element, scope: scope(of: target, in: plan, state: state)) {
                return .state(pointer: pointer, value: value)
            }
            return .local(plan.path(to: target), prop: "selection", value: value)

        case "present":
            return try presentationWrite(target, present: true, item: params["item"], in: plan, spec: spec, state: state)

        case "dismiss":
            if element?.type == NavigationElements.sheet {
                return try dismissal(of: target, in: plan, spec: spec, state: state)
            }
            // A pushed screen: leave it, and everything above it.
            guard let stack = plan.instances[target].parent, let source = plan.source(of: stack),
                  let index = plan.instances[target].scope?.index else {
                throw NavigationError("dismiss: nothing to dismiss")
            }
            let entries = state.value(at: source.pointer)?.arrayValue ?? []
            return .state(pointer: source.pointer, value: .array(Array(entries.prefix(index))))

        default:
            throw NavigationError("\(action): not a navigation action")
        }
    }

    /// Whether `action` can act on an element of `type` (a pinned target).
    private static func canTarget(_ action: String, type: String?) -> Bool {
        switch action {
        case "push", "pop", "popToRoot": type == NavigationElements.stack
        case "selectTab": type == NavigationElements.tabView
        case "present": type == NavigationElements.sheet
        case "dismiss": type == NavigationElements.sheet || type == NavigationElements.destination
        default: false
        }
    }

    /// Performs a navigation write (as the caller's handle, see ``write(as:_:)``).
    func apply(_ write: NavigationWrite) {
        switch write {
        case .state(let pointer, let value):
            store.set(value, at: pointer)
        case .states(let writes):
            store.update(writes)
        case .local(let path, let prop, let value):
            if lifetime(at: path).set(value, for: prop) { localValueDidChange(prop) }
        }
    }

    /// The one way a sheet is dismissed, by an action or by the system (a swipe, Escape): every
    /// binding that keeps it presented is cleared in one commit (`isPresented` to `false`, `item` to
    /// `null`). A sheet that a value it doesn't bind keeps presented (a literal `true`, a `$state`
    /// read) can't be dismissed: ``NavigationError``.
    func dismissal(of sheet: Int, in plan: RenderPlan, spec: Spec, state: JSONValue) throws -> NavigationWrite {
        let key = plan.instances[sheet].key
        guard let element = spec.elements[key] else { throw NavigationError("dismiss: Sheet \"\(key)\" is gone") }
        let scope = scope(of: sheet, in: plan, state: state)
        var writes: [(pointer: String, value: JSONValue?)] = []
        for (prop, dismissed) in [("isPresented", JSONValue.bool(false)), ("item", .null)] {
            guard let value = element.props[prop] else { continue }
            if let pointer = NavigationElements.boundPointer(prop, of: element, scope: scope) {
                writes.append((pointer, dismissed))
            } else if NavigationElements.isPresented(Expressions.resolve(value, state: state, scope: scope)) {
                throw NavigationError("dismiss: Sheet \"\(key)\" is presented by \(prop), which binds no state")
            }
        }
        return .states(writes)
    }

    /// The system dismissed the sheet at `path` (a swipe, Escape): dismisses it as the sheet's
    /// handle, the way `dismiss` does (``dismissal(of:in:spec:state:)``).
    func systemDismissed(sheet path: InstancePath, as lifetime: InstanceLifetime) {
        guard lifetime.isLive, let spec = storedSpecValue, let sheet = renderPlan.instance(at: path) else { return }
        do {
            let write = try dismissal(of: sheet, in: renderPlan, spec: spec, state: store.peek(at: "") ?? .object([:]))
            self.write(as: lifetime) { apply(write) }
        } catch {
            Logger.jsonRender.warning("\(error.localizedDescription, privacy: .public)")
        }
    }

    /// Presents a sheet through the prop it binds: `item` to the presented item when it binds
    /// `item`, else `isPresented` to `true`.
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

    /// `pop`'s `count`: 1 when absent, else a whole number of at least 1 that is an integer (larger
    /// than the path pops all of it). Anything else (fractional, zero or negative, too large for an
    /// integer, infinite, not a number) is refused before it is converted.
    static func popCount(_ value: JSONValue?) throws -> Int {
        switch value {
        case nil, .null?:
            return 1
        case .number(let number)?:
            guard let count = Int(exactly: number), count >= 1 else {
                throw NavigationError("pop: count must be a whole number of at least 1, not \(JS.toString(.number(number)))")
            }
            return count
        case let other?:
            throw NavigationError("pop: count must be a number, not \(other.jsonString())")
        }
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

    /// The path a rendered `NavigationStack` shows: one step per planned entry of its path, in
    /// order (the entry's destination and identity; an entry whose route no destination declares
    /// has an empty key and shows a placeholder). Only entries the plan covers, within the render
    /// limits. Observes the path in state (and refused write-backs), so the stack re-renders when it
    /// changes.
    func navigationPath(of stack: InstancePath) -> [InstancePath.Step] {
        _ = navigationRefusals
        let plan = renderPlan
        guard let instance = plan.instance(at: stack), let source = plan.source(of: instance), source.kind == .navigationStack else { return [] }
        _ = store.value(at: source.pointer)
        var destinations: [ItemIdentity: String] = [:]
        for child in plan.children[instance] {
            if let item = plan.instances[child].item { destinations[item] = plan.instances[child].key }
        }
        return source.items.map { InstancePath.Step(key: destinations[$0] ?? "", item: $0) }
    }

    /// The revision of the path the stack at `stack` shows: its path pointer, and how many times
    /// the session changed the path there (every change but a back written from the view). A
    /// rendered stack captures it with the path it hands SwiftUI, and each pushed screen with the
    /// path it renders with; back write-backs carry it (``setNavigationPath(_:of:revision:as:)``).
    /// Observed, so pushed screens render again when it changes.
    func navigationRevision(of stack: InstancePath) -> PathRevision? {
        let plan = renderPlan
        guard let instance = plan.instance(at: stack), let source = plan.source(of: instance), source.kind == .navigationStack else { return nil }
        return PathRevision(pointer: source.pointer, changes: pathChanges[source.pointer, default: 0])
    }

    /// Counts a change of every stack path `change` changed, unless it is a back written from the
    /// view (``setNavigationPath(_:of:revision:as:)``). Called before the change re-plans, with the
    /// stacks of the plan the view showed.
    func countPathChanges(_ change: StateStore.Change) {
        guard let plan = renderPlanCache, !plan.repeatSources.isEmpty else { return }
        let isBack = writingBack == change.commit.depth
        // Only the sources at, above or below a written location.
        let canonical = change.pointers.map { JSONPointer.canonical($0, in: change.newState) }
        for index in Set(repeatSourceIndex(of: plan).related(to: canonical)) {
            let source = plan.repeatSources[index]
            let old = change.oldState.value(at: source.pointer), new = change.newState.value(at: source.pointer)
            guard source.kind == .navigationStack, old != new else { continue }
            if !isBack {
                pathChanges[source.pointer, default: 0] &+= 1
                reconcileAfterPop(source.pointer)
            }
            if (new?.arrayValue?.count ?? 0) < (old?.arrayValue?.count ?? 0) { notePop(source.pointer, fromView: isBack) }
        }
    }

    /// How long a stack's pop transition runs.
    static let popTransition: Duration = .milliseconds(500)

    /// The path at `pointer` got shorter (a back from the view, `pop`, or any write): its stack's pop
    /// transition starts. A back from the view started it already; a pop by the session starts it
    /// when SwiftUI next updates, together with every change made in the same main-actor job.
    private func notePop(_ pointer: String, fromView: Bool) {
        lastPops[pointer] = (ContinuousClock.now, !fromView)
        guard !fromView else { return }
        Task { [weak self] in
            // The job that popped is over.
            if self?.lastPops[pointer]?.sameJob == true { self?.lastPops[pointer]?.sameJob = false }
        }
    }

    /// The session changed the path at `pointer`. SwiftUI drops a change made while the stack's pop
    /// transition runs (macOS shows the path again only from its next change on; UIKit finishes the
    /// pop of a screen SwiftUI reused for the new path), so a change made less than
    /// ``popTransition`` after a pop rebuilds the stack from the session's path once the transition
    /// is over (``scheduleRebuild(_:at:)``). Changes made in the main-actor job of a pop by the
    /// session (`[popToRoot, push]`) reach SwiftUI with the pop, in one update, and rebuild nothing.
    func reconcileAfterPop(_ pointer: String) {
        guard let pop = lastPops[pointer], !pop.sameJob, ContinuousClock.now - pop.at < Self.popTransition else { return }
        scheduleRebuild(pointer, at: pop.at + Self.popTransition)
    }

    /// Rebuilds the stacks of the path at `pointer` at `deadline` (once, however often it is asked
    /// for meanwhile), so they show the session's path.
    func scheduleRebuild(_ pointer: String, at deadline: ContinuousClock.Instant) {
        guard scheduledRebuilds.insert(pointer).inserted else { return }
        Task { [weak self] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard let self else { return }
            scheduledRebuilds.remove(pointer)
            stackRebuilds[pointer, default: 0] &+= 1
        }
    }

    /// How many times the stack at `stack` was rebuilt (``scheduleRebuild(_:at:)``); observed.
    func stackRebuild(of stack: InstancePath) -> Int {
        let plan = renderPlan
        guard let instance = plan.instance(at: stack), let source = plan.source(of: instance) else { return 0 }
        return stackRebuilds[source.pointer, default: 0]
    }

    /// The system started popping the screen `step` of the stack at `stack` (UIKit took it off its
    /// stack), which last rendered with the path revision `revision`: a back is on its way, made on
    /// that path. Its write-back carries this revision, whatever SwiftUI's binding captured since
    /// (SwiftUI reports a late back through the binding of its latest update).
    func backStarted(on stack: InstancePath, at step: InstancePath.Step, revision: PathRevision?) {
        guard let revision else { return }
        backStarts[stack] = (step, revision)
    }

    /// The pop of `step` that ``backStarted(on:at:revision:)`` noted was cancelled (an interactive swipe let
    /// go): it makes no back.
    func backCancelled(on stack: InstancePath, at step: InstancePath.Step) {
        if backStarts[stack]?.step == step { backStarts[stack] = nil }
    }

    /// The system popped a rendered stack's screens (the back button or gesture) down to `path`,
    /// what is left of the path the view showed when the back was made, whose revision
    /// (``navigationRevision(of:)``) is `revision`, or the revision noted when the system started
    /// the pop (``backStarted(on:at:revision:)``) when there is one: writes the path, as the stack's handle.
    /// The write-back is applied only when
    /// - the session changed nothing on that path since the view showed it (`revision` is the
    ///   current one): a back made on a path the stream or the host has replaced since writes
    ///   nothing, even when SwiftUI rebased it onto the new path and that path's screens appeared;
    /// - `path` is a shorter prefix of the path the stack has now (``navigationPath(of:)``), entry by
    ///   entry: a longer path is never written from the view.
    /// A refused write-back makes the stack show the session's path again, at once and, rebuilt,
    /// once the pop's transition is over. Write-backs don't change the revision, so backs made one
    /// after the other are all applied.
    func setNavigationPath(_ path: [InstancePath.Step], of stack: InstancePath, revision: PathRevision?, as lifetime: InstanceLifetime) {
        let plan = renderPlan
        guard lifetime.isLive, let instance = plan.instance(at: stack), let source = plan.source(of: instance),
              source.kind == .navigationStack, let entries = store.peek(at: source.pointer)?.arrayValue else { return }
        let revision = backStarts.removeValue(forKey: stack)?.revision ?? revision
        let current = navigationPath(of: stack)
        guard revision == navigationRevision(of: stack), path.count < current.count, current.starts(with: path) else {
            if path != current {
                Logger.jsonRender.info("stack \(stack.description, privacy: .public): a back made on a path that has changed since is ignored")
                // The stack reads the session's path again now, and is rebuilt from it once the
                // pop's transition is over (the view may have popped a screen it reused).
                navigationRefusals &+= 1
                scheduleRebuild(source.pointer, at: .now + Self.popTransition)
            }
            return
        }
        let outer = writingBack
        writingBack = store.commitDepth
        defer { writingBack = outer }
        write(as: lifetime) { store.set(.array(Array(entries.prefix(path.count))), at: source.pointer) }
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
