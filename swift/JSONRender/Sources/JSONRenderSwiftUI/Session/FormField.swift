import Foundation

/// An input element that participates in validation: it declares `checks` and binds its value
/// with `$bindState` (or, inside a `repeat`, `$bindItem`).
///
/// Validation state is keyed by ``path`` outside a repeat and outside a `Sheet`, so every place
/// that binds one pointer shares it. Inside a repeat (a pushed screen included) or a `Sheet` each
/// instance is its own field, keyed by its instance's lifetime: two rows of one element have
/// independent errors, an item keeps its errors when items are inserted, removed or reordered
/// (``path`` is then where the item is now), and a field of a dismissed sheet or a popped screen
/// marks nothing ever again.
public struct FormField: Sendable, Hashable {
    /// Element key in the spec.
    public var key: String
    /// The bound state pointer.
    public var path: String
    public var config: ValidationConfig
    /// The instance, for a field validated per instance (inside a repeat item or a `Sheet`).
    var instance: InstancePath?
    /// The id of the lifetime the field was issued for (``InstanceLifetime``): the session acts on
    /// the field only while that lifetime lives. `nil` for a field the host built.
    var lifetime: UInt64?
    /// The repeat item the field resolves `$item` / `$index` in.
    var itemScope: RenderPlan.ItemScope?

    /// Effective trigger; the contract default is `submit`.
    public var validateOn: ValidateOn { config.validateOn ?? .submit }

    /// Whether this field renders inside a repeat item (and is validated per item).
    public var isRepeated: Bool { itemScope != nil }

    /// Fields outside a repeat are equal when they bind the same element to the same pointer with
    /// the same checks, so a field the host builds (``init(key:element:)``) equals the session's.
    /// A repeated field is also its instance and the lifetime it was issued for (``lifetime``).
    public static func == (lhs: FormField, rhs: FormField) -> Bool {
        guard lhs.key == rhs.key, lhs.path == rhs.path, lhs.config == rhs.config, lhs.instance == rhs.instance else { return false }
        return lhs.instance == nil || (lhs.lifetime == rhs.lifetime && lhs.itemScope == rhs.itemScope)
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(key)
        hasher.combine(path)
        hasher.combine(config)
        hasher.combine(instance)
        if instance != nil {
            hasher.combine(lifetime)
            hasher.combine(itemScope)
        }
    }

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

    /// The field of one instance of a planned element, validated per instance: inside a repeat
    /// item (`itemScope`) or a `Sheet`.
    init?(key: String, element: Element, instance: InstancePath, itemScope: RenderPlan.ItemScope?) {
        let scope = itemScope.map { RepeatScope(item: nil, index: $0.index, basePath: $0.basePath) }
        self.init(key: key, element: element, scope: scope)
        self.instance = instance
        self.itemScope = itemScope
    }

    /// What validation state is keyed by: the pointer outside a repeat and a `Sheet`; inside one,
    /// the lifetime of the instance, so a record never outlives its item or its sheet's
    /// presentation, or passes to another.
    var validationKey: FieldValidation.Key {
        guard let instance else { return .pointer(path) }
        return lifetime.map(FieldValidation.Key.lifetime) ?? .instance(instance)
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
    /// repeat and a `Sheet`, each instance inside one. Looks only at the plan's field instances (and
    /// their ancestors' visibility), never at which rows a lazy container has realised.
    /// - Parameters:
    ///   - isIncluded: which field instances to list (all by default).
    ///   - lifetime: the lifetime id of a plan instance, for the fields to hold (outside a repeat,
    ///     the field's first included instance's).
    static func fields(
        mounts: inout MountResolver, includeHidden: Bool = false, where isIncluded: (Int) -> Bool = { _ in true },
        lifetime: ((Int) -> UInt64)? = nil
    ) -> [FormField] {
        var listed: Set<String> = []
        var fields: [FormField] = []
        let plan = mounts.plan
        for instance in plan.fieldInstances where (includeHidden || mounts.isMounted(instance)) && isIncluded(instance) {
            let planned = plan.instances[instance]
            guard let element = mounts.spec.elements[planned.key] else { continue }
            if planned.scope != nil || plan.isInsidePresentation(instance, spec: mounts.spec) {
                if var field = FormField(key: planned.key, element: element, instance: plan.path(to: instance), itemScope: planned.scope) {
                    field.lifetime = lifetime?(instance)
                    fields.append(field)
                }
            } else if listed.insert(planned.key).inserted, var field = FormField(key: planned.key, element: element) {
                field.lifetime = lifetime?(instance)
                fields.append(field)
            }

        }
        return fields
    }
}
