import Foundation

extension FormSession {
    // MARK: Watchers

    /// Fires `watch` bindings of mounted (visible, within ``renderLimits``) watchers whose
    /// watched value changed, in render order.
    ///
    /// A watcher is an element, once per repeat item it renders in (an element shared by several
    /// parents is one watcher). Each runs one chain at a time (a newer change cancels the older
    /// chain); its `$item` / `$index` params resolve, at each binding, against where its item is
    /// then; and the chain stops once no instance of it mounts (the element or its item is
    /// removed or hidden) or a new root is loaded.
    ///
    /// Only the plan's watched pointers are compared and only the instances of watchers of
    /// elements watching a changed one are checked; each element's triggered bindings are worked
    /// out once, not once per row. So the cost follows the watchers of the changed pointers, not
    /// the size of the spec or the number of pointers the rows watch.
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
        for (_, watcher) in due.sorted(by: { $0.instance < $1.instance }) {
            startWatcher(watcher, bindings: triggered[watcher.key] ?? [])
        }
        #if DEBUG
        watcherMountChecks += mounts.evaluated
        #endif
    }

    private func startWatcher(_ watcher: RenderPlan.WatcherID, bindings: [ActionBinding]) {
        watchTasks[watcher]?.task.cancel()
        let id = UUID()
        let generation = generation
        let task = Task { [weak self] in
            guard let self else { return }
            await actions.run(
                bindings,
                origin: watcher.items.isEmpty ? nil : origin(for: watcher),
                while: { self.isWatcherCurrent(watcher, generation: generation) }
            )
            if watchTasks[watcher]?.id == id { watchTasks[watcher] = nil }
        }
        watchTasks[watcher] = (id, task)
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

    /// The origin of a watcher's chain: its item, where it is now. Every instance of a watcher
    /// renders the same logical item (``RenderPlan/WatcherID``), so any planned one locates it;
    /// whether one still mounts is the chain's currentness check.
    private func origin(for watcher: RenderPlan.WatcherID) -> ActionOrigin {
        ActionOrigin(store: store, locate: { [weak self] in
            guard let self, let instance = renderPlan.watcherInstances[watcher]?.first,
                  let scope = renderPlan.instances[instance].scope else { return nil }
            return ActionOrigin.Location(scope: scope, isAmbiguous: renderPlan.hasAmbiguousIdentity(instance))
        })
    }

    func cancelWatchers(where shouldCancel: (RenderPlan.WatcherID) -> Bool) {
        for (watcher, entry) in watchTasks where shouldCancel(watcher) {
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
        let origin = path.items.isEmpty ? nil : origin(for: lifetime)
        let task = Task { [weak self] in
            guard let self else { return }
            await actions.run(
                bindings,
                origin: origin,
                while: {
                    !Task.isCancelled && generation == self.generation && self.containerTasks[chain]?.id == id
                        && lifetime.isLive
                }
            )
            if containerTasks[chain]?.id == id { containerTasks[chain] = nil }
        }
        containerTasks[chain] = (id, task)
    }

    /// A container's last visible row appeared (`last`, its full path, inside the container or one
    /// of its sections): runs its `endReached` bindings, once per distinct last row and row count,
    /// superseding a run still in progress. Nothing runs while the container, or any container
    /// between it and the row, has children cut off by the render limits: more items could not
    /// show.
    func containerEndReached(key: String, container lifetime: InstanceLifetime, last: InstancePath, count: Int) {
        let path = lifetime.path
        guard lifetime.isLive, last.count > path.count else { return }
        for depth in path.count..<last.count {
            let ancestor = InstancePath(scope: last.scope, steps: Array(last.steps.prefix(depth)))
            if planNode(at: ancestor)?.isCut != false { return }
        }
        let token = EndReachedToken(last: last, count: count)
        guard endReachedTokens[path] != token else { return }
        endReachedTokens[path] = token
        runContainerEvent("endReached", key: key, container: lifetime)
    }

    func cancelContainerChains(where shouldCancel: (InstancePath) -> Bool) {
        for (chain, entry) in containerTasks where shouldCancel(chain.path) {
            entry.task.cancel()
            containerTasks[chain] = nil
        }
    }
}

/// What `endReached` last ran for, per container.
struct EndReachedToken: Hashable {
    /// The full path of the last row (so a row in another section is another end).
    let last: InstancePath
    let count: Int
}

/// A container's lifecycle event chain (one at a time per container and event).
struct ContainerChain: Hashable {
    let path: InstancePath
    let event: String
}
