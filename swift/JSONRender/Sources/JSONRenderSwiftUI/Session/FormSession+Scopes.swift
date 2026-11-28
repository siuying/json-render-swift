import Foundation
import OSLog

extension FormSession {
    // MARK: Submit scope

    /// The fields `submit` validates when the instance at `trigger` started it, with `scope` (an
    /// element key) overriding the default.
    ///
    /// The scope is an instance: the planned instance of `scope` nearest to the trigger (any element,
    /// a `Form` included), or by default the nearest navigation boundary enclosing the trigger
    /// (``navigationBoundary(of:in:spec:)``: the presented `Sheet`, the pushed screen, the `Tab` or
    /// the split-view column it is in), else the whole plan. A `Form` is no boundary, so a spec
    /// without navigation validates every visible field, as plain forms always did. Validated are
    /// the visible fields (``visibleFields``) inside the scope, except
    /// - fields on another screen inside it: below a `Sheet` or a pushed `NavigationDestination`
    ///   nested in the scope (each submits its own fields);
    /// - fields in a `Tab` that is not the tab its `TabView` shows (``shownTab(of:in:mounts:)``),
    ///   wherever it is: a field the user can't see never blocks a submit.
    func submitFields(trigger: InstancePath?, scope key: String?) -> [FormField] {
        guard var mounts = mountResolver(), let spec = storedSpecValue else { return [] }
        let plan = mounts.plan
        let origin = trigger.flatMap(plan.instance(at:))
        let type = { (instance: Int) in spec.elements[plan.instances[instance].key]?.type }
        var root: Int?
        if let key, plan.instancesByKey[key] != nil {
            root = target(type: spec.elements[key]?.type ?? "", key: key, near: origin, in: plan)
        } else {
            if let key { Logger.jsonRender.warning("submit: scope \(key, privacy: .public) is not rendered; using the default scope") }
            root = origin.flatMap { navigationBoundary(of: $0, in: plan, spec: spec) }
        }
        var tabMounts = MountResolver(plan: plan, spec: spec, state: mounts.state)
        var shown: [Int: Int?] = [:]
        let eligible = { (field: Int) -> Bool in
            // Whether the walk up from the field has reached the scope (never, for the whole plan).
            var reached = false
            var current: Int? = field
            while let index = current {
                if index == root { reached = true }
                let kind = type(index)
                if !reached, index != field, kind == NavigationElements.sheet || kind == NavigationElements.destination { return false }
                if kind == NavigationElements.tab, let tabView = plan.instances[index].parent,
                   type(tabView) == NavigationElements.tabView {
                    if shown[tabView] == nil { shown[tabView] = self.shownTab(of: tabView, in: plan, mounts: &tabMounts) }
                    if shown[tabView] != .some(index) { return false }
                }
                current = plan.instances[index].parent
            }
            return root == nil || reached
        }
        return FormField.fields(mounts: &mounts, where: eligible, lifetime: { instance in
            self.lifetime(at: plan.path(to: instance)).id
        })
    }

    /// The nearest navigation boundary enclosing `instance` (itself included): a `Sheet` (planned
    /// content means presented), a pushed `NavigationDestination`, a `Tab`, or a column of a
    /// `NavigationSplitView`; `nil` outside all of them, and always `nil` for a plan without screen
    /// semantics (``FormSession/hasScreenSemantics``), where those names are ordinary types.
    func navigationBoundary(of instance: Int, in plan: RenderPlan, spec: Spec) -> Int? {
        guard plan.screenSemantics else { return nil }
        var current: Int? = instance
        while let index = current {
            let parent = plan.instances[index].parent
            if let type = spec.elements[plan.instances[index].key]?.type, NavigationElements.screenBoundaries.contains(type) { return index }
            if let parent, spec.elements[plan.instances[parent].key]?.type == NavigationElements.splitView { return index }
            current = parent
        }
        return nil
    }

    /// Validates the fields `submit` covers (``submitFields(trigger:scope:)``); `true` when all pass.
    func validateForSubmit(trigger: InstancePath?, scope: String?) -> Bool {
        var allValid = true
        for field in submitFields(trigger: trigger, scope: scope) where !validate(field).valid {
            allValid = false
        }
        return allValid
    }

    /// The `Tab` children of the `TabView` instance `tabView` that show (they mount: visible, as
    /// is the tab view), in order, and the one shown: the tab whose value equals the tab view's
    /// `selection` (bound or unbound; compared as JS strings), else (nothing selected, a value no
    /// visible tab has) the first visible tab. The one rule for rendering the tab view, writing a
    /// selection back and `submit`.
    func tabs(of tabView: Int, in plan: RenderPlan, mounts: inout MountResolver) -> (visible: [Int], shown: Int?) {
        let spec = mounts.spec
        guard let element = spec.elements[plan.instances[tabView].key], element.type == NavigationElements.tabView else { return ([], nil) }
        let visible = plan.children[tabView].filter { child in
            guard let tab = spec.elements[plan.instances[child].key], tab.type == NavigationElements.tab else { return false }
            return mounts.isMounted(child)
        }
        let selection = tabSelection(tabView, element: element, in: plan, state: mounts.state).map(JS.toString)
        let shown = visible.first { tabValue(of: $0, in: plan, spec: spec).map(JS.toString) == selection } ?? visible.first
        return (visible, shown)
    }

    /// The tabs the `TabView` at `path` shows and the one it shows (``tabs(of:in:mounts:)``), as
    /// steps below `path`. Reads state without observing it.
    func shownTabs(at path: InstancePath) -> (visible: [InstancePath.Step], shown: InstancePath.Step?) {
        guard var mounts = mountResolver(), let tabView = mounts.plan.instance(at: path) else { return ([], nil) }
        let plan = mounts.plan
        let tabs = tabs(of: tabView, in: plan, mounts: &mounts)
        let step = { (tab: Int) in InstancePath.Step(key: plan.instances[tab].key, item: plan.instances[tab].item) }
        return (tabs.visible.map(step), tabs.shown.map(step))
    }

    /// The shown tab of `tabView` (``tabs(of:in:mounts:)``).
    func shownTab(of tabView: Int, in plan: RenderPlan, mounts: inout MountResolver) -> Int? {
        tabs(of: tabView, in: plan, mounts: &mounts).shown
    }

    /// The value the `Tab` instance `tab` is selected by.
    func tabValue(of tab: Int, in plan: RenderPlan, spec: Spec) -> JSONValue? {
        let key = plan.instances[tab].key
        return spec.elements[key].map { NavigationElements.tabValue(key: key, element: $0) }
    }

    /// Whether the `Tab` instance `tab` is the tab its `TabView` shows (``tabs(of:in:mounts:)``). A
    /// `Tab` outside a `TabView` counts as shown.
    func isSelectedTab(_ tab: Int, in plan: RenderPlan, spec: Spec, state: JSONValue) -> Bool {
        guard let parent = plan.instances[tab].parent, spec.elements[plan.instances[parent].key]?.type == NavigationElements.tabView else {
            return true
        }
        var mounts = MountResolver(plan: plan, spec: spec, state: state)
        return shownTab(of: parent, in: plan, mounts: &mounts) == tab
    }

    /// A `TabView` instance's selection: its bound value, its unbound value, or its literal prop.
    func tabSelection(_ tabView: Int, element: Element, in plan: RenderPlan, state: JSONValue) -> JSONValue? {
        let scope = scope(of: tabView, in: plan, state: state)
        let value: JSONValue?
        if let pointer = NavigationElements.boundPointer("selection", of: element, scope: scope) {
            value = state.value(at: pointer)
        } else {
            value = localValues.value("selection", at: plan.path(to: tabView))
                ?? Expressions.resolve(element.props["selection"], state: state, scope: scope)
        }
        return value == .null ? nil : value
    }
}
