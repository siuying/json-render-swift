@testable import FormDemo
import Foundation
import JSONRenderSwiftUI
import Testing

/// The Screens mode: bundled screen fixtures, replays through the live compiler, the screen
/// catalog's prompts, and the demo's host actions (`loadMore`, the action log, `openURL`).
@MainActor
@Suite("Screen mode")
struct ScreenModeTests {
    private func makeController(_ generator: MockGenerator = MockGenerator(.chunks([]))) -> GenerationController {
        let controller = GenerationController(kind: .screen, generator: generator) {
            GenerationOptions(model: "test-model", reasoningEffort: nil)
        }
        let host = controller.screen!
        host.loadDelay = .zero
        host.refreshDelay = .zero
        host.openURL = { _ in Issue.record("openURL without a capture") }
        return controller
    }

    private func example(_ id: String) throws -> Spec {
        try #require(ExampleSpec.named(id, kind: .screen)).load()
    }

    @Test func everyExampleIsBundledAndValidatesAgainstTheScreenCatalog() async throws {
        #expect(ExampleSpec.screens.count == 17)
        let bridge = try JSONRenderBridge()
        let controller = makeController()
        for example in ExampleSpec.screens {
            let spec = try example.load()
            controller.load(spec)
            #expect(controller.spec == spec)
            let report = try await bridge.validateSpec(spec, hostActions: GenerationKind.screen.hostActions, catalog: .screen)
            #expect(report.valid, "\(example.id): \(report.issues.map(\.message))")
            #expect(!report.issues.contains { $0.code == "unknown_action" },
                    "\(example.id): every fixture action is handled: \(report.issues.map(\.message))")
        }
        #expect(GenerationKind.screen.catalog == .screen)
        #expect(GenerationKind.screen.viewModes == [.ui, .json, .jsonl, .log])
        #expect(GenerationKind.form.viewModes == [.ui, .json, .jsonl])
    }

    @Test(arguments: GenerationKind.screen.replays.map(\.id))
    func replayCompilesToTheFixture(_ id: String) async throws {
        let controller = makeController()
        let jsonl = try ExampleSpec.replayStream(named: id)
        await controller.replay(jsonl, delay: .zero).value
        #expect(controller.spec?.json == (try example(id)).json, "\(id).jsonl compiles to \(id).json")
        #expect(controller.rawJSONL == jsonl)
        #expect(controller.patchCount == jsonl.split(separator: "\n").count)
        #expect(controller.errorMessage == nil)
        #expect(controller.issues.filter(\.isError).isEmpty, "\(controller.issues.map(\.message))")
        #expect(!controller.isStreaming)
    }

    @Test func generationUsesTheScreenCatalogAndFollowUpsSendSpecAndState() async throws {
        let generator = MockGenerator(.chunks(ReplayStream.chunks(of: try ExampleSpec.replayStream(named: "feed"))))
        let controller = makeController(generator)
        await controller.generate("A team feed").value
        #expect(controller.spec?.json == (try example("feed")).json)

        let first = try #require(generator.requests.first)
        #expect(first.instructions.contains("LazyVStack"), "uses the screen catalog's system prompt")
        #expect(first.instructions.contains("NavigationSplitView"))
        #expect(first.instructions.contains(#""loadMore" with params { "statePath": string }"#), "announces the host actions")
        #expect(first.input.contains("A team feed"))

        // The user's state (a like, navigation, loaded pages) goes along with the follow-up.
        controller.session.store.set(.string("state-only-marker"), at: "/ui/marker")
        generator.behavior = .chunks([#"{"op":"replace","path":"/elements/title/props/content","value":"Team news"}"# + "\n"])
        await controller.generate("Rename it to Team news").value

        let edit = try #require(generator.requests.last)
        #expect(edit.input.contains("Rename it to Team news"))
        #expect(edit.input.contains("post-footer"), "edit mode sends the current spec")
        #expect(edit.input.contains("state-only-marker"), "edit mode sends the live state")
        #expect(controller.spec?.elements["title"]?.props["content"] == .string("Team news"))
        #expect(controller.session.store.value(at: "/ui/marker") == .string("state-only-marker"), "the edit keeps the session")
        #expect(controller.errorMessage == nil)
    }

    @Test func loadMoreAppendsPagesUntilTheDemoDataEnds() async throws {
        let controller = makeController()
        let host = try #require(controller.screen)
        controller.load(try example("feed"))
        let session = controller.session

        await session.perform("loadMore", params: ["after": .string("p3")])
        let posts = try #require(session.store.value(at: "/feed/posts")?.arrayValue)
        #expect(posts.map { $0["id"]?.stringValue } == ["p1", "p2", "p3", "p1-p2", "p2-p2", "p3-p2"])
        #expect(posts[3]["author"] == posts[0]["author"])
        #expect(session.store.value(at: "/feed/cursor") == .string("p3-p2"))
        #expect(session.store.value(at: "/feed/loading") == .bool(false))
        #expect(host.log.last?.action == "loadMore")
        #expect(host.log.last?.note == "+3 items in /feed/posts (page 2 of 4)")
        #expect(host.log.last?.params == #"{"after":"p3"}"#)

        await session.perform("loadMore")
        await session.perform("loadMore")
        await session.perform("loadMore")
        #expect(session.store.value(at: "/feed/posts")?.arrayValue?.count == 12, "four pages in all, then the data ends")
        #expect(host.log.filter { $0.action == "loadMore" }.count == 3)

        // A List whose endReached pages a Section's repeat; nextPage counts up.
        controller.load(try example("inbox"))
        await controller.session.perform("loadMore", params: ["page": 2])
        #expect(controller.session.store.value(at: "/inbox/messages")?.arrayValue?.count == 6)
        #expect(controller.session.store.value(at: "/inbox/nextPage") == .number(3))
        #expect(host.log.map(\.action) == ["loadMore"], "a new screen starts a new log")

        // An explicit statePath (what the prompt rules ask a model for).
        controller.load(try example("todos"))
        await controller.session.perform("loadMore", params: ["statePath": "/todos"])
        let tasks = try #require(controller.session.store.value(at: "/todos")?.arrayValue)
        #expect(tasks.count > 3)
        #expect(Set(tasks.compactMap { $0["id"]?.stringValue }).count == tasks.count, "new items get new keys")
    }

    /// A List repeating `/feed/items` by `id`, paged by `loadMore`, with a `loading` flag next to it.
    private func pagedList(_ ids: [String]) -> Spec {
        Spec(json: [
            "root": "list",
            "elements": [
                "list": ["type": "List", "repeat": ["statePath": "/feed/items", "key": "id"],
                         "on": ["endReached": ["action": "loadMore", "params": ["statePath": "/feed/items"]]], "children": ["row"]],
                "row": ["type": "Text", "props": ["content": ["$item": "id"]], "children": []],
            ],
            "state": ["feed": ["items": .array(ids.map { ["id": .string($0)] }), "loading": false]],
        ])
    }

    private static let paging: [String: JSONValue] = ["statePath": "/feed/items"]

    private func ids(_ session: FormSession) -> [String] {
        (session.store.value(at: "/feed/items")?.arrayValue ?? []).compactMap { $0["id"]?.stringValue }
    }

    private func loading(_ session: FormSession) -> JSONValue? {
        session.store.value(at: "/feed/loading")
    }

    /// Waits (up to 5 s) for `condition`, letting other main-actor work run.
    private func waitUntil(_ condition: () -> Bool, _ comment: Comment) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                Issue.record(comment)
                return
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Every appended row gets a key no other row has: a list shorter than a page (copies of the
    /// same item in one page) and a list whose keys already look like the generated ones.
    @Test func appendedRowsGetUniqueKeysAcrossLoads() async throws {
        let controller = makeController()
        controller.load(pagedList(["a", "a-p2"]))
        let session = controller.session
        for _ in 0..<3 {
            await session.perform("loadMore", params: Self.paging)
        }
        let keys = ids(session)
        #expect(keys.count == 2 + 3 * 3, "three pages of three")
        #expect(Set(keys).count == keys.count, "duplicate keys: \(keys)")
        #expect(Array(keys.prefix(2)) == ["a", "a-p2"], "the spec's rows keep their keys")
    }

    /// A load cancelled while it waits (its list left the screen) clears the `loading` flag it set,
    /// and the list loads again later.
    @Test func cancellingALoadClearsItsLoadingFlag() async throws {
        let controller = makeController()
        let host = try #require(controller.screen)
        controller.load(pagedList(["a", "b", "c"]))
        let session = controller.session
        host.loadDelay = .seconds(30)
        let load = Task { try await host.loadMore(Self.paging, session: session) }
        try await waitUntil({ loading(session) == .bool(true) }, "the load starts")
        load.cancel()
        _ = await load.result
        #expect(loading(session) == .bool(false), "the cancelled load clears its flag")
        #expect(ids(session) == ["a", "b", "c"])

        host.loadDelay = .zero
        try await host.loadMore(Self.paging, session: session)
        #expect(ids(session).count == 6, "the list loads again")
        #expect(loading(session) == .bool(false))
    }

    /// After a reset (a new screen, or the same one attached again) a newer load owns the list: an
    /// older load finishing or cancelled afterwards neither clears the newer one's `loading` flag,
    /// nor appends its page, nor lets another load of the list start while the newer one runs.
    @Test(arguments: [false, true], [false, true])
    func anOlderLoadLeavesANewerLoadAlone(olderIsCancelled: Bool, sameScreen: Bool) async throws {
        let controller = makeController()
        let host = try #require(controller.screen)
        controller.load(pagedList(["a", "b", "c"]))
        let first = controller.session
        host.loadDelay = olderIsCancelled ? .seconds(30) : .milliseconds(400)
        let older = Task { try await host.loadMore(Self.paging, session: first) }
        try await waitUntil({ loading(first) == .bool(true) }, "the older load starts")

        // Reset: a new screen, or the same one attached again.
        if sameScreen {
            host.attach(first)
        } else {
            controller.load(pagedList(["a", "b", "c"]))
        }
        let second = controller.session
        #expect((second === first) == sameScreen)
        host.loadDelay = .seconds(30)
        let newer = Task { try await host.loadMore(Self.paging, session: second) }
        if !sameScreen {
            try await waitUntil({ loading(second) == .bool(true) }, "the newer load starts")
        } else {
            try await Task.sleep(for: .milliseconds(50))
        }

        if olderIsCancelled { older.cancel() }
        _ = await older.result
        #expect(loading(second) == .bool(true), "the newer load is still loading")
        #expect(ids(second) == ["a", "b", "c"], "the older load appends nothing after the reset")

        // While the newer load runs, another loadMore of the list does nothing.
        host.loadDelay = .zero
        try await host.loadMore(Self.paging, session: second)
        #expect(ids(second) == ["a", "b", "c"], "no second load of the list while one runs")
        #expect(loading(second) == .bool(true))

        newer.cancel()
        _ = await newer.result
        #expect(loading(second) == .bool(false), "cancelling the newer load clears its flag")
        try await host.loadMore(Self.paging, session: second)
        #expect(ids(second).count == 6, "the list loads again")
    }

    /// Two lists whose arrays share a parent share its `loading` flag: one list's load ending
    /// (finished or cancelled) leaves the flag set while the other's is still in flight, and the
    /// last one to end clears it.
    @Test(arguments: [false, true])
    func listsSharingALoadingFlagKeepItUntilTheLastLoadEnds(firstIsCancelled: Bool) async throws {
        let controller = makeController()
        let host = try #require(controller.screen)
        controller.load(Spec(json: [
            "root": "column",
            "elements": [
                "column": ["type": "VStack", "children": ["first", "second"]],
                "first": ["type": "List", "repeat": ["statePath": "/feed/first", "key": "id"], "children": ["row"]],
                "second": ["type": "List", "repeat": ["statePath": "/feed/second", "key": "id"], "children": ["row"]],
                "row": ["type": "Text", "props": ["content": ["$item": "id"]], "children": []],
            ],
            "state": ["feed": ["first": [["id": "a"]], "second": [["id": "b"]], "loading": false]],
        ]))
        let session = controller.session
        host.loadDelay = firstIsCancelled ? .seconds(30) : .milliseconds(300)
        let first = Task { try await host.loadMore(["statePath": "/feed/first"], session: session) }
        try await waitUntil({ loading(session) == .bool(true) }, "the first load starts")
        host.loadDelay = .seconds(30)
        let second = Task { try await host.loadMore(["statePath": "/feed/second"], session: session) }
        try await Task.sleep(for: .milliseconds(50))

        if firstIsCancelled { first.cancel() }
        _ = await first.result
        let firstCount = session.store.value(at: "/feed/first")?.arrayValue?.count
        #expect(firstCount == (firstIsCancelled ? 1 : 4))
        #expect(loading(session) == .bool(true), "the second list is still loading")

        second.cancel()
        _ = await second.result
        #expect(loading(session) == .bool(false), "the last load to end clears the flag")
    }

    @Test func hostActionsReachTheLog() async throws {
        let controller = makeController()
        let host = try #require(controller.screen)
        var opened: [URL] = []
        host.openURL = { opened.append($0) }
        controller.load(Spec(json: [
            "root": "screen",
            "elements": ["screen": ["type": "VStack", "children": []]],
            "state": ["form": ["name": "Ada"]],
        ]))
        let session = controller.session

        await session.perform("submit", params: ["data": ["$state": "/form"]])
        #expect(host.log.last?.action == "submit")
        #expect(host.log.last?.params == #"{"data":{"name":"Ada"}}"#)
        #expect(controller.toast?.message == "Submitted")

        await session.perform("signOut")
        await session.perform("refresh")
        await session.perform("log", params: ["message": "Shared"])
        #expect(controller.toast?.message == "Shared")
        await session.perform("openURL", params: ["url": "https://example.com/terms"])
        await session.perform("openURL", params: ["url": "javascript:alert(1)"])
        #expect(opened == [URL(string: "https://example.com/terms")!], "only what the URL policy allows opens")
        #expect(host.log.map(\.action) == ["submit", "signOut", "refresh", "log", "openURL", "openURL"])
        #expect(host.log[4].note == "Opened")
        #expect(host.log[5].note?.hasPrefix("Rejected") == true)

        // A Markdown link the policy rejects is logged too (it never reaches openURL).
        #expect(host.urlPolicy.decision(for: URL(string: "file:///etc/hosts")!, from: .markdownLink) == .reject)
        #expect(host.urlPolicy.decision(for: URL(string: "mailto:ada@example.com")!, from: .markdownLink) == .allow)
        #expect(host.log.count == 7)
        #expect(host.log.last?.note?.contains("markdownLink") == true)

        // Navigation is the library's own: not intercepted, not logged.
        host.clearLog()
        #expect(host.log.isEmpty)
    }

    @Test func selfNavigatingScreensRunFullScreen() async throws {
        let navigating = ExampleSpec.screens.filter { ScreenHost.bringsNavigation(try? $0.load()) }.map(\.id)
        #expect(navigating == ["tabbed-app", "master-detail", "drilldown", "settings-flow", "mailbox", "store"])

        let controller = makeController()
        let host = try #require(controller.screen)
        controller.load(try example("tabbed-app"))
        #expect(host.isRunning, "a loaded app runs full screen")
        host.isRunning = false
        controller.load(try example("dashboard"))
        #expect(!host.isRunning)

        // A replay opens the runner once the root arrives; closing it keeps it closed for the run.
        await controller.replay(try ExampleSpec.replayStream(named: "master-detail"), delay: .zero).value
        #expect(host.isRunning)
        host.isRunning = false
        controller.clear()
        #expect(!host.isRunning)

        // -inline: the workspace shows the "Run full screen" card instead.
        host.autoRun = false
        controller.load(try example("drilldown"))
        #expect(!host.isRunning)
        #expect(ScreenHost.bringsNavigation(controller.spec))
    }

    /// A stream whose root is a TabView, then a VStack (and, with `backToTabs`, the TabView again).
    static func rootSwitchingStream(backToTabs: Bool) -> String {
        var lines = [
            #"{"op":"add","path":"/root","value":"app"}"#,
            #"{"op":"add","path":"/elements/app","value":{"type":"TabView","children":["one"]}}"#,
            #"{"op":"add","path":"/elements/one","value":{"type":"Tab","props":{"title":"One","systemImage":"1.circle","value":"one"},"children":["hello"]}}"#,
            #"{"op":"add","path":"/elements/hello","value":{"type":"Text","props":{"content":"Hello from the app"},"children":[]}}"#,
            #"{"op":"add","path":"/elements/plain","value":{"type":"VStack","children":["hello"]}}"#,
            #"{"op":"replace","path":"/root","value":"plain"}"#,
        ]
        if backToTabs { lines.append(#"{"op":"replace","path":"/root","value":"app"}"#) }
        return lines.joined(separator: "\n") + "\n"
    }

    /// The runner stays open while the root is not app structure for a while (mid-stream): a
    /// replay going TabView → VStack → TabView ends with the app running full screen.
    @Test func aRootThatComesBackKeepsRunningFullScreen() async throws {
        let controller = makeController()
        let host = try #require(controller.screen)
        await controller.replay(Self.rootSwitchingStream(backToTabs: true), delay: .zero).value
        #expect(controller.spec?.rootElement?.type == "TabView")
        #expect(host.isRunning, "the user never closed the runner")
    }

    /// Only the user's Close (or Clear, from the workspace) ends a run: a root that stops being app
    /// structure keeps the runner open (it shows that root in a stack).
    @Test func onlyTheUsersCloseEndsAFullScreenRun() async throws {
        let controller = makeController()
        let host = try #require(controller.screen)
        await controller.replay(Self.rootSwitchingStream(backToTabs: false), delay: .zero).value
        #expect(controller.spec?.rootElement?.type == "VStack")
        #expect(!ScreenHost.bringsNavigation(controller.spec))
        #expect(host.isRunning, "a root that isn't app structure doesn't close the runner")

        host.isRunning = false // Close
        #expect(!host.isRunning)
        host.isRunning = true // Run full screen
        controller.clear()
        #expect(!host.isRunning, "clearing leaves nothing to run")
    }

    @Test func renderLimitTruncationIsReported() throws {
        let controller = makeController()
        controller.load(try example("dashboard"))
        #expect(!controller.session.isRenderTruncated)
        controller.session.renderLimits = RenderLimits(maxDepth: 2)
        #expect(controller.session.isRenderTruncated)
    }

    @Test func modelAndLaunchOptions() {
        let model = AppModel(generator: MockGenerator(.chunks([]))) { GenerationOptions(model: "m", reasoningEffort: nil) }
        #expect(model.screens.kind == .screen)
        #expect(model.controller(for: .screen) === model.screens)
        #expect(model.forms.screen == nil && model.documents.screen == nil)

        let options = LaunchOptions(arguments: ["app", "-mode", "screen", "-screen-example", "feed", "-replay", "-tab", "log", "-inline"])
        #expect(options.mode == .screen)
        #expect(options.screenExample == "feed")
        #expect(options.replay == "")
        #expect(options.tab == .log)
        #expect(options.inline)
        #expect(!LaunchOptions(arguments: ["app"]).inline)
    }
}
