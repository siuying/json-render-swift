import Foundation

/// An input element that participates in validation: it declares `checks` and binds
/// its value with `$bindState`. Validation state is keyed by ``path``.
public struct FormField: Sendable, Hashable {
    /// Element key in the spec.
    public var key: String
    /// The bound state pointer (validation key).
    public var path: String
    public var config: ValidationConfig

    /// Effective trigger; the contract default is `submit`.
    public var validateOn: ValidateOn { config.validateOn ?? .submit }

    /// Props that carry an input's value binding, in priority order.
    static let valueProps = ["value", "isOn", "selection"]

    public init?(key: String, element: Element) {
        guard let config = element.validationConfig, let path = Self.boundPath(of: element) else { return nil }
        self.key = key
        self.path = path
        self.config = config
    }

    /// The `$bindState` pointer of the element's value prop.
    static func boundPath(of element: Element) -> String? {
        let bindings = Expressions.bindings(in: element.props)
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
        var mounts = MountResolver(plan: RenderPlan(spec: spec, limits: limits), spec: spec, state: state)
        return fields(mounts: &mounts, includeHidden: includeHidden)
    }

    /// Fields among the instances of `mounts.plan`, each key once, in render order. Looks only at
    /// the plan's field instances (and their ancestors' visibility).
    static func fields(mounts: inout MountResolver, includeHidden: Bool = false) -> [FormField] {
        var listed: Set<String> = []
        var fields: [FormField] = []
        for instance in mounts.plan.fieldInstances where includeHidden || mounts.isMounted(instance) {
            let key = mounts.plan.instances[instance].key
            guard listed.insert(key).inserted, let element = mounts.spec.elements[key],
                  let field = FormField(key: key, element: element) else { continue }
            fields.append(field)
        }
        return fields
    }
}
