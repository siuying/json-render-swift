/// What a native renderer implements of its catalog component: the prop keys it reads (with the
/// string values it understands for enum props), the events it emits, whether it renders
/// children, and which props bind two-way.
///
/// Built-in renderers declare one per catalog they are registered for. The tests compare them
/// with the contract generated from the TypeScript catalogs (`pnpm gen:contract`), so a prop,
/// enum value, event or binding added on only one side fails a test. The screen style
/// modifiers are applied by the renderer for every component and are not repeated here.
struct ComponentContract: Hashable, Sendable {
    /// Prop key → accepted string values (empty for props that are not enums).
    var props: [String: Set<String>]
    var events: Set<String>
    var acceptsChildren: Bool
    var bindable: Set<String>

    init(
        props: [String: Set<String>],
        events: Set<String> = [],
        acceptsChildren: Bool = false,
        bindable: Set<String> = []
    ) {
        self.props = props
        self.events = events
        self.acceptsChildren = acceptsChildren
        self.bindable = bindable
    }

    /// A copy with more props (e.g. screen-only additions to a forms component).
    func adding(_ more: [String: Set<String>]) -> ComponentContract {
        var copy = self
        copy.props.merge(more) { $1 }
        return copy
    }

    /// A copy without some props.
    func removing(_ keys: String...) -> ComponentContract {
        var copy = self
        for key in keys { copy.props[key] = nil }
        return copy
    }
}

/// The catalog a renderer shared by both registries is registered for. It is fixed at
/// registration, and the renderer reads only that catalog's props: ``ComponentRegistry/standard``
/// renders exactly the forms catalog, ``ComponentRegistry/screen`` the screen catalog.
enum CatalogVariant: Sendable {
    case forms, screen
}

/// Validation props every forms input declares; the runtime reads them from the element, not
/// the renderer.
let validationProps: [String: Set<String>] = ["checks": [], "enabled": [], "validateOn": ["change", "blur", "submit"]]
