import Foundation
import OSLog

/// A host action handler. `params` are fully resolved (no expressions remain).
public typealias ActionHandler = @MainActor @Sendable (_ params: [String: JSONValue], _ session: FormSession) async throws -> Void

/// Resolves and executes action bindings.
///
/// Order of precedence for an action name:
/// 1. State built-ins: `setState`, `pushState`, `removeState`, `resetForm`.
/// 2. `submit`: validates the visible fields (with screen semantics, those in its scope:
///    ``FormSession/submitFields(trigger:scope:)``); only when all pass is the host's `submit`
///    handler invoked.
/// 3. Host handlers (registered here or with `.onJSONRenderAction`).
/// 4. Built-ins the host may override: `showAlert`, `openURL`, and, for a session with screen
///    semantics (``FormSession/hasScreenSemantics``), the navigation actions `push`, `pop`,
///    `popToRoot`, `selectTab`, `present` and `dismiss` (``FormSession/navigate(_:params:)``).
///    A host handler for a navigation action then gets the params with the target resolved
///    (`$target`, and its key as `stack`, `tabView` or `sheet`); it can veto the navigation by
///    returning (or throwing) and perform it with ``FormSession/navigate(_:params:)``, which acts
///    on exactly that target. Without screen semantics those names are ordinary host actions.
/// 5. Anything else is logged and ignored.
@MainActor
public final class ActionDispatcher {
    private enum Outcome { case completed, halted }

    private unowned let session: FormSession
    private var handlers: [String: ActionHandler] = [:]
    /// Handlers supplied through the SwiftUI environment; they take precedence.
    var environmentHandlers: [String: ActionHandler] = [:]
    private var idCounter = 0

    init(session: FormSession) {
        self.session = session
    }

    /// Registers (or replaces) the handler for an action name.
    public func register(_ action: String, handler: @escaping ActionHandler) {
        handlers[action] = handler
    }

    public func unregister(_ action: String) {
        handlers[action] = nil
    }

    func handler(for action: String) -> ActionHandler? {
        environmentHandlers[action] ?? handlers[action]
    }

    /// Executes bindings in order. Each binding's params are resolved against the
    /// live state, so later bindings observe earlier mutations. The chain stops when a
    /// binding halts: `submit` fails validation, a confirmation is cancelled, or a
    /// handler throws without an `onError` (mirroring core, where these reject).
    public func dispatch(_ bindings: [ActionBinding], datum: JSONValue? = nil) async {
        await run(bindings, datum: datum, while: { true })
    }

    /// The navigation built-ins (``FormSession/navigate(_:params:)``).
    nonisolated static let navigationActions: Set<String> = ["push", "pop", "popToRoot", "selectTab", "present", "dismiss"]

    public func dispatch(_ binding: ActionBinding) async {
        await run(binding, while: { true })
    }

    /// Runs bindings while `isCurrent()` holds (checked before each binding and after every
    /// suspension). Returns `false` when the chain halted or became stale.
    /// - Parameter origin: the repeat item the chain acts for. Its `$item`, `$index` and item
    ///   pointers resolve at each binding after the binding's confirmation (and each follow-up
    ///   after the handler before it returned), against where the item is then. Once its lifetime
    ///   ended the chain halts, unless one of its own state built-ins ended it: then later bindings
    ///   resolve against the item's last value, and state built-ins whose destination is an
    ///   expression halt the chain instead of acting on whatever item took its place
    ///   (``ActionOrigin``).
    /// - Parameter trigger: the instance whose event, watcher or lifecycle started the chain: the
    ///   navigation actions act on the stack, tab view or sheet nearest to it, and `submit`
    ///   validates the fields of its scope. `nil` for the host's ``FormSession/perform(_:params:)``.
    @discardableResult
    func run(
        _ bindings: [ActionBinding], datum: JSONValue? = nil, origin: ActionOrigin? = nil, trigger: InstancePath? = nil,
        while isCurrent: () -> Bool
    ) async -> Bool {
        for binding in bindings {
            guard isCurrent(), await run(binding, datum: datum, origin: origin, trigger: trigger, while: isCurrent) else { return false }
        }
        return true
    }

    @discardableResult
    func run(
        _ binding: ActionBinding, datum: JSONValue? = nil, origin: ActionOrigin? = nil, trigger: InstancePath? = nil,
        while isCurrent: () -> Bool
    ) async -> Bool {
        guard isCurrent() else { return false }
        let state = session.store.peek(at: "") ?? .object([:])
        // Outside a repeat item, params resolve before the confirmation, as in core. An item's
        // chain resolves them once confirmed: the item may have moved or gone meanwhile.
        var params = origin == nil ? resolve(binding.params, datum: datum, scope: nil) : [:]
        if let confirm = binding.confirm {
            // A chain that may not go on asks nothing (and so never replaces a confirmation
            // another chain is waiting for).
            if let origin, stop(binding, at: origin.target()) { return false }
            let confirmed = await session.requestConfirmation(
                title: Expressions.interpolateConfirm(confirm.title, state: state),
                message: Expressions.interpolateConfirm(confirm.message, state: state),
                confirmLabel: confirm.confirmLabel,
                cancelLabel: confirm.cancelLabel,
                isDestructive: confirm.isDestructive
            )
            guard confirmed, isCurrent() else { return false }
        }
        if let origin {
            let target = origin.target()
            if stop(binding, at: target) { return false }
            params = resolve(binding.params, datum: datum, scope: target.scope)
        }

        do {
            let outcome = try await execute(binding.action, params: params, origin: origin, trigger: trigger)
            guard outcome == .completed, isCurrent() else { return false }
            if let onSuccess = binding.onSuccess {
                return await runFollowUp(onSuccess, error: nil, origin: origin, trigger: trigger, while: isCurrent)
            }
            return true
        } catch {
            guard let onError = binding.onError else {
                Logger.jsonRender.error("Action \(binding.action, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                return false
            }
            guard isCurrent() else { return false }
            return await runFollowUp(onError, error: error, origin: origin, trigger: trigger, while: isCurrent)
        }
    }

    /// Whether a chain whose item resolves to `target` must stop before `binding`: its item was
    /// retired by something other than the chain, or it is gone and the binding writes to a
    /// computed destination, which could be where the item was (``ActionOrigin``).
    private func stop(_ binding: ActionBinding, at target: ActionTarget) -> Bool {
        if target.halts {
            Logger.jsonRender.info("\(binding.action, privacy: .public) of a repeat item that was retired meanwhile; the chain stops")
            return true
        }
        if target.isDetached, binding.hasComputedDestination(screenSemantics: session.hasScreenSemantics) {
            Logger.jsonRender.warning("\(binding.action, privacy: .public) of a gone repeat item writes to a computed destination; the chain stops")
            return true
        }
        return false
    }

    private func resolve(_ params: [String: JSONValue], datum: JSONValue?, scope: RepeatScope?) -> [String: JSONValue] {
        let state = session.store.peek(at: "") ?? .object([:])
        var resolved: [String: JSONValue] = [:]
        for (key, value) in params {
            if let path = value["$datum"]?.stringValue {
                resolved[key] = datum.map { path.isEmpty ? $0 : ($0.value(at: path) ?? .null) } ?? .null
            } else {
                resolved[key] = Expressions.resolveActionParam(value, state: state, scope: scope)
            }
        }
        return resolved
    }

    // MARK: Execution

    /// Runs `body` (one of the chain's own state writes) as the chain's item while it is attached
    /// (``FormSession/write(as:_:)``), noting whether it retired the item (``ActionOrigin``).
    private func write(as origin: ActionOrigin?, _ body: () -> Void) {
        guard let origin else { return body() }
        let writer = origin.writer
        origin.runOwnStep { session.write(as: writer, body) }
    }

    /// Runs `action` for `origin`, started by `trigger`.
    private func execute(
        _ action: String, params: [String: JSONValue], origin: ActionOrigin?, trigger: InstancePath?
    ) async throws -> Outcome {
        let store = session.store
        let session = session
        switch action {
        case "setState":
            guard let path = params["statePath"]?.stringValue, !path.isEmpty else { return .completed }
            write(as: origin) { store.set(params["value"], at: path) }
            return .completed

        case "pushState":
            guard let path = params["statePath"]?.stringValue, !path.isEmpty else { return .completed }
            let item = resolveIDTokens(params["value"]) ?? .null
            let items = store.peek(at: path)?.arrayValue ?? []
            var writes: [(pointer: String, value: JSONValue?)] = [(path, .array(items + [item]))]
            if let clear = params["clearStatePath"]?.stringValue, !clear.isEmpty {
                writes.append((clear, .string("")))
            }
            write(as: origin) { store.update(writes) }
            return .completed

        case "removeState":
            guard let path = params["statePath"]?.stringValue, let index = params["index"]?.doubleValue else {
                return .completed
            }
            let items = store.peek(at: path)?.arrayValue ?? []
            let kept = items.enumerated().filter { Double($0.offset) != index }.map(\.element)
            write(as: origin) { store.set(.array(kept), at: path) }
            return .completed

        case "resetForm":
            write(as: origin) { session.resetForm(statePath: params["statePath"]?.stringValue, value: params["value"]) }
            return .completed

        case "submit":
            // Without screen semantics `scope` is an ordinary param: every visible field counts.
            let valid = session.hasScreenSemantics
                ? session.validateForSubmit(trigger: trigger, scope: params["scope"]?.stringValue)
                : session.validateAll()
            guard valid else { return .halted }
            return try await runHost(action, params: params)

        case _ where session.hasScreenSemantics && Self.navigationActions.contains(action):
            // A spec never names a target instance itself: `$target` is the host's token.
            var params = params
            params[FormSession.targetParam] = nil
            if handler(for: action) != nil {
                return try await runHost(action, params: session.navigationParams(action, params: params, trigger: trigger))
            }
            let navigation = try session.navigationWrite(action, params: params, trigger: trigger)
            write(as: origin) { session.apply(navigation) }
            return .completed

        default:
            if handler(for: action) != nil { return try await runHost(action, params: params) }
            switch action {
            case "showAlert":
                let alert = AlertRequest(
                    title: params["title"].map(JS.toString) ?? "",
                    message: params["message"].map(JS.toString)
                )
                session.alert = alert
                session.noteDialogOrigin(alert.id)
            case "openURL":
                guard let string = params["url"]?.stringValue, let url = URL(string: string) else {
                    Logger.jsonRender.warning("openURL: invalid url param")
                    break
                }
                session.open(url)
            default:
                Logger.jsonRender.warning("No handler registered for action: \(action, privacy: .public)")
            }
            return .completed
        }
    }

    private func runHost(_ action: String, params: [String: JSONValue]) async throws -> Outcome {
        guard let handler = handler(for: action) else {
            Logger.jsonRender.warning("No handler registered for action: \(action, privacy: .public)")
            return .completed
        }
        session.actionStarted(action)
        defer { session.actionFinished(action) }
        try await handler(params, session)
        return .completed
    }

    /// `onSuccess` / `onError`: `{ "set": { ptr: value } }` or `{ "action", "params"? }`.
    private func runFollowUp(
        _ followUp: JSONValue, error: Error?, origin: ActionOrigin?, trigger: InstancePath?, while isCurrent: () -> Bool
    ) async -> Bool {
        if let assignments = followUp["set"]?.objectValue {
            // Literal pointers: they run unless the chain's item was retired by something else.
            if origin?.target().halts == true { return false }
            let writes = assignments.map { pointer, value -> (pointer: String, value: JSONValue?) in
                if let error, value == .string("$error.message") {
                    return (pointer, .string(error.localizedDescription))
                }
                return (pointer, value)
            }
            write(as: origin) { session.store.update(writes) }
        } else if let binding = ActionBinding(json: followUp) {
            return await run(binding, origin: origin, trigger: trigger, while: isCurrent)
        } else if followUp["navigate"] != nil {
            Logger.jsonRender.info("onSuccess.navigate is not supported by the SwiftUI runtime")
        }
        return true
    }

    /// `pushState` id tokens: `"$id"` or `{ "$id": true }` become unique ids.
    private func resolveIDTokens(_ value: JSONValue?) -> JSONValue? {
        switch value {
        case .string("$id")?:
            return .string(nextID())
        case .object(let members)?:
            if members.count == 1, members["$id"] != nil { return .string(nextID()) }
            return .object(members.mapValues { resolveIDTokens($0) ?? .null })
        case .array(let items)?:
            return .array(items.map { resolveIDTokens($0) ?? .null })
        default:
            return value
        }
    }

    private func nextID() -> String {
        idCounter += 1
        return "\(Int(Date().timeIntervalSince1970 * 1000))-\(idCounter)"
    }
}
