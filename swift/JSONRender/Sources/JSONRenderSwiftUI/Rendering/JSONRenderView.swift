import SwiftUI

/// Renders a ``FormSession``'s spec with native SwiftUI components and presents the
/// alerts and confirmation dialogs its actions request.
///
/// ```swift
/// JSONRenderView(session: session)
///     .onJSONRenderAction("submit") { params, session in
///         try await api.send(params["data"])
///     }
/// ```
public struct JSONRenderView: View {
    private let session: FormSession

    @Environment(\.jsonRenderActionHandlers) private var actionHandlers
    @Environment(\.openURL) private var openURL
    @Environment(\.jsonRenderRegistry) private var registry
    @State private var registration = ChildPolicyRegistration()

    public init(session: FormSession) {
        self.session = session
    }

    public var body: some View {
        let _ = attachEnvironment()
        let _ = adoptScreenSemantics()
        ZStack(alignment: .topLeading) {
            // Always present, so the registry's policy is committed even while the spec renders
            // nothing (no spec yet, a hidden or unknown root): view actions only run for views
            // that exist. Committed after the update, never during `body`; the session
            // reconciles at once. Withdrawn when the view disappears (and at the latest when its
            // state is released), committed again when it reappears.
            Color.clear
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
                .onChange(of: ChildPolicyRegistration.Key(session: ObjectIdentifier(session), policy: registry.childPolicy, screenSemantics: registry.hasScreenSemantics), initial: true) {
                    registration.commit(registry.childPolicy, screenSemantics: registry.hasScreenSemantics, to: session)
                }
                .onAppear { registration.commit(registry.childPolicy, screenSemantics: registry.hasScreenSemantics, to: session) }
                .onDisappear { registration.withdraw() }
            if let root = session.spec?.root {
                ElementView(key: root, parent: .empty)
            }
        }
        // Elements check that this view still shows the session before their `disappear` runs.
        .environment(\.jsonRenderViewRegistration, registration.id)
        .modifier(RootTransactionProbe())
        // A root with `visible` and `transition` animates coming and going as a child does in its
        // parent (``TransitionFallback``).
        .modifier(TransitionFallback(watch: registry.appliesStyleModifiers ? session.rootTransitionWatch() : .none))
        .environment(session)
        .modifier(SessionDialogs(session: session))
    }

    /// With a screen registry, gives the session screen semantics before anything below reads its
    /// plan, so the first render already plans stacks and sheets as navigation (a one-shot render
    /// that never appears, such as `ImageRenderer`, included). Once per session: it never loses
    /// them. The commit after the update does the same for a registry that changes later.
    private func adoptScreenSemantics() {
        if registry.hasScreenSemantics, !session.hasScreenSemantics { session.gainScreenSemantics() }
    }

    /// Hands environment-provided handlers to the session's (unobserved) dispatcher.
    private func attachEnvironment() {
        session.actions.environmentHandlers = actionHandlers
        let openURL = openURL
        session.openURLAction = { openURL($0) }
    }
}

/// DEBUG builds: reports whether the transactions the root is inserted and removed in animate,
/// to ``EnvironmentValues/jsonRenderRootTransactionProbe`` (tests). Nothing in release builds.
private struct RootTransactionProbe: ViewModifier {
    #if DEBUG
    @Environment(\.jsonRenderRootTransactionProbe) private var probe
    #endif

    func body(content: Content) -> some View {
        #if DEBUG
        if let probe {
            content.transaction { probe($0.animation != nil) }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

#if DEBUG
extension EnvironmentValues {
    /// Tests: called with whether each transaction updating the root's container animates.
    @Entry var jsonRenderRootTransactionProbe: (@Sendable (Bool) -> Void)?
}
#endif

extension EnvironmentValues {
    /// The registration of the ``JSONRenderView`` an element renders in: committed to the session
    /// while that view shows it (``FormSession/runLifecycleEvent(_:of:)``).
    @Entry var jsonRenderViewRegistration: PolicyRegistrationID?
}

/// Identifies one ``ChildPolicyRegistration`` for its whole life. Never reused (unlike an object's
/// address), so a withdrawal that runs late can't withdraw a newer registration's policy.
struct PolicyRegistrationID: Hashable, Sendable {
    let rawValue: UInt64

    @MainActor private static var last: UInt64 = 0

    /// A new, never used id.
    @MainActor static func next() -> PolicyRegistrationID {
        last &+= 1
        return PolicyRegistrationID(rawValue: last)
    }
}

/// A view's registration of its registry's ``ChildPolicy`` with the session it renders, while
/// the view is shown: the session plans with the policies of its shown views, so it plans
/// exactly what they can render.
@MainActor
final class ChildPolicyRegistration {
    struct Key: Equatable {
        let session: ObjectIdentifier
        let policy: ChildPolicy
        let screenSemantics: Bool
    }

    let id = PolicyRegistrationID.next()
    private weak var session: FormSession?

    /// Commits `policy` to `session` (withdrawing it from a previous session); with
    /// `screenSemantics`, the session gets screen semantics (``FormSession/hasScreenSemantics``).
    func commit(_ policy: ChildPolicy, screenSemantics: Bool = false, to session: FormSession) {
        if let previous = self.session, previous !== session {
            previous.withdrawPolicy(for: id)
        }
        self.session = session
        if screenSemantics { session.gainScreenSemantics() }
        session.commit(policy, for: id)
    }

    func withdraw() {
        session?.withdrawPolicy(for: id)
        session = nil
    }

    /// The backstop for a view whose `onDisappear` never ran: its state can be released in the
    /// middle of a view update, so the withdrawal (which re-plans) runs on the next main-actor turn.
    isolated deinit {
        guard let session else { return }
        let id = id
        Task { @MainActor in session.withdrawPolicy(for: id) }
    }
}

