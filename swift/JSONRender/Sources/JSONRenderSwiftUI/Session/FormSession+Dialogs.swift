import Foundation

/// A place showing a session that can present its alerts and confirmations: a ``JSONRenderView``
/// (a root), or the content of a `Sheet` presented from one.
struct DialogPresenter: Equatable {
    let id: PolicyRegistrationID
    /// The ``JSONRenderView`` it belongs to (its own id for a root).
    let root: PolicyRegistrationID
    /// The sheet instance whose content it is; `nil` for a root.
    let sheet: InstancePath?
    /// Shown and not in a transition: a root once it appeared; a sheet once its presentation
    /// finished (on iOS, once its view controller appeared), until it starts to go.
    var isReady: Bool
}

/// The ``JSONRenderView`` a chain was started from (its dialog root), carried by the chain's task so
/// the dialogs it asks for are presented where the user is.
enum DialogOrigin {
    @TaskLocal static var current: PolicyRegistrationID?
}

extension FormSession {
    /// How long a sheet that state presents but whose content hasn't registered yet holds back the
    /// session's dialogs: its presentation is on its way. A sheet that never shows (its anchor isn't
    /// on screen) stops holding them back after this.
    static let presentationGrace: Duration = .seconds(1)

    // MARK: Presenters

    /// Registers a place that presents the session's dialogs (``SessionDialogs``).
    func registerDialogPresenter(_ presenter: DialogPresenter) {
        if let index = dialogPresenters.firstIndex(where: { $0.id == presenter.id }) {
            if dialogPresenters[index] != presenter { dialogPresenters[index] = presenter }
        } else {
            dialogPresenters.append(presenter)
        }
    }

    /// A registered presenter became ready, or stopped being ready (a transition started).
    func setDialogPresenter(_ id: PolicyRegistrationID, ready: Bool) {
        guard let index = dialogPresenters.firstIndex(where: { $0.id == id }), dialogPresenters[index].isReady != ready else { return }
        dialogPresenters[index].isReady = ready
    }

    func removeDialogPresenter(_ id: PolicyRegistrationID) {
        dialogPresenters.removeAll { $0.id == id }
    }

    // MARK: Choosing the presenter

    /// The presenter that shows a dialog asked for from the view `origin` (any view when `nil`, or
    /// when that view is gone: the last one registered), now: starting at that view, the presenter
    /// of the sheet presented on top, then of the sheet presented on top of that, and so on, to the
    /// topmost. Only that one's readiness counts (a full-screen cover takes the sheet under it off
    /// screen, so the sheet stops being ready while the cover is up). `nil` (the dialog waits) while
    /// the topmost isn't ready: a sheet on its way (state presents it but its content hasn't
    /// registered yet, for ``presentationGrace``) or in a transition. Observes the presenters, the
    /// plan and the grace period.
    func dialogPresenter(origin: PolicyRegistrationID?) -> PolicyRegistrationID? {
        let presenters = dialogPresenters
        _ = planRevision
        _ = presentationClock
        let roots = presenters.filter { $0.sheet == nil }
        guard var current = roots.first(where: { $0.id == origin }) ?? roots.last else { return nil }
        let root = current.id
        let plan = renderPlan
        let now = ContinuousClock.now
        while true {
            let sheets = presentedSheets(under: current.sheet, in: plan)
            if let next = presenters.first(where: { $0.root == root && $0.sheet.map(sheets.contains) == true }) {
                current = next
                continue
            }
            let onItsWay = sheets.contains { sheet in
                sheetPresentedAt[sheet].map { now - $0 < Self.presentationGrace } ?? false
            }
            return onItsWay || !current.isReady ? nil : current.id
        }
    }

    /// The sheets presented now whose nearest enclosing sheet is `scope` (`nil`: none), in render order.
    private func presentedSheets(under scope: InstancePath?, in plan: RenderPlan) -> [InstancePath] {
        guard let spec = storedSpecValue else { return [] }
        return plan.presentations.filter(\.value.presented).keys.sorted().compactMap { instance in
            var enclosing = plan.instances[instance].parent
            while let index = enclosing, spec.elements[plan.instances[index].key]?.type != NavigationElements.sheet {
                enclosing = plan.instances[index].parent
            }
            return enclosing.map(plan.path(to:)) == scope ? plan.path(to: instance) : nil
        }
    }

    /// Whether `presenter` shows the dialog `request` (asked for from `origin`). The first presenter
    /// to show a dialog keeps it while it is registered, so a dialog never moves to another place
    /// while it is on screen.
    func presents(_ request: UUID, origin: PolicyRegistrationID?, by presenter: PolicyRegistrationID) -> Bool {
        if let bound = dialogBindings[request], dialogPresenters.contains(where: { $0.id == bound }) {
            return bound == presenter
        }
        guard dialogPresenter(origin: origin) == presenter else { return false }
        dialogBindings[request] = presenter
        return true
    }

    /// Records, when a re-plan presented sheets, when each started to be presented (and lets the
    /// dialogs waiting for it look again once its grace period is over).
    func notePresentations(from previous: RenderPlan?, to plan: RenderPlan) {
        let presented = Set(plan.presentations.filter(\.value.presented).keys.map(plan.path(to:)))
        let before = previous.map { previous in Set(previous.presentations.filter(\.value.presented).keys.map(previous.path(to:))) } ?? []
        sheetPresentedAt = sheetPresentedAt.filter { presented.contains($0.key) }
        let new = presented.subtracting(before)
        guard !new.isEmpty else { return }
        let now = ContinuousClock.now
        for sheet in new { sheetPresentedAt[sheet] = now }
        Task { [weak self] in
            try? await Task.sleep(for: Self.presentationGrace)
            self?.presentationClock &+= 1
        }
    }

    // MARK: Requests

    /// The view a new dialog is asked for from (``DialogOrigin``).
    func noteDialogOrigin(_ request: UUID) {
        if let origin = DialogOrigin.current { dialogOrigins[request] = origin }
    }

    /// The view the dialog `request` was asked for from.
    func dialogOrigin(of request: UUID) -> PolicyRegistrationID? {
        dialogOrigins[request]
    }

    /// Forgets where the dialog `request` was asked from and who shows it.
    func forgetDialog(_ request: UUID) {
        dialogOrigins[request] = nil
        dialogBindings[request] = nil
    }

    /// The confirmation `request` was answered (`true`: confirmed) in the presenter that shows it.
    /// Nothing happens unless it is still the pending confirmation and `presenter` showed it: a late
    /// dismissal callback from one place can't answer a request another place shows.
    func answerConfirmation(_ request: UUID, _ confirmed: Bool, by presenter: PolicyRegistrationID) {
        guard confirmation?.id == request, dialogBindings[request] == presenter else { return }
        resolveConfirmation(confirmed)
    }

    /// The presenter showing the alert `request` dismissed it.
    func alertDismissed(_ request: UUID, by presenter: PolicyRegistrationID) {
        guard alert?.id == request, dialogBindings[request] == presenter else { return }
        alert = nil
    }
}
