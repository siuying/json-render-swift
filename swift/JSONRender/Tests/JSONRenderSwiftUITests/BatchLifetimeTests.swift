import Foundation
import Testing
@testable import JSONRenderSwiftUI

/// One ``StateStore/update(_:)`` with several writes that move or replace items.
@Suite("Batched writes and lifetimes")
@MainActor
struct BatchLifetimeTests {
    /// Reordering two keyed groups and replacing a keyed row of the group that is now first, in
    /// one batch: the replaced row's lifetime ends (its field no longer marks anything), and no
    /// lifetime of the batch's arrays is attributed to the wrong row.
    @Test func aBatchThatMovesAndReplacesEndsTheReplacedRow() throws {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["groups"]],
            "groups": ["type": "VStack", "repeat": ["statePath": "/groups", "key": "id"], "children": ["rows"]],
            "rows": ["type": "VStack", "repeat": ["statePath": ["$item": "rows"], "key": "id"], "children": ["title"]],
            "title": ["type": "TextField", "props": [
                "label": "T", "value": ["$bindItem": "title"], "validateOn": "blur",
                "checks": [["type": "required", "message": "Required"]],
            ]],
        ], state: ["groups": [
            ["id": "g1", "rows": [["id": "r1", "title": "one"]]],
            ["id": "g2", "rows": [["id": "r2", "title": "two"]]],
        ]]))
        let fields = Dictionary(uniqueKeysWithValues: session.visibleFields.map { ($0.path, $0) })
        let r2 = try #require(fields["/groups/1/rows/0/title"])
        let r2Token = try #require(r2.lifetime)
        let r2Lifetime = try #require(session.localValues.live(r2Token))
        session.store.update([
            ("/groups", [["id": "g2", "rows": [["id": "r2", "title": "two"]]], ["id": "g1", "rows": [["id": "r1", "title": "one"]]]]),
            ("/groups/0/rows/0", ["id": "r2", "title": ""]),
        ])
        #expect(!r2Lifetime.isLive, "the replaced row's lifetime ended")
        session.fieldDidBlur(r2)
        let replacement = try #require(session.visibleFields.first { $0.path == "/groups/0/rows/0/title" })
        #expect(!session.validation.field(for: replacement).touched, "the old field marks nothing on the replacement")
        #expect(session.validation.field(for: replacement).errors.isEmpty)
    }

    /// A batch with one moving write and edits inside items is attributed as usual: a keyed move
    /// keeps every lifetime.
    @Test func aBatchWithOneMoveKeepsKeyedLifetimes() throws {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["list"]],
            "list": ["type": "VStack", "repeat": ["statePath": "/todos", "key": "id"], "children": ["title"]],
            "title": ["type": "TextField", "props": ["label": "T", "value": ["$bindItem": "title"], "checks": [["type": "required", "message": "R"]]]],
        ], state: ["todos": [["id": "a", "title": "A"], ["id": "b", "title": "B"]]]))
        let lifetimes = session.visibleFields.compactMap { $0.lifetime.flatMap(session.localValues.live) }
        #expect(lifetimes.count == 2)
        session.store.update([
            ("/todos", [["id": "b", "title": "B"], ["id": "a", "title": "A"]]),
            ("/todos/0/title", "edited"),
        ])
        #expect(lifetimes.allSatisfy { $0.isLive })
    }
}
