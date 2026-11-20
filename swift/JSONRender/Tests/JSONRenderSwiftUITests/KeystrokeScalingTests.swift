import Foundation
import Testing
@testable import JSONRenderSwiftUI

/// A keystroke's cost: one write to one row's field touches the observed pointers, arrays and
/// repeat sources it can affect, not every row. Validation is the exception: every visible field
/// that shows a result is re-run on every change (cost follows the validated fields).
@Suite("Keystroke scaling", .serialized)
@MainActor
struct KeystrokeScalingTests {
    private typealias Item = RepeatSpecs

    /// `count` validated rows, in one list or in groups of ten, whose titles views observe, with a
    /// lifetime each.
    private func session(_ count: Int, grouped: Bool) -> FormSession {
        let spec: Spec
        if grouped {
            let groups = (0..<(count / 10)).map { group -> JSONValue in
                ["id": .string("g\(group)"), "rows": .array((0..<10).map { Item.item("r\(group)-\($0)", "T") })]
            }
            spec = screenSpec([
                "root": ["type": "VStack", "children": ["groups"]],
                "groups": ["type": "VStack", "repeat": ["statePath": "/groups", "key": "id"], "children": ["rows"]],
                "rows": ["type": "VStack", "repeat": ["statePath": ["$item": "rows"], "key": "id"], "children": ["title"]],
                "title": Item.titleField,
            ], state: ["groups": .array(groups)])
        } else {
            spec = Item.todos((0..<count).map { Item.item("i\($0)", "T\($0)") })
        }
        let session = FormSession(spec: spec)
        #expect(session.validateAll())
        for field in session.visibleFields { _ = session.store.value(at: field.path) }
        return session
    }

    private func pointer(_ index: Int, grouped: Bool) -> String {
        grouped ? "/groups/\(index)/rows/3/title" : "/todos/\(index)/title"
    }

    #if DEBUG
    /// Everything the write path counts apart from validation, summed.
    private func work(_ session: FormSession) -> Int {
        session.store.slotsRefreshed + session.localValues.arraysConsidered + session.localValues.lifetimeChecks
            + session.repeatSourcesConsidered + session.watcherDispatchSteps + session.watcherMountChecks
    }

    /// Twenty keystrokes in different rows cost the same with 4,000 rows as with 1,000, in a flat
    /// list and in 400 groups: no re-plan, and the same number of observed pointers, arrays and
    /// repeat sources looked at.
    @Test(arguments: [false, true])
    func keystrokesDoNotGrowWithUnrelatedRows(_ grouped: Bool) {
        func cost(_ count: Int) -> Int {
            let session = session(count, grouped: grouped)
            session.store.set("warm", at: pointer(0, grouped: grouped))
            let builds = session.planBuilds
            let start = work(session)
            for index in 1...20 { session.store.set(.string("typed \(index)"), at: pointer(index, grouped: grouped)) }
            #expect(session.planBuilds == builds, "typing never re-plans")
            return work(session) - start
        }
        let small = cost(1_000), large = cost(4_000)
        #expect(large == small, "\(grouped ? "groups" : "list"): \(small) → \(large)")
        #expect(small <= 20 * 12, "\(small)")
    }
    #endif

    @Test func timing() {
        for count in [1_000, 4_000] {
            let session = session(count, grouped: false)
            var start = ContinuousClock.now
            for index in 0..<20 { session.store.set(.string("typed \(index)"), at: "/todos/\(index)/title") }
            let cold = ContinuousClock.now - start
            start = ContinuousClock.now
            for index in 0..<20 { session.store.set(.string("again \(index)"), at: "/todos/\(index)/title") }
            print("KEYSTROKES \(count): 20 writes \(cold) (first after planning), \(ContinuousClock.now - start) (steady)")
        }
    }

    // MARK: What a keystroke must still re-validate

    /// A field whose checks read another pointer re-validates when that pointer changes, inside a
    /// repeat (`$item`) and outside (`$state`).
    @Test func crossFieldChecksStillFollowThePointersTheyRead() {
        let confirm: JSONValue = ["type": "TextField", "props": [
            "label": "Confirm", "value": ["$bindState": "/confirm"],
            "checks": [["type": "matches", "args": ["other": ["$state": "/password"]], "message": "Must match"]],
        ]]
        let max: JSONValue = ["type": "TextField", "props": [
            "label": "Qty", "value": ["$bindItem": "qty"],
            "checks": [["type": "max", "args": ["max": ["$item": "stock"]], "message": "Too many"]],
        ]]
        let session = FormSession(spec: Item.todos([["id": "a", "qty": 3, "stock": 5]], rowChildren: ["qty": max],
                                                   extraState: ["password": "x", "confirm": "x"])
            .json.setting(["type": "VStack", "children": ["list", "confirm"]], at: "/elements/root")
            .setting(confirm, at: "/elements/confirm").spec)
        #expect(session.validateAll())
        session.store.set("y", at: "/password")
        #expect(session.validation.field("/confirm").errors == ["Must match"])
        session.store.set(2, at: "/todos/0/stock")
        let qty = session.visibleFields.first { $0.key == "qty" }!
        #expect(session.validation.field(for: qty).errors == ["Too many"])
    }

    /// A validated field whose inputs change while it is hidden shows the current result once it
    /// shows again.
    @Test func aHiddenFieldIsRevalidatedWhenItShowsAgain() {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["name"]],
            "name": ["type": "TextField", "visible": ["$state": "/show"], "props": [
                "label": "Name", "value": ["$bindState": "/name"], "checks": [["type": "required", "message": "Required"]],
            ]],
        ], state: ["show": true, "name": ""]))
        #expect(!session.validateAll())
        session.store.set(false, at: "/show")
        session.store.set("Ada", at: "/name")
        #expect(session.validation.field("/name").errors == ["Required"], "hidden: not re-validated")
        session.store.set(true, at: "/show")
        #expect(session.validation.field("/name").errors.isEmpty)
    }
}

private extension JSONValue {
    var spec: Spec { Spec(json: self) }
}
