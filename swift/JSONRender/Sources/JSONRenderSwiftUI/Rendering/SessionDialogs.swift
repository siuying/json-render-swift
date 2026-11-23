import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Presents the alerts and confirmation dialogs a session's actions request. Every place showing
/// the session is a presenter: the ``JSONRenderView`` (a root) and the content of each sheet
/// presented from it. A dialog is shown by the top presenter of the view it was asked for from
/// (the view whose button, row or link started the chain; for the host's own requests, the last
/// view shown): the view itself, or the sheet presented on top of it, or the one on top of that
/// (``FormSession/dialogPresenter(origin:)``), because a view that presents a sheet can't present
/// an alert. While that top presenter isn't ready (a sheet on its way or in a transition) the
/// dialog waits. The first presenter to show a dialog keeps it, and only the presenter showing it
/// can dismiss it: a late dismissal callback never answers a dialog shown elsewhere.
struct SessionDialogs: ViewModifier {
    let session: FormSession
    /// The sheet whose content this is; `nil` for a ``JSONRenderView``.
    var sheet: InstancePath?

    @Environment(\.jsonRenderDialogRoot) private var inheritedRoot
    @State private var registration = DialogPresenterRegistration()
    @State private var appearance = PresenterAppearance()

    func body(content: Content) -> some View {
        let session = session
        let registration = registration
        let id = registration.id
        let root = sheet == nil ? id : (inheritedRoot ?? id)
        let sheet = sheet
        let appearance = appearance
        let alert = session.alert
        let confirmation = session.confirmation
        let showsAlert = alert.map { session.presents($0.id, origin: session.dialogOrigin(of: $0.id), by: id) } ?? false
        let showsConfirmation = confirmation.map { session.presents($0.id, origin: session.dialogOrigin(of: $0.id), by: id) } ?? false
        content
            .environment(\.jsonRenderDialogRoot, root)
            .modifier(ReadinessProbeModifier(isSheet: sheet != nil, appearance: appearance, session: session, presenter: id))
            // Registered with the session shown now: a view given another session (SwiftUI keeps
            // its identity) moves its registration over, so it presents the new session's dialogs.
            .onChange(of: ObjectIdentifier(session), initial: true) {
                registration.register(DialogPresenter(id: id, root: root, sheet: sheet, isReady: sheet == nil || appearance.isReady), with: session)
            }
            .onAppear {
                registration.register(DialogPresenter(id: id, root: root, sheet: sheet, isReady: sheet == nil || appearance.isReady), with: session)
            }
            // A presenter that disappears while still presented (a full-screen cover hides the
            // sheet or view under it) stays registered but not ready, so the walk to the topmost
            // presenter goes on through it; a dismissed sheet's presenter is withdrawn
            // (``FormSession/dialogPresenterDisappeared(_:)``).
            .onDisappear { registration.disappeared() }
            .alert(
                alert?.title ?? "",
                isPresented: Binding(
                    get: { showsAlert },
                    set: { if !$0, let alert { session.alertDismissed(alert.id, by: id) } }
                ),
                presenting: alert,
                actions: { _ in Button("OK", role: .cancel) {} },
                message: { alert in
                    if let message = alert.message { Text(message) }
                }
            )
            .alert(
                confirmation?.title ?? "",
                isPresented: Binding(
                    get: { showsConfirmation },
                    // Deferred so a button's own answer always wins over the dismissal.
                    set: { presented in
                        if !presented, let request = confirmation?.id {
                            Task { @MainActor in session.answerConfirmation(request, false, by: id) }
                        }
                    }
                ),
                presenting: confirmation,
                actions: { request in
                    Button(request.confirmLabel, role: request.isDestructive ? .destructive : nil) {
                        session.answerConfirmation(request.id, true, by: id)
                    }
                    Button(request.cancelLabel, role: .cancel) {
                        session.answerConfirmation(request.id, false, by: id)
                    }
                },
                message: { request in Text(request.message) }
            )
    }
}

/// A presenter's registration with the session it shows, while it is shown. It follows the view's
/// session: registering with another session withdraws it from the previous one.
@MainActor
final class DialogPresenterRegistration {
    let id = PolicyRegistrationID.next()
    private weak var session: FormSession?

    func register(_ presenter: DialogPresenter, with session: FormSession) {
        if let previous = self.session, previous !== session {
            previous.removeDialogPresenter(id)
        }
        self.session = session
        session.registerDialogPresenter(presenter)
    }

    func withdraw() {
        session?.removeDialogPresenter(id)
        session = nil
    }

    /// The view went off screen (``FormSession/dialogPresenterDisappeared(_:)``).
    func disappeared() {
        session?.dialogPresenterDisappeared(id)
    }

    /// Withdrawn when the view's state is released (that can happen in the middle of a view
    /// update): on the next main-actor turn.
    isolated deinit {
        guard let session else { return }
        let id = id
        Task { @MainActor in session.removeDialogPresenter(id) }
    }
}

/// Puts a ``PresenterReadinessProbe`` behind a sheet's content. A root presenter has none: it is
/// ready once it appeared (and its view stays free of platform views, so `ImageRenderer` can draw
/// it).
private struct ReadinessProbeModifier: ViewModifier {
    let isSheet: Bool
    let appearance: PresenterAppearance
    let session: FormSession
    let presenter: PolicyRegistrationID

    func body(content: Content) -> some View {
        if isSheet {
            content.background { PresenterReadinessProbe(appearance: appearance, session: session, presenter: presenter).accessibilityHidden(true) }
        } else {
            content
        }
    }
}

/// Whether a sheet presenter's view controller has appeared (its presentation finished) and not
/// started to go.
@MainActor
final class PresenterAppearance {
    #if canImport(UIKit)
    var isReady = false
    #else
    /// On macOS a sheet presents dialogs as soon as its content is shown.
    var isReady = true
    #endif
}

#if canImport(UIKit)
/// Reports when the view controller showing a presenter finished appearing (a sheet's presentation
/// transition is over) and when it starts to disappear: a sheet presents dialogs only in between.
private struct PresenterReadinessProbe: UIViewControllerRepresentable {
    let appearance: PresenterAppearance
    let session: FormSession
    let presenter: PolicyRegistrationID

    func makeUIViewController(context: Context) -> Controller {
        Controller(report: report)
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.report = report
    }

    private var report: @MainActor (Bool) -> Void {
        let appearance = appearance
        let session = session
        let presenter = presenter
        return { ready in
            appearance.isReady = ready
            session.setDialogPresenter(presenter, ready: ready)
        }
    }

    final class Controller: UIViewController {
        var report: @MainActor (Bool) -> Void

        init(report: @escaping @MainActor (Bool) -> Void) {
            self.report = report
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
            view.isAccessibilityElement = false
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            report(true)
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            report(false)
        }
    }
}
#else
private struct PresenterReadinessProbe: View {
    let appearance: PresenterAppearance
    let session: FormSession
    let presenter: PolicyRegistrationID

    var body: some View { Color.clear.frame(width: 0, height: 0) }
}
#endif

extension EnvironmentValues {
    /// The ``JSONRenderView`` (its dialog presenter) the views below belong to; sheets presented
    /// from it inherit it.
    @Entry var jsonRenderDialogRoot: PolicyRegistrationID?
}
