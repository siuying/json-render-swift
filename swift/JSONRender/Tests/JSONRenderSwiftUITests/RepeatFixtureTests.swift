import Foundation
import SwiftUI
import Testing
@testable import JSONRenderSwiftUI

/// The repeat fixtures streamed line by line. A list the stream changes after the user touched it
/// is the stream's: its rows' values and validation reset, and the rows render in the streamed
/// order, identified by their key.
@Suite("Repeat fixtures", .serialized)
@MainActor
struct RepeatFixtureTests {
    private func path(_ steps: [(String, String?)]) -> InstancePath {
        InstancePath(scope: .main, steps: steps.map { InstancePath.Step(key: $0.0, item: $0.1.map { .key($0, occurrence: 0) }) })
    }

    /// Streams `file` into a session, calling `afterElements` once every element has arrived
    /// (before the trailing state patches).
    private func stream(_ file: String, afterElements: (FormSession) -> Void) async throws -> FormSession {
        let bridge = try #require(BridgeTests.bridge)
        let compiler = try await bridge.makeStreamCompiler()
        let session = FormSession()
        var elementsDone = false
        for line in try Fixtures.text(file).split(separator: "\n") {
            if !elementsDone, line.contains("\"path\":\"/state/") {
                elementsDone = true
                afterElements(session)
            }
            session.spec = try await compiler.push(line + "\n").spec
            ScreenHosting.mount(session)
        }
        session.spec = try await compiler.finish()
        return session
    }

    @Test func streamedFeedItemsResetTheirValuesWhenTheStreamChangesTheList() async throws {
        let p2 = path([("screen", nil), ("content", nil), ("posts", nil), ("post", "p2")])
        let session = try await stream("screens/feed.jsonl") { session in
            #expect(session.renderPlan.instance(at: p2) != nil)
            session.lifetime(at: p2).set("draft reply", for: "value")
        }
        #expect(session.localValues.value("value", at: p2) == nil, "the stream inserted and moved posts: the list is the stream's")
        let plan = session.renderPlan
        let order = (plan.instancesByKey["post"] ?? []).compactMap { plan.instances[$0].item?.description }
        #expect(order == ["p1", "p2", "p3"])
        #expect(plan.instance(at: p2).flatMap { plan.instances[$0].scope?.index } == 1)
        session.lifetime(at: p2).set("draft reply", for: "value")
        session.spec = Spec(json: try #require(session.spec).json.setting(session.initialState.setting(true, at: "/feed/loading"), at: "/state"))
        #expect(session.localValues.value("value", at: p2) == "draft reply", "a streamed change outside the list keeps it")
    }

    @Test func streamedTodosResetTheirErrorsWhenTheStreamChangesTheList() async throws {
        let t2 = path([("list", nil), ("open-section", nil), ("open-row", "t2"), ("open-title", nil)])
        let session = try await stream("screens/todos.jsonl") { session in
            session.store.set("", at: "/todos/0/title")
            #expect(!session.validateAll())
        }
        let field = try #require(session.visibleFields.first { $0.instance == t2 })
        #expect(field.path == "/todos/1/title", "t2 renders behind the streamed t1")
        #expect(session.store.peek(at: "/todos/1/title") == "Renew passport", "the user's clearing is reset by the stream")
        #expect(session.validation.field(for: field).errors.isEmpty, "and so is t2's error")
        #expect(session.visibleFields.allSatisfy { session.validation.field(for: $0).errors.isEmpty })
    }

    @Test func todosAddEditCompleteAndDelete() async throws {
        let session = FormSession(spec: Spec(json: try Fixtures.json("screens/todos.json")))
        ScreenHosting.mount(session)
        session.store.set("Call mum", at: "/form/newTitle")
        await session.emit("press", from: "add")
        let todos = { session.store.peek(at: "/todos")?.arrayValue ?? [] }
        #expect(todos().count == 4)
        #expect(todos().last?["title"] == "Call mum")
        #expect(session.store.peek(at: "/form/newTitle") == "")
        // Completing t1 moves it from the open section to the done one.
        session.store.set(true, at: "/todos/0/done")
        var mounts = try #require(session.mountResolver())
        let openRows = session.renderPlan.instancesByKey["open-row"] ?? []
        #expect(openRows.filter { mounts.isMounted($0) }.count == 2)
        // Deleting through the list removes the swiped row's item.
        let plan = session.renderPlan
        let row = try #require(openRows.first { plan.instances[$0].item == .key("t2", occurrence: 0) })
        await session.emit("delete", from: "list", origin: session.lifetime(at: plan.path(to: row)))
        #expect(todos().compactMap { $0["id"]?.stringValue }.prefix(2) == ["t1", "t3"])
        ScreenHosting.mount(session)
    }
}
