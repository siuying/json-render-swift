#if os(macOS)
import AppKit
import MapKit
import SwiftUI
import Testing
@testable import JSONRenderSwiftUI

/// Drives every component that declares events or bindable props, in each registry, through
/// its real control (AppKit views, or SwiftUI's accessibility nodes), and checks each declared
/// event dispatches its binding and each bindable prop writes its `$bindState` path. Removing an
/// `emit` or a binding write fails here.
@Suite("Catalog contract: interactions", .serialized)
@MainActor
struct InteractionContractTests {
    nonisolated static let cases: [String] = [("swiftui", GeneratedContract.swiftui), ("swiftui-screen", GeneratedContract.screen)]
        .flatMap { name, contract in
            contract.filter { !$0.value.events.isEmpty || !$0.value.bindable.isEmpty }.keys.sorted().map { "\(name)/\($0)" }
        }
        .filter { !Self.drivenElsewhere.contains($0) }

    /// Driven elsewhere. A sheet's system dismissal (writing `isPresented` and `item`) is driven by
    /// ``HostedNavigationTests`` with the other sheet presentations. A tab view's `selection` is
    /// written by the tab bar on iOS (``HostedNavigationTests``): on macOS 26 synthesizing input
    /// on the tab bar makes the test process exit silently a little later.
    nonisolated static let drivenElsewhere: Set<String> = ["swiftui-screen/Sheet", "swiftui-screen/TabView"]

    /// Initial values of the bound props (so a write is visible) and props a driver relies on.
    private static let setup: [String: (state: [String: JSONValue], props: [String: JSONValue])] = [
        "Toggle": (["isOn": false], [:]),
        "Slider": (["value": 2], ["minimum": 0, "maximum": 10, "step": 1]),
        "Stepper": (["value": 2], ["minimum": 0, "maximum": 10, "step": 1]),
        "Picker": (["selection": "a"], ["style": "segmented", "options": [["label": "A", "value": "a"], ["label": "B", "value": "b"]]]),
        "DatePicker": (["selection": "2025-01-01"], ["components": "date", "style": "compact"]),
        "DisclosureGroup": (["isExpanded": false], [:]),
        "TextField": (["value": ""], [:]),
        "SecureField": (["value": ""], [:]),
        "List": (["selection": .null], [:]),
        "NavigationStack": (["path": [["id": "a", "route": "next"]]], [:]),
        "Map": ([:], ["markers": [["latitude": 51.5072, "longitude": -0.1276, "title": "Harbour"]]]),
    ]

    /// Children some components need to be driven: a stack's destination, a tab view's tabs.
    private static let children: [String: [String: JSONValue]] = [
        "NavigationStack": [
            "next": ["type": "NavigationDestination", "props": ["route": "next"], "children": ["label"]],
            "label": ["type": "Text", "props": ["content": "Next"]],
        ],
    ]

    /// Collections are driven through their rows: one row per item of `/rows`.
    private static let collections: Set<String> = ["List", "LazyVStack", "LazyHStack", "LazyVGrid"]

    @Test("declared events and bindings reach the session", arguments: cases)
    func interactionsReachTheSession(_ name: String) async throws {
        let parts = name.split(separator: "/").map(String.init)
        let (registry, contracts, samples): (ComponentRegistry, [String: ComponentContract], [String: String]) =
            parts[0] == "swiftui"
                ? (.standard, GeneratedContract.swiftui, GeneratedContract.swiftuiSampleProps)
                : (.screen, GeneratedContract.screen, GeneratedContract.screenSampleProps)
        let type = parts[1]
        let contract = try #require(contracts[type])
        guard case .object(var props) = try JSONValue(jsonString: try #require(samples[type])) else { return }
        let setup = Self.setup[type]
        props.merge(setup?.props ?? [:]) { $1 }
        // Samples set every boolean; a disabled control cannot be driven.
        props["disabled"] = nil
        var bound: [String: JSONValue] = [:]
        for prop in contract.bindable {
            props[prop] = ["$bindState": .string("/bound/\(prop)")]
            bound[prop] = setup?.state[prop] ?? .null
        }
        // The style modifiers are not under test; keep the control at its natural size.
        for key in ElementStyle.keys { props[key] = nil }
        var on: [String: JSONValue] = [:]
        for event in contract.events {
            on[event] = ["action": "record", "params": ["event": .string(event)]]
        }
        guard case .object(var state) = ContractTests.state else { return }
        state["bound"] = .object(bound)
        var root: [String: JSONValue] = ["type": .string(type), "props": .object(props), "on": .object(on)]
        var elements: [String: JSONValue] = [:]
        if Self.collections.contains(type) {
            root["repeat"] = ["statePath": "/rows", "key": "id"]
            root["children"] = ["row"]
            elements["row"] = ["type": "Text", "props": ["content": ["$item": "title"]]]
            state["rows"] = [["id": "a", "title": "Alpha"], ["id": "b", "title": "Beta"]]
        }
        if let extra = Self.children[type] {
            root["children"] = .array(extra.keys.filter { extra[$0]?["type"] != "Text" }.sorted().map(JSONValue.string))
            elements.merge(extra) { $1 }
        }
        elements["root"] = .object(root)
        let session = FormSession(spec: screenSpec(elements, state: .object(state)))
        var fired: Set<String> = []
        session.actions.register("record") { params, _ in
            if let event = params["event"]?.stringValue { fired.insert(event) }
        }

        let host = InteractionHost(JSONRenderView(session: session).jsonRenderRegistry(registry))
        defer { host.close() }
        let driver = try #require(Self.drivers[type], "\(type) declares events or bindable props but has no driver")
        try await driver(host)

        let written = { Set(contract.bindable.filter { session.store.peek(at: "/bound/\($0)") != bound[$0] }) }
        for _ in 0..<200 where fired != contract.events || written() != contract.bindable {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(fired == contract.events, "\(name): events dispatched")
        #expect(written() == contract.bindable, "\(name): bindable props written")
    }

    private typealias Driver = @MainActor (InteractionHost) async throws -> Void

    private static let pressButton: Driver = { host in
        try await host.node(role: "AXButton").press()
        try await holdIfOffered(host)
    }

    /// Runs the "Long press" accessibility action when a node offers one (screen components
    /// declaring `longPress`).
    private static let holdIfOffered: Driver = { host in
        let hold = host.nodes().lazy.compactMap { $0.customActions.first { $0.name == "Long press" } }.first
        try hold?.perform()
    }

    private static let drivers: [String: Driver] = [
        "Button": pressButton,
        "Card": pressButton,
        "Toggle": { try await $0.node(role: "AXCheckBox").press() },
        "DisclosureGroup": { try await $0.node(role: "AXDisclosureTriangle").press() },
        "Slider": { try await $0.node(role: "AXSlider").increment() },
        "Picker": { host in
            let control = try await host.view(NSSegmentedControl.self)
            control.selectedSegment = 1
            control.sendAction(control.action, to: control.target)
        },
        "Stepper": { host in
            let stepper = try await host.view(NSStepper.self)
            stepper.doubleValue += stepper.increment
            stepper.sendAction(stepper.action, to: stepper.target)
        },
        "DatePicker": { host in
            let picker = try await host.view(NSDatePicker.self)
            picker.dateValue = picker.dateValue.addingTimeInterval(3 * 86_400)
            picker.sendAction(picker.action, to: picker.target)
        },
        "TextField": typeAndSubmit,
        "SecureField": typeAndSubmit,
        "List": { host in
            // Tapping a row selects it and dispatches press; delete, refresh and longPress are the
            // row's swipe action, the list's refresh and the row's hold, offered as accessibility
            // actions.
            try await host.node(role: "AXButton").press()
            try await host.customAction(named: "Delete").perform()
            try await host.customAction(named: "Refresh").perform()
            try await host.customAction(named: "Long press").perform()
        },
        // The link's press runs before its push (which has no stack here).
        "NavigationLink": pressButton,
        // The system back button (a toolbar item on macOS) pops the path.
        "NavigationStack": { host in try await host.toolbarNode(role: "AXButton", item: "com.apple.SwiftUI.navigationStack.back").press() },
        // Escape dismisses the sheet, as the system does.
        // endReached: the last row appears when the stack is shown.
        "LazyVStack": { _ in },
        "LazyHStack": { _ in },
        "LazyVGrid": { _ in },
        "BarChart": pressChartMark,
        "LineChart": pressChartMark,
        "AreaChart": pressChartMark,
        "PieChart": pressChartMark,
        "Map": selectMapMarker,
    ]

    private static let typeAndSubmit: Driver = { host in
        let field = try await host.view(NSTextField.self)
        try #require(host.window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.insertText("typed", replacementRange: editor.selectedRange())
        editor.insertNewline(nil)
    }

    /// Selects the map's first marker, as a click on it does.
    private static let selectMapMarker: Driver = { host in
        let map = try await host.view(MKMapView.self)
        let marker = try await host.wait { map.annotations.first }
        map.selectAnnotation(marker, animated: false)
    }

    private static let pressChartMark: Driver = { host in
        let mark = try await host.wait { host.platformNodes().first { $0.accessibilityIdentifier() == "root-mark-0" } }
        #expect(mark.accessibilityPerformPress())
    }
}

/// A window hosting a view, with SwiftUI's accessibility tree enabled so drawn controls can
/// be found and activated.
@MainActor
final class InteractionHost {
    let window: NSWindow
    private let root: NSView

    init(_ view: some View) {
        _ = NSApplication.shared
        // SwiftUI vends accessibility nodes for its drawn controls once an assistive client
        // asks for the enhanced interface.
        _ = NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true as NSNumber, with: "AXEnhancedUserInterface")
        let frame = CGRect(x: 0, y: 0, width: 390, height: 600)
        root = NSHostingView(rootView: view.frame(width: frame.width, height: frame.height))
        root.frame = frame
        window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = root
        root.layoutSubtreeIfNeeded()
    }

    func close() {
        window.orderOut(nil)
    }

    /// Polls `find` (laying out between attempts) for up to two seconds.
    func wait<T>(_ find: () -> T?) async throws -> T {
        for _ in 0..<200 {
            root.layoutSubtreeIfNeeded()
            if let found = find() { return found }
            try await Task.sleep(for: .milliseconds(10))
        }
        return try #require(find())
    }

    /// The first AppKit view of `type` in the hierarchy.
    func view<T: NSView>(_ type: T.Type) async throws -> T {
        try await wait {
            var pending: [NSView] = [root]
            while let view = pending.popLast() {
                if let match = view as? T { return match }
                pending.append(contentsOf: view.subviews)
            }
            return nil
        }
    }

    /// Accessibility objects that adopt `NSAccessibilityProtocol` (AppKit views and elements).
    func platformNodes() -> [any NSAccessibilityProtocol] {
        accessibilityObjects().compactMap { $0 as? any NSAccessibilityProtocol }
    }

    /// The first accessibility custom action named `name` (e.g. a swipe action) of any node.
    func customAction(named name: String) async throws -> NSAccessibilityCustomAction {
        try await wait {
            accessibilityObjects().lazy.compactMap { object -> NSAccessibilityCustomAction? in
                guard object.responds(to: NSSelectorFromString("accessibilityCustomActions")),
                      let actions = object.value(forKey: "accessibilityCustomActions") as? [NSAccessibilityCustomAction]
                else { return nil }
                return actions.first { $0.name == name }
            }.first
        }
    }

    /// The first accessibility node with `role` (and `label`) inside the window's toolbar items
    /// (with identifier `item`, when given): where macOS puts a stack's back button and a tab bar.
    func toolbarNode(role: String, label: String? = nil, item: String? = nil) async throws -> AccessibilityObject {
        window.makeKeyAndOrderFront(nil)
        return try await wait {
            let views = (window.toolbar?.items ?? []).filter { item == nil || $0.itemIdentifier.rawValue == item }.compactMap(\.view)
            return accessibilityObjects(from: views).lazy.map(AccessibilityObject.init).first {
                $0.role == role && (label == nil || $0.label == label)
            }
        }
    }

    /// Every accessibility node, SwiftUI's and AppKit's.
    func nodes() -> [AccessibilityObject] {
        accessibilityObjects().map(AccessibilityObject.init)
    }

    /// The first accessibility node with `role` whose label (or title) is `label`.
    func node(role: String, label: String) async throws -> AccessibilityObject {
        try await wait {
            accessibilityObjects().lazy.map(AccessibilityObject.init).first { $0.role == role && $0.label == label }
        }
    }

    /// The first accessibility node (SwiftUI's or AppKit's) with `role`.
    func node(role: String) async throws -> AccessibilityObject {
        try await wait {
            accessibilityObjects().lazy.map(AccessibilityObject.init).first { $0.role == role }
        }
    }

    private func accessibilityObjects(from roots: [NSObject]? = nil) -> [NSObject] {
        var visited = Set<ObjectIdentifier>()
        var result: [NSObject] = []
        var pending: [NSObject] = roots ?? [root]
        while let object = pending.popLast() {
            guard visited.insert(ObjectIdentifier(object)).inserted else { continue }
            result.append(object)
            let children = object.responds(to: NSSelectorFromString("accessibilityChildren"))
                ? object.value(forKey: "accessibilityChildren") as? [NSObject] ?? [] : []
            pending.append(contentsOf: children + ((object as? NSView)?.subviews ?? []))
        }
        return result
    }
}

/// An accessibility node addressed through the NSAccessibility selectors (SwiftUI's nodes
/// implement them without adopting the Swift protocol).
@MainActor
struct AccessibilityObject {
    let object: NSObject

    var role: String? {
        object.responds(to: NSSelectorFromString("accessibilityRole")) ? object.value(forKey: "accessibilityRole") as? String : nil
    }

    var label: String? {
        for key in ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"] where object.responds(to: NSSelectorFromString(key)) {
            if let label = object.value(forKey: key) as? String, !label.isEmpty { return label }
        }
        return nil
    }

    /// Custom actions (e.g. swipe actions) of this node.
    var customActions: [NSAccessibilityCustomAction] {
        guard object.responds(to: NSSelectorFromString("accessibilityCustomActions")) else { return [] }
        return object.value(forKey: "accessibilityCustomActions") as? [NSAccessibilityCustomAction] ?? []
    }

    func press() throws {
        try perform("accessibilityPerformPress")
    }

    func increment() throws {
        try perform("accessibilityPerformIncrement")
    }

    private func perform(_ name: String) throws {
        let selector = NSSelectorFromString(name)
        try #require(object.responds(to: selector), "\(object) does not respond to \(name)")
        _ = object.perform(selector)
    }
}
extension NSAccessibilityCustomAction {
    /// Runs the action like an assistive client would.
    func perform() throws {
        if let handler {
            _ = handler()
        } else {
            let target = try #require(target as? NSObject, "\(name) has no handler or target")
            _ = target.perform(selector)
        }
    }
}
#endif
