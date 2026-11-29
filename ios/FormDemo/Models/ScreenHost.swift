import Foundation
import JSONRenderSwiftUI
import Observation
import UIKit

/// A host action a screen ran, as shown in the action log.
struct ActionLogEntry: Identifiable, Equatable {
    let id: Int
    let date: Date
    let action: String
    /// The resolved params, as compact JSON (empty without params).
    let params: String
    /// What the app did with it ("+3 items …", "rejected …").
    var note: String?
    var systemImage: String
}

extension JSONRenderURLPolicy.Source {
    /// A URL passed to the spec's `openURL` action (the demo's handler runs the policy on it too).
    static let openURLAction: Self = "openURLAction"
}

/// The Screens mode's side of the app: the host actions a generated screen can call (recorded in
/// the action log, with demo behaviour for `loadMore`, `refresh` and `openURL`), the URL policy,
/// and whether a screen that brings its own navigation is running full screen.
///
/// Handlers are registered on each new ``FormSession`` (``attach(_:)``), not through the SwiftUI
/// environment, so they work wherever the session renders (the workspace canvas or the full-screen
/// runner) and in unit tests. Navigation actions are deliberately not intercepted: the library's
/// built-ins perform them, so a generated screen behaves here as it would in any host.
@MainActor
@Observable
final class ScreenHost {
    /// Root types that are app structure: such a screen is never wrapped in another navigation
    /// container, so it runs full screen instead of inside the workspace.
    nonisolated static let selfNavigatingRoots: Set<String> = ["NavigationStack", "TabView", "NavigationSplitView"]

    /// Whether `spec`'s root brings its own navigation (a stack, tabs or a split view).
    nonisolated static func bringsNavigation(_ spec: Spec?) -> Bool {
        selfNavigatingRoots.contains(spec?.rootElement?.type ?? "")
    }

    /// Custom actions the app handles (announced to the model, and not reported as unknown by
    /// validation). `refreshInbox`, `openAlbum` and `loadArticles` are the bundled fixtures' names.
    nonisolated static let hostActions: Set<String> = ["log", "loadMore", "refresh", "signOut", "refreshInbox", "openAlbum", "loadArticles"]

    /// Prompt rules describing ``hostActions`` to the model.
    nonisolated static let promptRules: [String] = [
        #"The app handles these custom actions; use no other custom actions. "loadMore" with params { "statePath": string }: call it from on.endReached of a List or lazy stack, with statePath the JSON Pointer of the array the list repeats (e.g. "/feed/posts"). The app appends a page of items to that array, and while it loads it sets the boolean "loading" next to the array to true (e.g. "/feed/loading"), so show a ProgressView with "visible": { "$state": "/feed/loading" }. "refresh" (no params): use it for on.refresh of a List. "log" with params { "message": string, "data"?: any }: records an event and shows a toast; use it for secondary buttons such as "Share" or "Add to favorites". "signOut" (no params) signs the user out; give it a confirm."#,
        #""loadArticles" with params { "statePath": string }: appends help articles ({ id, title, summary, seen }) to that array, setting the boolean "loading" next to it while it loads; call it from on.appear of a help screen's root and show a ProgressView while loading."#,
        #"The app records the data of "submit" and returns at once, so chain "onSuccess": { "action": "dismiss" } (in a Sheet) or { "action": "pop" } (on a pushed screen) to close the screen after saving. openURL opens only http, https and mailto URLs."#,
    ]

    /// Every host action run since the current screen loaded, oldest first.
    private(set) var log: [ActionLogEntry] = []
    /// The full-screen runner is open (bound to the workspace's cover). It opens when a run's root
    /// first is app structure (``runWillStart()``, ``specDidChange(_:)``) or when the user runs the
    /// screen, and closes only when the user closes it (setting `false`: the runner's Close) or
    /// clears the screen. A root that stops being app structure while it is open (mid-stream, or
    /// after an edit) leaves it open: the runner then shows that root in a navigation stack, as the
    /// workspace canvas would, until an app root comes back or the user closes it.
    var isRunning = false
    /// Whether a self-navigating screen opens full screen by itself when a run (example, replay,
    /// generation) produces it. Off with `-inline`.
    @ObservationIgnored var autoRun = true

    /// Opens URLs the policy allows (the system by default; tests capture them).
    @ObservationIgnored var openURL: @MainActor (URL) -> Void = { UIApplication.shared.open($0) }
    /// Shows a toast in the workspace (set by the controller).
    @ObservationIgnored var notify: @MainActor (Toast) -> Void = { _ in }
    /// Items `loadMore` appends per page, and how many pages a list has in all (the first is the spec's).
    @ObservationIgnored var pageSize = 3
    @ObservationIgnored var pageCount = 4
    @ObservationIgnored var loadDelay: Duration = .milliseconds(700)
    @ObservationIgnored var refreshDelay: Duration = .milliseconds(800)

    @ObservationIgnored private weak var session: FormSession?
    @ObservationIgnored private var armed = false
    /// Pages loaded so far per list pointer (the spec's items are page 1).
    @ObservationIgnored private var pages: [String: Int] = [:]
    /// The load in flight per list pointer (its id). Only that load writes to the list (its page,
    /// its `loading` flag); a reset (``attach(_:)``) forgets every load, so a load from before it
    /// never writes again.
    @ObservationIgnored private var loads: [String: Int] = [:]
    /// Loads in flight per `loading` flag pointer: lists with the same parent share one flag, which
    /// stays `true` until the last of their loads ends. A reset forgets the counts with the loads.
    @ObservationIgnored private var loadingFlags: [String: Int] = [:]
    @ObservationIgnored private var nextLoadID = 0
    @ObservationIgnored private var nextEntryID = 0

    /// The policy for URLs in the screen: `http`, `https` and `mailto`, as the library's standard
    /// one. Markdown links it rejects are logged here (allowed ones run `openURL`, logged by its handler).
    @ObservationIgnored private(set) var urlPolicy = JSONRenderURLPolicy.standard

    init() {
        urlPolicy = JSONRenderURLPolicy { [weak self] url, source in
            let decision = JSONRenderURLPolicy.standard.decision(for: url, from: source)
            if decision == .reject {
                self?.record("openURL", params: ["url": .string(url.absoluteString)],
                             note: "Rejected \(source.rawValue): only http, https and mailto open", systemImage: "hand.raised")
            }
            return decision
        }
    }

    // MARK: Session

    /// Registers the host actions on `session`, the screen now showing, and starts a new log.
    func attach(_ session: FormSession) {
        self.session = session
        log = []
        pages = [:]
        loads = [:]
        loadingFlags = [:]
        let actions = session.actions
        actions.register("submit") { [weak self] params, _ in
            self?.record("submit", params: params, note: "Data received", systemImage: "paperplane")
            self?.notify(Toast(message: "Submitted"))
        }
        actions.register("loadMore") { [weak self] params, session in
            try await self?.loadMore(params, session: session)
        }
        for action in ["refresh", "refreshInbox"] {
            actions.register(action) { [weak self] params, _ in
                guard let self else { return }
                try await Task.sleep(for: refreshDelay)
                record(action, params: params, note: "Refreshed (demo: the data stays the same)", systemImage: "arrow.clockwise")
            }
        }
        actions.register("openURL") { [weak self] params, _ in
            self?.open(params)
        }
        actions.register("log") { [weak self] params, _ in
            self?.record("log", params: params, systemImage: "text.badge.checkmark")
            self?.notify(Toast(message: params["message"]?.stringValue ?? "Event logged"))
        }
        actions.register("signOut") { [weak self] params, _ in
            self?.record("signOut", params: params, systemImage: "rectangle.portrait.and.arrow.right")
            self?.notify(Toast(message: "Signed out (demo)"))
        }
        actions.register("loadArticles") { [weak self] params, session in
            try await self?.loadArticles(params, session: session)
        }
        actions.register("openAlbum") { [weak self] params, _ in
            self?.record("openAlbum", params: params, systemImage: "photo.on.rectangle")
            self?.notify(Toast(message: "Open album"))
        }
    }

    func clearLog() {
        log = []
    }

    // MARK: Full-screen runs

    /// A run (an example, a replay or a generation) starts: the screen it produces opens full
    /// screen once it brings its own navigation.
    func runWillStart() {
        armed = autoRun
    }

    /// The controller's spec changed (streamed, loaded, fixed or cleared). The first app root of
    /// a run opens the runner; a root that isn't app structure never closes it (only the user does).
    func specDidChange(_ spec: Spec?) {
        if Self.bringsNavigation(spec), armed {
            armed = false
            isRunning = true
        }
    }

    /// The user cleared the screen: nothing is left to run.
    func screenCleared() {
        armed = false
        isRunning = false
    }

    // MARK: Actions

    private func open(_ params: [String: JSONValue]) {
        guard let string = params["url"]?.stringValue, let url = URL(string: string) else {
            record("openURL", params: params, note: "Not a URL", systemImage: "link")
            return
        }
        switch urlPolicyDecision(for: url) {
        case .allow:
            openURL(url)
            record("openURL", params: params, note: "Opened", systemImage: "link")
        case .reject, .handled:
            record("openURL", params: params, note: "Rejected: only http, https and mailto open", systemImage: "hand.raised")
        }
    }

    private func urlPolicyDecision(for url: URL) -> JSONRenderURLPolicy.Decision {
        JSONRenderURLPolicy.standard.decision(for: url, from: .openURLAction)
    }

    /// The help articles `loadArticles` loads.
    nonisolated static let articles: JSONValue = [
        ["id": "reset", "title": "Reset your password", "summary": "Use Forgot password on the sign-in screen; the link is valid for an hour.", "seen": false],
        ["id": "billing", "title": "Change your plan", "summary": "Plans change at the end of the billing period.", "seen": false],
        ["id": "export", "title": "Export your data", "summary": "Settings, then Export, sends a ZIP file by email.", "seen": false],
        ["id": "devices", "title": "Sign out of other devices", "summary": "Settings, then Security, lists every signed-in device.", "seen": false],
    ]

    /// Appends ``articles`` (those whose `id` the array doesn't have yet) to the array at the
    /// `statePath` param after ``loadDelay`` (the help fixture's `appear`), with the boolean
    /// `loading` next to the array `true` meanwhile.
    private func loadArticles(_ params: [String: JSONValue], session: FormSession) async throws {
        guard let pointer = params["statePath"]?.stringValue, let slash = pointer.lastIndex(of: "/"), !pointer.isEmpty else {
            record("loadArticles", params: params, note: "No statePath", systemImage: "arrow.down.circle")
            return
        }
        let flag = String(pointer[..<slash]) + "/loading"
        session.store.set(true, at: flag)
        defer { session.store.set(false, at: flag) }
        try await Task.sleep(for: loadDelay)
        let current = session.store.value(at: pointer)?.arrayValue ?? []
        let ids = Set(current.compactMap { $0["id"]?.stringValue })
        let added = (Self.articles.arrayValue ?? []).filter { !ids.contains($0["id"]?.stringValue ?? "") }
        session.store.set(.array(current + added), at: pointer)
        record("loadArticles", params: params, note: "Loaded \(added.count) articles", systemImage: "arrow.down.circle")
    }

    /// Appends a page of demo items to the list a `loadMore` is for: the array named by the
    /// `statePath` param, else the array repeated by (or inside) the element whose `endReached`
    /// runs `loadMore`. Items are copies of the list's first items, each with a repeat key no other
    /// item has (``newKey(for:page:taken:)``). While it loads, a boolean `loading` next to the array
    /// is `true` (cleared when it ends, is cancelled or fails, and only once no other list's load
    /// that shares the flag is still running); a `cursor` string next to it is set
    /// to the last new key, `nextPage` is incremented and `hasMore` turns `false` on the last page.
    /// One load per list at a time; a load writes only while it is the list's current one (no reset
    /// since it started).
    func loadMore(_ params: [String: JSONValue], session: FormSession) async throws {
        guard let list = Self.pagedList(params, in: session) else {
            record("loadMore", params: params, note: "No list to page", systemImage: "arrow.down.circle")
            return
        }
        let pointer = list.pointer
        let page = (pages[pointer] ?? 1) + 1
        guard page <= pageCount, loads[pointer] == nil else { return }
        nextLoadID += 1
        let id = nextLoadID
        loads[pointer] = id
        defer { if loads[pointer] == id { loads[pointer] = nil } }
        /// Whether this load still owns the list: no reset (a new screen) since it started.
        func isCurrent() -> Bool { loads[pointer] == id && self.session === session }

        let parent = JSONPointer.pointer(Array(JSONPointer.segments(pointer).dropLast()))
        let store = session.store
        let loading = parent + "/loading"
        let hasLoading = store.value(at: loading)?.boolValue != nil
        if hasLoading {
            loadingFlags[loading, default: 0] += 1
            store.set(true, at: loading)
        }
        /// This load is over: whether it was the last one using the flag (which then clears).
        func releasesFlag() -> Bool {
            guard hasLoading else { return false }
            let remaining = (loadingFlags[loading] ?? 1) - 1
            loadingFlags[loading] = remaining > 0 ? remaining : nil
            return remaining <= 0
        }
        do {
            try await Task.sleep(for: loadDelay)
        } catch {
            // Cancelled (the list left the screen): clear the flag, unless a reset happened since.
            if isCurrent(), releasesFlag() { store.set(false, at: loading) }
            throw error
        }
        // After a reset the counts are gone with the loads: nothing to release.
        guard isCurrent() else { return }

        let items = store.value(at: pointer)?.arrayValue ?? []
        guard !items.isEmpty else {
            if releasesFlag() { store.set(false, at: loading) }
            record("loadMore", params: params, note: "\(pointer) is empty: nothing to copy", systemImage: "arrow.down.circle")
            return
        }
        var taken = Set(items.compactMap { item in list.key.flatMap { item[$0] }.map(Self.keyString) })
        let added: [JSONValue] = (0..<pageSize).map { index in
            let item = items[index % items.count]
            guard let key = list.key, var object = item.objectValue else { return item }
            object[key] = .string(Self.newKey(for: object[key].map(Self.keyString) ?? "item", page: page, taken: &taken))
            return .object(object)
        }
        var writes: [(pointer: String, value: JSONValue?)] = [(pointer, .array(items + added))]
        if releasesFlag() { writes.append((loading, false)) }
        if store.value(at: parent + "/cursor")?.stringValue != nil, let key = list.key, let last = added.last?[key] {
            writes.append((parent + "/cursor", last))
        }
        if let next = store.value(at: parent + "/nextPage")?.intValue {
            writes.append((parent + "/nextPage", .number(Double(next + 1))))
        }
        if store.value(at: parent + "/hasMore")?.boolValue != nil {
            writes.append((parent + "/hasMore", .bool(page < pageCount)))
        }
        store.update(writes)
        pages[pointer] = page
        record("loadMore", params: params, note: "+\(added.count) items in \(pointer) (page \(page) of \(pageCount))",
               systemImage: "arrow.down.circle")
    }

    /// A repeat key for a copy of the item keyed `key` on `page`, not in `taken` (which gets it):
    /// `<key>-p<page>`, else `<key>-p<page>-2`, `-3`, … (a list shorter than a page copies an item
    /// more than once; a list's own keys can look like generated ones).
    static func newKey(for key: String, page: Int, taken: inout Set<String>) -> String {
        let base = "\(key)-p\(page)"
        var candidate = base
        var suffix = 1
        while taken.contains(candidate) {
            suffix += 1
            candidate = "\(base)-\(suffix)"
        }
        taken.insert(candidate)
        return candidate
    }

    private static func keyString(_ value: JSONValue) -> String {
        value.stringValue ?? value.jsonString()
    }

    /// The array a `loadMore` pages, and its repeat key.
    static func pagedList(_ params: [String: JSONValue], in session: FormSession) -> (pointer: String, key: String?)? {
        guard let spec = session.spec else { return nil }
        if let pointer = params["statePath"]?.stringValue, session.store.value(at: pointer)?.arrayValue != nil {
            let key = spec.elements.values.first { $0.repeat?.statePath.stringValue == pointer }?.repeat?.key
            return (pointer, key)
        }
        for key in spec.elements.keys.sorted() {
            guard spec.elements[key]?.on["endReached"]?.contains(where: { $0.action == "loadMore" }) == true else { continue }
            if let list = firstRepeat(from: key, in: spec) { return list }
        }
        return nil
    }

    /// The first repeated array at or below `key` (breadth first).
    private static func firstRepeat(from key: String, in spec: Spec) -> (pointer: String, key: String?)? {
        var queue = [key]
        var seen: Set<String> = []
        while !queue.isEmpty {
            let current = queue.removeFirst()
            guard seen.insert(current).inserted, let element = spec.elements[current] else { continue }
            if let config = element.repeat, let pointer = config.statePath.stringValue, pointer.hasPrefix("/") {
                return (pointer, config.key)
            }
            queue.append(contentsOf: element.children)
        }
        return nil
    }

    // MARK: Log

    func record(_ action: String, params: [String: JSONValue], note: String? = nil, systemImage: String = "bolt") {
        nextEntryID += 1
        let params = params.isEmpty ? "" : JSONValue.object(params).jsonString()
        log.append(ActionLogEntry(id: nextEntryID, date: .now, action: action, params: params, note: note, systemImage: systemImage))
        print("[FormDemo] action:", action, params, note ?? "")
    }
}
