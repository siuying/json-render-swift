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
        ZStack(alignment: .topLeading) {
            // Always present, so the registry's policy is committed even while the spec renders
            // nothing (no spec yet, a hidden or unknown root): view actions only run for views
            // that exist. Committed after the update, never during `body`; the session
            // reconciles at once. Withdrawn when the view disappears (and at the latest when its
            // state is released), committed again when it reappears.
            Color.clear
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
                .onChange(of: ChildPolicyRegistration.Key(session: ObjectIdentifier(session), policy: registry.childPolicy), initial: true) {
                    registration.commit(registry.childPolicy, to: session)
                }
                .onAppear { registration.commit(registry.childPolicy, to: session) }
                .onDisappear { registration.withdraw() }
            if let root = session.spec?.root {
                ElementView(key: root, parent: .empty)
            }
        }
        .environment(session)
        .modifier(SessionDialogs(session: session))
    }

    /// Hands environment-provided handlers to the session's (unobserved) dispatcher.
    private func attachEnvironment() {
        session.actions.environmentHandlers = actionHandlers
        let openURL = openURL
        session.openURLAction = { openURL($0) }
    }
}

/// Presents the alerts and confirmation dialogs a session's actions request, from the topmost of
/// the places showing the session: the ``JSONRenderView``, or the content of the sheet presented on
/// top of it (a view that is presenting a sheet can't present an alert, so a confirmation asked
/// for by a button in a sheet is presented by the sheet). Each place registers while it is shown;
/// the last one registered presents.
struct SessionDialogs: ViewModifier {
    let session: FormSession
    @State private var id = PolicyRegistrationID.next()

    func body(content: Content) -> some View {
        let session = session
        let id = id
        let presents = { session.dialogPresenters.last == id }
        content
            .onAppear { session.dialogPresenters.append(id) }
            .onDisappear { session.dialogPresenters.removeAll { $0 == id } }
            .alert(
                session.alert?.title ?? "",
                isPresented: Binding(
                    get: { session.alert != nil && presents() },
                    set: { if !$0 { session.alert = nil } }
                ),
                presenting: session.alert,
                actions: { _ in Button("OK", role: .cancel) {} },
                message: { alert in
                    if let message = alert.message { Text(message) }
                }
            )
            .alert(
                session.confirmation?.title ?? "",
                isPresented: Binding(
                    get: { session.confirmation != nil && presents() },
                    // Deferred so a button's own resolution always wins over dismissal.
                    set: { presented in
                        if !presented { Task { @MainActor in session.resolveConfirmation(false) } }
                    }
                ),
                presenting: session.confirmation,
                actions: { request in
                    Button(request.confirmLabel, role: request.isDestructive ? .destructive : nil) {
                        session.resolveConfirmation(true)
                    }
                    Button(request.cancelLabel, role: .cancel) {
                        session.resolveConfirmation(false)
                    }
                },
                message: { request in Text(request.message) }
            )
    }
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
    }

    let id = PolicyRegistrationID.next()
    private weak var session: FormSession?

    func commit(_ policy: ChildPolicy, to session: FormSession) {
        if let previous = self.session, previous !== session {
            previous.withdrawPolicy(for: id)
        }
        self.session = session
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

