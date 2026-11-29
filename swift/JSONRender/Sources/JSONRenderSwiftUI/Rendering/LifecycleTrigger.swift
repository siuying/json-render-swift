import SwiftUI

/// Reports when an element instance comes on screen and leaves it, for its `appear` and
/// `disappear` bindings (``FormSession/instanceAppeared(key:lifetime:view:dialogRoot:renderView:)``).
///
/// Applied to every element of a screen registry (neutral without lifecycle bindings), so binding
/// one never changes the subtree's identity. It reports only while `tracks` (the element binds a
/// lifecycle event): an element that gains a binding while shown is reported then. It reports
/// under its own view id, so SwiftUI calling `onAppear` twice without an `onDisappear` (or two
/// views showing one instance) counts as one appearance. When the view shows another lifetime of
/// its instance (its row replaced in place), the old one disappears and the new one appears.
struct LifecycleTrigger: ViewModifier {
    let key: String
    let lifetime: InstanceLifetime
    let tracks: Bool
    let session: FormSession
    let dialogRoot: PolicyRegistrationID?

    @Environment(\.jsonRenderViewRegistration) private var renderView
    @State private var view = UUID()
    /// The lifetime this view reported as shown, while it is on screen and reported.
    @State private var reported: InstanceLifetime?
    @State private var isOnScreen = false

    func body(content: Content) -> some View {
        content
            .onAppear {
                isOnScreen = true
                report()
            }
            .onDisappear {
                isOnScreen = false
                withdraw()
            }
            .onChange(of: lifetime.id) {
                guard isOnScreen else { return }
                withdraw()
                report()
            }
            .onChange(of: tracks) {
                guard isOnScreen else { return }
                if tracks { report() } else { withdraw() }
            }
    }

    private func report() {
        guard tracks, reported == nil else { return }
        reported = lifetime
        session.instanceAppeared(key: key, lifetime: lifetime, view: view, dialogRoot: dialogRoot, renderView: renderView)
    }

    private func withdraw() {
        guard let shown = reported else { return }
        reported = nil
        session.instanceDisappeared(lifetime: shown, view: view)
    }
}

extension ComponentContext {
    /// The element's ``LifecycleTrigger``. A `Sheet` is shown while it is presented (and its
    /// parent is on screen): its placeholder reports only then, so it appears when presented and
    /// disappears when dismissed, whatever the platform calls on the presented content. The
    /// attached types (``ElementLifecycle/attachedTypes``) never report.
    func lifecycleTrigger() -> LifecycleTrigger {
        let type = element.type
        var tracks = !ElementLifecycle.attachedTypes.contains(type) && ElementLifecycle.binds(element)
        if type == NavigationElements.sheet {
            tracks = tracks && (NavigationElements.isPresented(props["isPresented"]) || NavigationElements.isPresented(props["item"]))
        }
        return LifecycleTrigger(key: key, lifetime: lifetime, tracks: tracks, session: session, dialogRoot: dialogRoot)
    }
}
