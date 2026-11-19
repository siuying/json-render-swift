import Foundation

/// An input element that participates in validation: it declares `checks` and binds its value
/// with `$bindState` (or, inside a `repeat`, `$bindItem`).
///
/// Validation state is keyed by ``path`` outside a repeat, so every place that binds one
/// pointer shares it. Inside a repeat each instance is its own field, keyed by the item it
/// renders rather than its position: two rows of one element have independent errors, and an
/// item keeps its errors when items are inserted, removed or reordered (``path`` is then where
/// the item is now).
public struct FormField: Sendable, Hashable {
    /// Element key in the spec.
    public var key: String
    /// The bound state pointer.
    public var path: String
    public var config: ValidationConfig
    /// The instance, for a field inside a repeat item (its validation key).
    var instance: InstancePath?
    /// The repeat item the field resolves `$item` / `$index` in.
    var itemScope: RenderPlan.ItemScope?

    /// Effective trigger; the contract default is `submit`.
    public var validateOn: ValidateOn { config.validateOn ?? .submit }

    /// Whether this field renders inside a repeat item (and is validated per item).
    public var isRepeated: Bool { instance != nil }

    /// Props that carry an input's value binding, in priority order.
    static let valueProps = ["value", "isOn", "selection"]

    public init?(key: String, element: Element) {
        self.init(key: key, element: element, scope: nil)
    }

    /// The field of an element resolving in `scope` (`$bindItem` binds to the item).
    init?(key: String, element: Element, scope: RepeatScope?) {
        guard let config = element.validationConfig, let path = Self.boundPath(of: element, scope: scope) else { return nil }
        self.key = key
        self.path = path
        self.config = config
    }

    /// The field of an instance of a planned element: per instance inside a repeat item.
    init?(key: String, element: Element, instance: InstancePath, itemScope: RenderPlan.ItemScope?) {
        let scope = itemScope.map { RepeatScope(item: nil, index: $0.index, basePath: $0.basePath) }
        self.init(key: key, element: element, scope: scope)
        if itemScope != nil {
            self.instance = instance
            self.itemScope = itemScope
        }
    }

    /// What validation state is keyed by.
    var validationKey: FieldValidation.Key {
        instance.map(FieldValidation.Key.instance) ?? .pointer(path)
    }

    /// The `$bindState` (or, in `scope`, `$bindItem`) pointer of the element's value prop.
    static func boundPath(of element: Element, scope: RepeatScope? = nil) -> String? {
        let bindings = Expressions.bindings(in: element.props, scope: scope)
        for prop in valueProps {
            if let path = bindings[prop] { return path }
        }
        return bindings.sorted(by: { $0.key < $1.key }).first?.value
    }

    /// Fields the renderer mounts within `limits`, in render order: elements in the
    /// ``RenderPlan`` whose own and ancestors' `visible` conditions pass (what validation
    /// covers), or every element in the plan when `includeHidden`.
    static func fields(
        in spec: Spec, state: JSONValue, includeHidden: Bool = false, limits: RenderLimits = .standard
    ) -> [FormField] {
        var mounts = MountResolver(plan: RenderPlan(spec: spec, state: state, limits: limits), spec: spec, state: state)
        return fields(mounts: &mounts, includeHidden: includeHidden)
    }

    /// Fields among the instances of `mounts.plan`, in render order: each key once outside a
    /// repeat, each instance inside one. Looks only at the plan's field instances (and their
    /// ancestors' visibility), never at which rows a lazy container has realised.
    static func fields(mounts: inout MountResolver, includeHidden: Bool = false) -> [FormField] {
        var listed: Set<String> = []
        var fields: [FormField] = []
        let plan = mounts.plan
        for instance in plan.fieldInstances where includeHidden || mounts.isMounted(instance) {
            let planned = plan.instances[instance]
            guard let element = mounts.spec.elements[planned.key] else { continue }
            if let itemScope = planned.scope {
                if let field = FormField(key: planned.key, element: element, instance: plan.path(to: instance), itemScope: itemScope) {
                    fields.append(field)
                }
            } else if listed.insert(planned.key).inserted, let field = FormField(key: planned.key, element: element) {
                fields.append(field)
            }
        }
        return fields
    }
}
