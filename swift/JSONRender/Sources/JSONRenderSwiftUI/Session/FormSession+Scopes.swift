import Foundation
import OSLog

extension FormSession {
    // MARK: Submit scope

    /// The fields `submit` validates when the instance at `trigger` started it, with `scope` (an
    /// element key) overriding the default.
    ///
    /// The scope is an instance: the planned instance of `scope` nearest to the trigger, or by
    /// default the nearest validation boundary enclosing the trigger: a `Form`, else the screen it is
    /// on (a `Tab`, a `Sheet`, a pushed `NavigationDestination`), else the whole plan. Validated are
    /// the visible fields (``visibleFields``) inside the scope, except
    /// - fields on another screen inside it: below a `Sheet` or a pushed `NavigationDestination`
    ///   nested in the scope (each submits its own fields);
    /// - fields in a `Tab` that is not its `TabView`'s selected tab, wherever it is: a field the user
    ///   can't see never blocks a submit.
    ///
    /// A plain form (one `Form`, no screens) validates every visible field, as it always has.
    func submitFields(trigger: InstancePath?, scope key: String?) -> [FormField] {
        guard var mounts = mountResolver(), let spec = storedSpecValue else { return [] }
        let plan = mounts.plan
        let state = store.peek(at: "") ?? .object([:])
        let origin = trigger.flatMap(plan.instance(at:))
        let type = { (instance: Int) in spec.elements[plan.instances[instance].key]?.type }
        var root: Int?
        if let key, plan.instancesByKey[key] != nil {
            root = target(type: spec.elements[key]?.type ?? "", key: key, near: origin, in: plan)
        } else {
            if let key { Logger.jsonRender.warning("submit: scope \(key, privacy: .public) is not rendered; using the default scope") }
            var current = origin
            while let index = current, root == nil {
                if let type = type(index), NavigationElements.validationBoundaries.contains(type) { root = index }
                current = plan.instances[index].parent
            }
        }
        var selected: [Int: Bool] = [:]
        let eligible = { (field: Int) -> Bool in
            // Whether the walk up from the field has reached the scope (never, for the whole plan).
            var reached = false
            var current: Int? = field
            while let index = current {
                if index == root { reached = true }
                let kind = type(index)
                if !reached, index != field, kind == NavigationElements.sheet || kind == NavigationElements.destination { return false }
                if kind == NavigationElements.tab {
                    if selected[index] == nil { selected[index] = self.isSelectedTab(index, in: plan, spec: spec, state: state) }
                    if selected[index] == false { return false }
                }
                current = plan.instances[index].parent
            }
            return root == nil || reached
        }
        return FormField.fields(mounts: &mounts, where: eligible, lifetime: { instance in
            self.lifetime(at: plan.path(to: instance)).id
        })
    }

    /// Validates the fields `submit` covers (``submitFields(trigger:scope:)``); `true` when all pass.
    func validateForSubmit(trigger: InstancePath?, scope: String?) -> Bool {
        var allValid = true
        for field in submitFields(trigger: trigger, scope: scope) where !validate(field).valid {
            allValid = false
        }
        return allValid
    }

    /// Whether the `Tab` instance `tab` is its `TabView`'s selected tab, as the tab view shows it:
    /// the tab whose value equals the tab view's `selection` (bound or unbound), else (nothing
    /// selected, or a value no tab has) the first tab. A `Tab` outside a `TabView` counts as selected.
    func isSelectedTab(_ tab: Int, in plan: RenderPlan, spec: Spec, state: JSONValue) -> Bool {
        guard let parent = plan.instances[tab].parent, let tabView = spec.elements[plan.instances[parent].key],
              tabView.type == NavigationElements.tabView else { return true }
        let tabs = plan.children[parent].filter { spec.elements[plan.instances[$0].key]?.type == NavigationElements.tab }
        let value = { (instance: Int) in
            JS.toString(NavigationElements.tabValue(key: plan.instances[instance].key, element: spec.elements[plan.instances[instance].key]!))
        }
        let selection = tabSelection(parent, element: tabView, in: plan, state: state).map(JS.toString)
        let selected = tabs.first { value($0) == selection } ?? tabs.first
        return selected == tab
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
