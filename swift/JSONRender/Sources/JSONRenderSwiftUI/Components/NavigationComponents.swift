import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// `NavigationStack` — `path` (bindable: an array of `{ id, route, params? }` entries), `title`,
/// `titleDisplayMode`. Its children are the root screen, except its `NavigationDestination`
/// children: one of those renders per path entry, chosen by the entry's `route`
/// (``NavigationElements``). Pushing and popping are writes to the path (`push`, `pop`,
/// `popToRoot`, a `NavigationLink`), and the system back button and gesture write it too. Its
/// `ToolbarItem` children go in the root screen's toolbar.
struct NavigationStackComponent: View {
    let context: ComponentContext

    nonisolated static let contract = ComponentContract(
        props: ["path": [], "title": [], "titleDisplayMode": TitleDisplayMode.names],
        acceptsChildren: true,
        bindable: ["path"]
    )

    var body: some View {
        let session = context.session
        let stack = context.path
        let lifetime = context.lifetime
        // The revision of the path this update hands SwiftUI: a back SwiftUI reports later carries
        // it, so a back made on a path the session has changed since writes nothing.
        let _ = session.navigationPath(of: stack)
        let revision = session.navigationRevision(of: stack)
        NavigationStack(path: Binding(
            get: { session.navigationPath(of: stack) },
            set: { session.setNavigationPath($0, of: stack, revision: revision, as: lifetime) }
        )) {
            ElementChildren(keys: context.children.keys, parent: stack, selection: .rootContent)
                .modifier(ScreenTitle(props: context.props))
                .toolbar { ToolbarItems(items: toolbarItems, parent: stack, spec: session.spec) }
                .navigationDestination(for: InstancePath.Step.self) { step in
                    RouteView(stack: stack, step: step)
                }
        }
        // Rebuilt from the session's path when the view and the session disagreed during a pop.
        .id(session.stackRebuild(of: stack))
    }

    private var toolbarItems: [PlannedChild] {
        let spec = context.session.spec
        return context.session.planNode(at: context.path)?.children.filter {
            spec?.elements[$0.key]?.type == NavigationElements.toolbarItem
        } ?? []
    }
}

/// One pushed screen of a stack: the `NavigationDestination` the plan has for the path entry, or
/// nothing once the entry is gone (a popped screen SwiftUI still animates out).
private struct RouteView: View {
    let stack: InstancePath
    let step: InstancePath.Step
    @Environment(FormSession.self) private var session

    var body: some View {
        Group {
            if let child = session.planNode(at: stack)?.children.first(where: { $0.id == step }) {
                ElementView(child: child, parent: stack)
                    .modifier(ScreenEnvironment())
            } else {
                UnknownRouteView()
            }
        }
        #if canImport(UIKit)
        // A back's write-back carries the revision of the path this screen rendered with when
        // UIKit popped it.
        .background {
            BackStartProbe(session: session, stack: stack, step: step, revision: session.navigationRevision(of: stack))
                .accessibilityHidden(true)
        }
        #endif
    }
}

#if canImport(UIKit)
/// Tells the session when UIKit pops the pushed screen it is in (the back button, the edge swipe,
/// a long press on back), with the revision of the path the screen last rendered with, and when an
/// interactive pop of it is cancelled. UIKit takes a popped screen off its stack at once; the probe
/// notices when the screen starts to disappear, or when SwiftUI updates it first (a change to the
/// path in the same turn as the pop: SwiftUI then reuses the popped screen for the new path).
private struct BackStartProbe: UIViewControllerRepresentable {
    let session: FormSession
    let stack: InstancePath
    let step: InstancePath.Step
    let revision: PathRevision?

    func makeUIViewController(context: Context) -> Controller {
        Controller(probe: self)
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.update(to: self)
    }

    final class Controller: UIViewController {
        /// What the screen last rendered with.
        private var probe: BackStartProbe
        /// The pop of this screen was reported and hasn't been cancelled.
        private var reported = false

        init(probe: BackStartProbe) {
            self.probe = probe
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
            view.isAccessibilityElement = false
        }

        func update(to probe: BackStartProbe) {
            // Popped before this update: the back was made on the path it rendered with until now.
            reportIfPopped()
            self.probe = probe
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            reportIfPopped()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard reported else { return }
            reported = false
            probe.session.backCancelled(on: probe.stack, at: probe.step)
        }

        private func reportIfPopped() {
            guard !reported, isBeingPopped else { return }
            reported = true
            probe.session.backStarted(on: probe.stack, at: probe.step, revision: probe.revision)
        }

        /// Whether the screen's controller has left its navigation controller's stack.
        private var isBeingPopped: Bool {
            var current: UIViewController = self
            while let parent = current.parent {
                if let navigation = parent as? UINavigationController { return !navigation.viewControllers.contains(current) }
                current = parent
            }
            return false
        }
    }
}
#endif

/// Shown for a path entry whose route no `NavigationDestination` declares (yet, while streaming).
private struct UnknownRouteView: View {
    var body: some View {
        #if DEBUG
        Label("Unknown route", systemImage: "questionmark.square.dashed")
            .font(.caption)
            .foregroundStyle(.secondary)
        #else
        Color.clear
        #endif
    }
}

/// `NavigationDestination` — `route` (required), `title`, `titleDisplayMode`. A screen of its
/// `NavigationStack`, pushed once per path entry with this route; inside it `{ "$item": "params/…" }`
/// reads the entry's params. Its `ToolbarItem` children go in its toolbar.
struct NavigationDestinationComponent: View {
    let context: ComponentContext

    nonisolated static let contract = ComponentContract(
        props: ["route": [], "title": [], "titleDisplayMode": TitleDisplayMode.names],
        acceptsChildren: true
    )

    var body: some View {
        context.children
            .modifier(ScreenTitle(props: context.props))
    }
}

/// `NavigationLink` — `route` (required), `params`, `stack`, `label`, `systemImage`; emits
/// `press` and `longPress` (held down: its bindings run, nothing is pushed). Tapping it runs its `press` bindings, then pushes `route` with `params` (resolved like
/// action params, so `{ "id": { "$item": "id" } }` passes a row's id) onto `stack`, or the nearest
/// stack. Its children, when it has any, are its label. In a `List` row it shows a disclosure
/// indicator on iOS.
struct NavigationLinkComponent: View {
    let context: ComponentContext
    @Environment(\.jsonRenderInListRow) private var inListRow
    @State private var gate = LongPressGate()

    nonisolated static let contract = ComponentContract(
        props: ["route": [], "params": [], "stack": [], "label": [], "systemImage": []],
        events: ["press", "longPress"],
        acceptsChildren: true
    )

    var body: some View {
        let props = context.props
        let route = props.string("route")
        let label = props.string("label") ?? ""
        let systemImage = props.string("systemImage")
        Button {
            guard !gate.absorbsTap() else { return }
            follow()
        } label: {
            HStack(spacing: 8) {
                if context.children.isEmpty {
                    if let systemImage {
                        Label(label, systemImage: systemImage)
                    } else {
                        Text(label)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 4) { context.children }
                }
                #if os(iOS)
                if inListRow {
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                #endif
            }
            .contentShape(.rect)
        }
        .buttonStyle(inListRow ? AnyPrimitiveButtonStyle(.plain) : AnyPrimitiveButtonStyle(.automatic))
        .disabled(route == nil)
        .longPressAction(context.element.on["longPress"] != nil, gate: gate) { context.emit("longPress") }
    }

    /// `press` bindings, then a `push` with the link's raw props as its params.
    private func follow() {
        let element = context.element
        var push: [String: JSONValue] = [:]
        for prop in ["route", "params", "stack"] {
            if let value = element.props[prop] { push[prop] = value }
        }
        let bindings = (element.on["press"] ?? []) + [ActionBinding(action: "push", params: push)]
        let session = context.session
        let lifetime = context.lifetime
        context.startChain { await session.run(bindings, as: lifetime) }
    }
}

/// A primitive button style chosen at run time.
struct AnyPrimitiveButtonStyle: PrimitiveButtonStyle {
    private let make: @MainActor (Configuration) -> AnyView

    init(_ style: some PrimitiveButtonStyle) {
        make = { AnyView(style.makeBody(configuration: $0)) }
    }

    func makeBody(configuration: Configuration) -> some View {
        make(configuration)
    }
}

/// `NavigationSplitView` — `style` (automatic, balanced, prominentDetail). Its first child is the
/// sidebar, its last the detail, and a middle one (with three) the content column. A `List` in the
/// sidebar selects rows natively: bind its `selection` and show the selected item in the detail.
/// Every column stays planned while hidden; on a compact width it collapses into a stack.
struct NavigationSplitViewComponent: View {
    let context: ComponentContext

    nonisolated static let contract = ComponentContract(
        props: ["style": Style.names],
        acceptsChildren: true
    )

    enum Style: String, CaseIterable {
        case automatic, balanced, prominentDetail
    }

    var body: some View {
        let session = context.session
        let columns = session.planNode(at: context.path).map { ChildSelection.inPlace.children(of: $0, spec: session.spec, screenSemantics: true) } ?? []
        let path = context.path
        Group {
            if columns.count >= 3 {
                NavigationSplitView {
                    column(columns[0], path: path).environment(\.jsonRenderInSidebar, true)
                } content: {
                    column(columns[1], path: path)
                } detail: {
                    column(columns[columns.count - 1], path: path)
                }
            } else {
                NavigationSplitView {
                    column(columns.first, path: path).environment(\.jsonRenderInSidebar, true)
                } detail: {
                    column(columns.count > 1 ? columns[1] : nil, path: path)
                }
            }
        }
        .modifier(SplitStyleModifier(style: context.props.enum("style", as: Style.self) ?? .automatic))
    }

    @ViewBuilder
    private func column(_ child: PlannedChild?, path: InstancePath) -> some View {
        if let child {
            ElementView(child: child, parent: path)
                .modifier(ScreenEnvironment())
        }
    }
}

private struct SplitStyleModifier: ViewModifier {
    let style: NavigationSplitViewComponent.Style

    func body(content: Content) -> some View {
        switch style {
        case .automatic: content.navigationSplitViewStyle(.automatic)
        case .balanced: content.navigationSplitViewStyle(.balanced)
        case .prominentDetail: content.navigationSplitViewStyle(.prominentDetail)
        }
    }
}

/// `titleDisplayMode` values.
enum TitleDisplayMode: String, CaseIterable {
    case automatic, inline, large
}

/// A screen's navigation title (`title`) and, on iOS, its display mode (`titleDisplayMode`). The
/// display mode always applies (neutral when unset); the title only when set, so a `Form` on the
/// screen keeps its own title. A title appearing while streaming rebuilds the screen once.
struct ScreenTitle: ViewModifier {
    let title: String?
    let mode: TitleDisplayMode?

    /// Reads both props now (in the caller's update).
    init(props: Props) {
        title = props.string("title")
        mode = props.enum("titleDisplayMode", as: TitleDisplayMode.self)
    }

    func body(content: Content) -> some View {
        #if os(iOS)
        titled(content).navigationBarTitleDisplayMode(displayMode)
        #else
        titled(content)
        #endif
    }

    @ViewBuilder
    private func titled(_ content: Content) -> some View {
        if let title {
            content.navigationTitle(title)
        } else {
            content
        }
    }

    #if os(iOS)
    private var displayMode: NavigationBarItem.TitleDisplayMode {
        switch mode {
        case .inline?: .inline
        case .large?: .large
        default: .automatic
        }
    }
    #endif
}
