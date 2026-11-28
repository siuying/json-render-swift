import Foundation
import OSLog

extension FormSession {
    // MARK: Watchers

    /// Fires `watch` bindings of mounted (visible, within ``renderLimits``) watchers whose
    /// watched value changed, in render order.
    ///
    /// A watcher is an element, once per logical repeat item it renders in (an element shared by
    /// several parents, or placed under two repeats that reach the same array, is one watcher).
    /// Each runs one chain at a time (a newer change cancels the older chain), holding the lifetimes
    /// of its placements (the instance it started from first); its `$item` / `$index` params
    /// resolve, at each binding, against where its item is then, through a placement still live;
    /// and the chain stops once all of those lifetimes ended, no instance of it mounts (the element
    /// or its item is removed or hidden), or a new root is loaded.
    ///
    /// Only the plan's watched pointers are compared and only the instances of watchers of
    /// elements watching a changed one are checked; each element's triggered bindings are worked
    /// out once, not once per row. So the cost follows the watchers of the changed pointers, not
    /// the size of the spec or the number of pointers the rows watch.
    ///
    /// Watchers that change state make cascades (``WatcherCascade``): every change made while a
    /// watcher chain runs (by the chain, across its awaits and the chains it runs, or by an observer
    /// it set off) belongs to the cascade of that chain; any other change (the user, the host, a
    /// stream update, an event's chain) starts a new one. One cascade starts at most
    /// ``RenderLimits/maxCascadeRuns`` watcher runs in total, whichever watchers they are; past
    /// that no watcher starts in it, so watchers toggling each other's state, presenting and
    /// dismissing a sheet, or re-pushing their own screen (a new watcher each time) stop, while a
    /// finite workflow within the budget runs to its end. Each run is a task of its own, so the
    /// main actor (and the UI) gets a turn between runs.
    func fireWatchers(_ change: StateStore.Change) {
        guard var mounts = mountResolver(state: change.newState) else { return }
        let plan = mounts.plan
        let changed = Set(plan.watchingKeys.keys.filter { change.oldState.value(at: $0) != change.newState.value(at: $0) })
        guard !changed.isEmpty else { return }
        var keys: [String] = []
        var seen: Set<String> = []
        for pointer in changed {
            for key in plan.watchingKeys[pointer] ?? [] where seen.insert(key).inserted { keys.append(key) }
        }
        // Each watcher starts at its first mounted instance, in render order.
        var due: [(instance: Int, watcher: RenderPlan.WatcherID)] = []
        var triggered: [String: [ActionBinding]] = [:]
        for key in keys {
            guard let element = mounts.spec.elements[key] else { continue }
            triggered[key] = element.watch.keys.filter(changed.contains).sorted().flatMap { element.watch[$0] ?? [] }
            for watcher in plan.watchersByKey[key] ?? [] {
                #if DEBUG
                watcherDispatchSteps += 1
                #endif
                guard let instance = mounts.firstMounted(watcher) else { continue }
                due.append((instance, watcher))
            }
            #if DEBUG
            watcherDispatchSteps += element.watch.count
            #endif
        }
        let cascade = WatcherCascade.current ?? WatcherCascade()
        let spec = mounts.spec
        for (instance, watcher) in due.sorted(by: { $0.instance < $1.instance }) {
            #if DEBUG
            let wasExhausted = cascade.isExhausted
            #endif
            guard cascade.admit(watcher, limit: renderLimits.maxCascadeRuns) else {
                #if DEBUG
                if !wasExhausted { exhaustedCascades += 1 }
                #endif
                continue
            }
            // A watcher in a repeat item or a navigation boundary (``actsAsInstance(_:)``) acts for
            // the item its placements render now: through its first mounted instance, then through
            // any other placement still rendering that item on the same screen (inside the same
            // navigation boundary instance, so it ends with it: a sheet, a pushed screen, a tab, a
            // split-view column). In a sheet it acts for its presentation, so its own dismissal is
            // its own step.
            var origin: ActionOrigin?
            if actsAsInstance(plan.path(to: instance)) {
                let screen = navigationBoundary(of: instance, in: plan, spec: spec)
                let others = (plan.watcherInstances[watcher] ?? []).filter {
                    $0 != instance && navigationBoundary(of: $0, in: plan, spec: spec) == screen
                }
                origin = self.origin(for: ([instance] + others).map { lifetime(at: plan.path(to: $0)) })
            }
            startWatcher(watcher, origin: origin, trigger: plan.path(to: instance), bindings: triggered[watcher.key] ?? [], cascade: cascade)
        }
        #if DEBUG
        watcherMountChecks += mounts.evaluated
        #endif
    }

    private func startWatcher(
        _ watcher: RenderPlan.WatcherID, origin: ActionOrigin?, trigger: InstancePath, bindings: [ActionBinding], cascade: WatcherCascade
    ) {
        watchTasks[watcher]?.task.cancel()
        let id = UUID()
        let generation = generation
        let task = Task { [weak self] in
            guard let self else { return }
            // What the chain changes belongs to its cascade.
            await WatcherCascade.$current.withValue(cascade) {
                await actions.run(
                    bindings,
                    origin: origin,
                    trigger: trigger,
                    while: {
                        // Its own step removed its item: like an event's chain, it goes on with the
                        // item's last data until a newer run supersedes it or a new root loads.
                        if origin?.retiredItself == true { return !Task.isCancelled && generation == self.generation }
                        return origin?.isLive != false && self.isWatcherCurrent(watcher, generation: generation)
                    }
                )
            }
            if watchTasks[watcher]?.id == id { watchTasks[watcher] = nil }
        }
        watchTasks[watcher] = ChainTask(id: id, task: task, origin: origin)
    }

    /// Whether a watcher chain may go on: same root, the element still watches and one of the
    /// watcher's instances mounts. Checks only those instances and their ancestors.
    private func isWatcherCurrent(_ watcher: RenderPlan.WatcherID, generation: Int) -> Bool {
        guard !Task.isCancelled, generation == self.generation, spec?.elements[watcher.key]?.watch.isEmpty == false,
              var mounts = mountResolver() else {
            return false
        }
        #if DEBUG
        defer { watcherMountChecks += mounts.evaluated }
        #endif
        return mounts.firstMounted(watcher) != nil
    }

    /// Cancels the watcher chains `shouldCancel` picks; with `sparingOwnRemovals`, not those whose
    /// own step is running or retired their item (``ChainTask/isOwnRemoval``).
    func cancelWatchers(sparingOwnRemovals: Bool = false, where shouldCancel: (RenderPlan.WatcherID) -> Bool) {
        for (watcher, entry) in watchTasks where shouldCancel(watcher) && !(sparingOwnRemovals && entry.isOwnRemoval) {
            entry.task.cancel()
            watchTasks[watcher] = nil
        }
    }

    // MARK: Container chains

    /// Runs a container's lifecycle event (e.g. `endReached`) as a chain that a newer run of the
    /// same event on the same container supersedes, and that stops once the container's instance
    /// ends (it left the plan) or a new root is loaded. Params resolve against the container's
    /// repeat item, like an event's (``ActionOrigin``).
    func runContainerEvent(_ event: String, key: String, container lifetime: InstanceLifetime) {
        guard lifetime.isLive, let bindings = spec?.elements[key]?.on[event] else { return }
        let path = lifetime.path
        let chain = ContainerChain(path: path, event: event)
        containerTasks[chain]?.task.cancel()
        let id = UUID()
        let generation = generation
        let origin = actsAsInstance(path) ? origin(for: lifetime) : nil
        let task = Task { [weak self] in
            guard let self else { return }
            await actions.run(
                bindings,
                origin: origin,
                trigger: path,
                while: {
                    // A chain whose own step removed the container's item goes on (``ActionOrigin``).
                    !Task.isCancelled && generation == self.generation && self.containerTasks[chain]?.id == id
                        && (lifetime.isLive || origin?.retiredItself == true)
                }
            )
            if containerTasks[chain]?.id == id { containerTasks[chain] = nil }
        }
        containerTasks[chain] = ChainTask(id: id, task: task, origin: origin)
    }

    /// Whether every row of the collection at `container` is planned: neither its own children nor,
    /// in a `List`, the rows of any of its `Section`s (a trailing one included) are cut off by the
    /// render limits. Reading it observes those cut-offs, so an end trigger re-checks when a limit
    /// change clears one while its row stays on screen.
    func collectionIsComplete(_ container: InstancePath) -> Bool {
        guard let node = planNode(at: container), !node.isCut else { return false }
        for child in node.children where spec?.elements[child.key]?.type == "Section" {
            if planNode(at: container.appending(child.key, item: child.item))?.isCut == true { return false }
        }
        return true
    }

    /// A container's last visible row appeared (`row`: that row's lifetime as the view rendering it
    /// had it, inside the container or one of its sections): runs its `endReached` bindings, once
    /// per distinct end (per container lifetime, end row lifetime and row count), superseding a run
    /// still in progress. Nothing runs for a row whose lifetime ended or that is not the
    /// container's end now (``endRow(of:)``: a late callback from a retired or superseded row), or
    /// while the collection is incomplete (``collectionIsComplete(_:)``) or any container between
    /// it and the row has children cut off: more items could not show.
    func containerEndReached(key: String, container lifetime: InstanceLifetime, row: InstanceLifetime) {
        let path = lifetime.path
        let last = row.path
        guard lifetime.isLive, row.isLive, last.count > path.count, collectionIsComplete(path),
              let end = endRow(of: path), end.path == last else { return }
        for depth in path.count..<last.count {
            let ancestor = InstancePath(scope: last.scope, steps: Array(last.steps.prefix(depth)))
            if planNode(at: ancestor)?.isCut != false { return }
        }
        let token = EndReachedToken(container: lifetime.id, row: row.id, count: end.count)
        guard endReachedTokens[path] != token else { return }
        endReachedTokens[path] = token
        runContainerEvent("endReached", key: key, container: lifetime)
    }

    /// The row whose appearance runs the collection's `endReached` now, with the row count it is
    /// the end of: the last visible repeat item row (else the last visible row); in a `List`, the
    /// list's own last visible item row, else the last visible item row of its last `Section` that
    /// has one (counting that section's item rows), else its last visible row that is not a
    /// `Section`. Mirrors what the collection views render as the end.
    func endRow(of container: InstancePath) -> (path: InstancePath, count: Int)? {
        guard let node = planNode(at: container), let key = container.steps.last?.key else { return nil }
        guard spec?.elements[key]?.type == "List" else {
            return lastVisibleRow(of: node, parent: container).map { (container.appending($0.key, item: $0.item), node.rowCount) }
        }
        return listEnd(of: node, parent: container)
    }

    private func listEnd(of node: PlanNode, parent: InstancePath) -> (path: InstancePath, count: Int)? {
        let isSection = { (child: PlannedChild) in self.spec?.elements[child.key]?.type == "Section" }
        let spec = spec
        let visible = node.children.filter {
            !$0.isAttachment(in: spec, screenSemantics: hasScreenSemantics) && visibleInstance(key: $0.key, item: $0.item, scope: $0.scope, itemFilter: $0.itemFilter, parent: parent, readsItem: false) != nil
        }
        let itemRows = visible.filter { $0.item != nil && !isSection($0) }
        if let last = itemRows.last { return (parent.appending(last.key, item: last.item), itemRows.count) }
        for section in visible.reversed() where isSection(section) {
            let path = parent.appending(section.key, item: section.item)
            guard let sectionNode = planNode(at: path), lastVisibleRow(of: sectionNode, parent: path)?.item != nil else { continue }
            return listEnd(of: sectionNode, parent: path)
        }
        guard let last = visible.last, !isSection(last) else { return nil }
        return (parent.appending(last.key, item: last.item), visible.count)
    }

    /// Cancels the container chains `shouldCancel` picks; with `sparingOwnRemovals`, not those whose
    /// own step is running or retired their item (``ChainTask/isOwnRemoval``).
    func cancelContainerChains(sparingOwnRemovals: Bool = false, where shouldCancel: (InstancePath) -> Bool) {
        for (chain, entry) in containerTasks where shouldCancel(chain.path) && !(sparingOwnRemovals && entry.isOwnRemoval) {
            entry.task.cancel()
            containerTasks[chain] = nil
        }
    }
}

/// A running watcher or container chain.
struct ChainTask {
    let id: UUID
    let task: Task<Void, Never>
    /// The repeat item it acts for; `nil` outside a repeat.
    let origin: ActionOrigin?

    /// Whether the chain is in one of its own state steps, or one of them retired its item: a
    /// re-plan doesn't cancel it then (its currentness check decides, ``ActionOrigin``).
    @MainActor var isOwnRemoval: Bool {
        origin.map { $0.isRunningOwnStep || $0.retiredItself } ?? false
    }
}

/// What `endReached` last ran for, per container.
struct EndReachedToken: Hashable {
    /// The container's lifetime (a new lifetime at the same path starts afresh).
    let container: UInt64
    /// The end row's lifetime: another lifetime at the same path (another item, or the same item
    /// after its lifetime ended) is another end.
    let row: UInt64
    let count: Int
}

/// A container's lifecycle event chain (one at a time per container and event).
struct ContainerChain: Hashable {
    let path: InstancePath
    let event: String
}

/// The watcher chains one change outside any watcher led to, directly or through changes those
/// chains (or the observers they set off) made: the work budget of a cascade of watchers. One
/// cascade starts at most ``RenderLimits/maxCascadeRuns`` watcher runs in total, so it is bounded
/// whatever the spec's watchers do to each other's state, and however often a watcher gets a new
/// identity (a screen popped and pushed again). The cascade a change belongs to is a task-local
/// value set while a watcher chain runs; unstructured tasks a chain starts inherit it.
@MainActor
final class WatcherCascade {
    @TaskLocal static var current: WatcherCascade?

    /// Watcher runs started.
    private(set) var runs = 0
    /// Whether a run was refused (the diagnostic is logged once).
    private(set) var isExhausted = false
    #if DEBUG
    /// Watcher runs refused (instrumentation for tests).
    private(set) var refused = 0
    #endif

    /// Whether `watcher` may run once more in this cascade, which may start `limit` runs in all;
    /// counts the run when it may.
    func admit(_ watcher: RenderPlan.WatcherID, limit: Int) -> Bool {
        guard runs < limit else {
            if !isExhausted {
                isExhausted = true
                Logger.jsonRender.warning(
                    "watch \(watcher.key, privacy: .public): one change set off \(self.runs) watcher runs; no more run for it (RenderLimits.maxCascadeRuns)"
                )
            }
            #if DEBUG
            refused += 1
            #endif
            return false
        }
        runs += 1
        return true
    }
}
