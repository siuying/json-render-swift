import SwiftUI

/// Tells the session that a view rendering an instance with `appear` or `disappear` bindings is on
/// screen, and when it leaves (``FormSession/lifecycleViewAppeared(_:id:)``). The session decides
/// from that and the resolved state whether the instance is shown, so a view the platform keeps
/// alive off screen (an unselected tab, a covered screen, a removal transition) decides nothing.
///
/// Installed only on elements that bind a lifecycle event (``ComponentContext/lifecycleTrigger()``):
/// elements without one pay nothing. An element that gains or loses its first lifecycle binding
/// while shown (a spec update or a stream) rebuilds its subtree once, as when it gains a context
/// menu; its values live in the session, so only focus and scroll position reset.
///
/// The registration remembers the session it reported to: a view given another session moves it
/// over, and one whose state is released without `onDisappear` withdraws it.
struct LifecycleTrigger: ViewModifier {
    let key: String
    let lifetime: InstanceLifetime
    let session: FormSession
    let dialogRoot: PolicyRegistrationID?

    @Environment(\.jsonRenderViewRegistration) private var renderView
    @State private var registration = LifecycleViewRegistration()

    private struct Identity: Equatable {
        let lifetime: UInt64
        let session: ObjectIdentifier
        let renderView: PolicyRegistrationID?
    }

    func body(content: Content) -> some View {
        content
            .onAppear { register() }
            .onDisappear { registration.withdraw() }
            .onChange(of: Identity(lifetime: lifetime.id, session: ObjectIdentifier(session), renderView: renderView)) {
                if registration.isRegistered { register() }
            }
    }

    private func register() {
        registration.register(
            LifecycleView(key: key, lifetime: lifetime, renderView: renderView, dialogRoot: dialogRoot), with: session
        )
    }
}

/// One view's report to the session it renders (``LifecycleTrigger``).
@MainActor
final class LifecycleViewRegistration {
    let id = UUID()
    private weak var session: FormSession?
    private(set) var isRegistered = false

    func register(_ view: LifecycleView, with session: FormSession) {
        if let previous = self.session, previous !== session { previous.lifecycleViewDisappeared(id) }
        self.session = session
        isRegistered = true
        session.lifecycleViewAppeared(view, id: id)
    }

    func withdraw() {
        session?.lifecycleViewDisappeared(id)
        session = nil
        isRegistered = false
    }

    /// The backstop for a view whose `onDisappear` never ran.
    isolated deinit {
        guard let session else { return }
        let id = id
        Task { @MainActor in session.lifecycleViewDisappeared(id) }
    }
}

extension ComponentContext {
    /// The element's ``LifecycleTrigger``, when it binds `appear` or `disappear` (never for the
    /// attached types, ``ElementLifecycle/attachedTypes``). A `Sheet`'s placeholder is on screen
    /// with its parent; the session counts the sheet as shown while it is presented.
    func lifecycleTrigger() -> LifecycleTrigger? {
        guard !ElementLifecycle.attachedTypes.contains(element.type), ElementLifecycle.binds(element) else { return nil }
        return LifecycleTrigger(key: key, lifetime: lifetime, session: session, dialogRoot: dialogRoot)
    }
}

/// ``LifecycleTrigger`` when there is one.
struct OptionalLifecycleTrigger: ViewModifier {
    let trigger: LifecycleTrigger?

    func body(content: Content) -> some View {
        if let trigger {
            content.modifier(trigger)
        } else {
            content
        }
    }
}
