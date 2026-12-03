import Foundation

/// The component types that structure an app in the `swiftui-screen` catalog, and how the runtime
/// reads them. Navigation is state: where the user is (a stack's path, the selected tab, whether a
/// sheet is presented) lives at spec-declared pointers, so it streams, binds, resets and is read and
/// written by the host and by actions like any other state.
///
/// - A `NavigationStack`'s `path` is an array of entries `{ "id", "route", "params"? }` at the
///   pointer its `path` prop binds. The plan expands it like a keyed `repeat` (``RenderPlan``): one
///   item per entry, identified by its `id`, rendering the `NavigationDestination` child whose
///   `route` matches; inside it `$item` is the entry (`{ "$item": "params/id" }`). Popping removes
///   the entry, and with it the lifetimes of everything on that screen.
/// - A `Sheet`'s children are planned only while its `isPresented` (or `item`) is set, so dismissing
///   it ends the lifetimes of what it showed.
/// - Every `Tab` of a `TabView` and every column of a `NavigationSplitView` stays planned whether or
///   not it is on screen: switching tabs keeps drafts, errors and chains.
enum NavigationElements {
    static let stack = "NavigationStack"
    static let destination = "NavigationDestination"
    static let link = "NavigationLink"
    static let tabView = "TabView"
    static let tab = "Tab"
    static let splitView = "NavigationSplitView"
    static let sheet = "Sheet"
    static let toolbarItem = "ToolbarItem"
    static let contextMenu = "ContextMenu"
    static let swipeActions = "SwipeActions"

    /// How a stack identifies its entries: by their `id` field.
    static let entryKey = "id"

    /// An entry id as the plan identifies entries (``RepeatConfig/identityKey(of:)``): a string,
    /// number or boolean converted like JavaScript `String(value)`; `nil` for anything else.
    static func entryID(_ id: JSONValue) -> String? {
        switch id {
        case .string, .number, .bool: JS.toString(id)
        default: nil
        }
    }

    /// The id of a path entry (``entryID(_:)`` of its `id` field).
    static func entryID(of entry: JSONValue) -> String? {
        entry[entryKey].flatMap { entryID($0) }
    }

    /// The most entries a `push` leaves on a stack's path; a push past it is refused, so a chain
    /// pushing in a loop stops.
    static let maxPathLength = 64

    /// Children a container never lays out in place: sheets are attached to their parent as a
    /// presentation, toolbar items to the toolbar of the screen they are on, a context menu to its
    /// parent's long press and swipe actions to the `List` row they are in.
    static let attachmentTypes: Set<String> = [sheet, toolbarItem, contextMenu, swipeActions]

    /// The attachments ``AttachedChildren`` applies, only to elements listing one. A context menu
    /// is attached by ``ContextMenuAttachment`` and swipe actions by a `List` row.
    static let presentationTypes: Set<String> = [sheet, toolbarItem]

    /// Elements that are a screen of their own: what `submit` validates by default is bounded by the
    /// nearest one (or a split-view column, ``FormSession/navigationBoundary(of:in:spec:)``). A
    /// `Form` is not one.
    static let screenBoundaries: Set<String> = [tab, sheet, destination]

    /// The pointer a prop binds with `$bindState` (or, in `scope`, `$bindItem`).
    static func boundPointer(_ prop: String, of element: Element, scope: RepeatScope?) -> String? {
        guard let value = element.props[prop] else { return nil }
        return Expressions.bindings(in: [prop: value], scope: scope)[prop]
    }

    /// The `NavigationDestination` child of a stack element for `route` (the first one declaring
    /// it), among the elements of `spec`.
    static func destination(for route: String, in stack: Element, spec: Spec) -> String? {
        stack.children.first { key in
            guard let child = spec.elements[key], child.type == destination else { return false }
            return child.props["route"]?.stringValue == route
        }
    }

    /// A stack's `NavigationDestination` children by route (the first one declaring each route).
    static func destinationsByRoute(of stack: Element, spec: Spec) -> [String: String] {
        var destinations: [String: String] = [:]
        for key in stack.children {
            guard let child = spec.elements[key], child.type == destination, let route = child.props["route"]?.stringValue,
                  destinations[route] == nil else { continue }
            destinations[route] = key
        }
        return destinations
    }

    /// The route of a path entry, when it is a string.
    static func route(of entry: JSONValue) -> String? {
        entry["route"]?.stringValue
    }

    /// The routes a stack declares, in order.
    static func routes(of stack: Element, spec: Spec) -> [String] {
        stack.children.compactMap { key in
            guard let child = spec.elements[key], child.type == destination else { return nil }
            return child.props["route"]?.stringValue
        }
    }

    /// The value a `Tab` is selected by: its `value` prop, else its element key.
    static func tabValue(key: String, element: Element) -> JSONValue {
        switch element.props["value"] {
        case .string(let value)?: .string(value)
        case .number(let value)?: .number(value)
        default: .string(key)
        }
    }

    /// Whether a presentation's bound value presents it: `true`, or any value but `null` and
    /// `false` for an `item` binding.
    static func isPresented(_ value: JSONValue?) -> Bool {
        switch value {
        case nil, .null?, .bool(false)?: false
        default: true
        }
    }
}

/// Why a navigation action did nothing. Thrown by the navigation built-ins, so a chain with
/// `onError` runs it, and one without stops.
public struct NavigationError: Error, LocalizedError, Hashable, Sendable {
    /// What stopped the action, e.g. `push: unknown route "detail"`. Also the error's
    /// `localizedDescription`.
    public var message: String

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
}

/// The revision of a stack's path (``FormSession/navigationRevision(of:)``): where the path is and
/// how many times the session changed it there.
struct PathRevision: Hashable, Sendable {
    let pointer: String
    let changes: Int
}
