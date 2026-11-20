import Foundation
import SwiftUI
import Testing
@testable import JSONRenderSwiftUI

/// Seeded random sequences of everything that can move, duplicate, re-point or remove repeat items
/// (user edits, inserts, removals and reorders by action and by stream, key duplication and
/// de-duplication, repeat source switches, limit changes, confirmations opened, confirmed and
/// cancelled at random points) interleaved with handles used late (bindings, unbound values, fields,
/// events). Every item carries a `uid` only the harness writes, the ground truth of which item it
/// is; every effect carries the `uid` of the item its handle was created for. The invariant: no
/// effect ever lands on an item with another `uid`, and none lands after its item was removed.
///
/// Two shapes: a flat list (`/todos` or `/other`), and groups whose rows render twice, through an
/// item-relative source and, for the first group, an absolute one.
@Suite("Identity: no effect lands on another item", .serialized)
@MainActor
struct IdentityPropertyTests {
    /// SplitMix64.
    struct Random {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func int(_ range: Range<Int>) -> Int { range.lowerBound + Int(next() % UInt64(range.count)) }
        mutating func chance(_ percent: Int) -> Bool { int(0..<100) < percent }
        mutating func pick<T>(_ items: [T]) -> T? { items.isEmpty ? nil : items[int(0..<items.count)] }
    }

    static let keys = ["a", "b", "c", "d"]
    static let limits: [RenderLimits] = [
        .standard, RenderLimits(maxElements: 9), RenderLimits(maxElements: 15), RenderLimits(maxDepth: 1),
        RenderLimits(maxDepth: 3), RenderLimits(maxDepth: 4),
    ]
    static let confirm: JSONValue = ["title": "Sure?", "message": ""]

    /// The row elements: a validated title bound to the item, an unbound draft, and buttons that
    /// remove the item from `rowArray` (when there is a literal one) or write its title.
    static func rowElements(rowArray: String?) -> [String: JSONValue] {
        var elements: [String: JSONValue] = [
            "title": ["type": "TextField", "props": [
                "label": "Title", "value": ["$bindItem": "title"], "validateOn": "blur",
                "checks": [["type": "minLength", "args": ["min": 100], "message": "Too short"]],
            ]],
            "draft": ["type": "TextField", "props": ["label": "Draft"]],
            "mark": ["type": "Button", "props": ["label": "Mark"], "on": ["press": [
                "action": "setState", "params": ["statePath": ["$item": "title"], "value": ["$state": "/tag"]], "confirm": confirm,
            ]]],
        ]
        if let rowArray {
            elements["remove"] = ["type": "Button", "props": ["label": "Remove"], "on": ["press": [
                "action": "removeState", "params": ["statePath": .string(rowArray), "index": ["$index": true]], "confirm": confirm,
            ]]]
        }
        return elements
    }

    static func spec(source: String, nested: Bool, state: JSONValue) -> Spec {
        var elements = rowElements(rowArray: nested ? nil : source)
        let rowChildren: JSONValue = nested ? ["title", "draft", "mark"] : ["title", "draft", "remove", "mark"]
        if nested {
            elements["root"] = ["type": "VStack", "children": ["groups"]]
            elements["groups"] = ["type": "VStack", "repeat": ["statePath": .string(source), "key": "id"], "children": ["rows", "firstRows"]]
            elements["rows"] = ["type": "VStack", "repeat": ["statePath": ["$item": "rows"], "key": "id"], "children": rowChildren]
            elements["firstRows"] = ["type": "VStack", "repeat": ["statePath": .string(source + "/0/rows"), "key": "id"], "children": rowChildren]
        } else {
            elements["root"] = ["type": "VStack", "children": ["list"]]
            elements["list"] = ["type": "VStack", "repeat": ["statePath": .string(source), "key": "id"], "children": rowChildren]
        }
        return screenSpec(elements, state: state)
    }

    /// A handle kept for later, with the uid of the item it was created for.
    enum Handle {
        case binding(Binding<JSONValue?>, uid: Int)
        case local(Binding<JSONValue?>, path: InstancePath, uid: Int)
        case field(FormField, uid: Int)
        case button(ComponentContext, uid: Int)
    }

    @MainActor
    final class Harness {
        let session: FormSession
        let nested: Bool
        var random: Random
        var source = "/todos"
        var seed: JSONValue
        var nextUID = 0
        var tag = 0
        var handles: [Handle] = []
        /// Paths whose unbound value some handle wrote.
        var localPaths: Set<InstancePath> = []
        /// The chain waiting for its confirmation: the uid it acts for.
        var pending: Int?
        var violations: [String] = []
        var log: [String] = []

        init(seed: UInt64, nested: Bool) {
            random = Random(state: seed)
            self.nested = nested
            var state: [String: JSONValue] = ["tag": ""]
            var uid = 0
            for array in ["todos", "other"] {
                var items: [JSONValue] = []
                for _ in 0..<random.int(2..<5) { items.append(Self.item(uid: &uid, random: &random, nested: nested)) }
                state[array] = .array(items)
            }
            nextUID = uid
            self.seed = .object(state)
            session = FormSession(spec: IdentityPropertyTests.spec(source: source, nested: nested, state: self.seed))
        }

        /// A new item (a group with rows when `nested`).
        static func item(uid: inout Int, random: inout Random, nested: Bool) -> JSONValue {
            uid += 1
            var item: [String: JSONValue] = ["uid": .number(Double(uid)), "title": ""]
            if !random.chance(15) { item["id"] = .string(random.pick(IdentityPropertyTests.keys)!) }
            if nested {
                item["rows"] = .array((0..<random.int(0..<4)).map { _ in Self.item(uid: &uid, random: &random, nested: false) })
            }
            return .object(item)
        }

        private func newItem(nested: Bool) -> JSONValue {
            Self.item(uid: &nextUID, random: &random, nested: nested)
        }

        private func uid(at pointer: String?) -> Int? {
            pointer.flatMap { session.store.peek(at: RepeatConfig.join($0, "uid"))?.doubleValue }.map { Int($0) }
        }

        /// The planned instances of `key`, with their paths and current item pointers.
        private func rows(_ key: String) -> [(path: InstancePath, scope: RenderPlan.ItemScope)] {
            let plan = session.renderPlan
            return (plan.instancesByKey[key] ?? []).compactMap { instance in
                plan.instances[instance].scope.map { (plan.path(to: instance), $0) }
            }
        }

        private func context(_ key: String) -> (ComponentContext, Int)? {
            guard let row = random.pick(rows(key)), let uid = uid(at: row.scope.basePath),
                  let element = session.spec?.elements[key] else { return nil }
            let scope = row.scope.repeatScope(in: session.store)
            let context = ComponentContext(
                key: key, element: element, props: Props(Expressions.resolveProps(element.props, state: session.store, scope: scope)),
                session: session, bindings: Expressions.bindings(in: element.props, scope: scope), path: row.path, itemScope: row.scope
            )
            return (context, uid)
        }

        private func nextTag(_ kind: String, _ uid: Int) -> JSONValue {
            tag += 1
            return .string("\(kind)\(uid)-\(tag)")
        }

        private func settle() async {
            for _ in 0..<20 { await Task.yield() }
        }

        private func touchedFields() -> [FormField: Int] {
            var touched: [FormField: Int] = [:]
            for field in session.visibleFields where session.validation.field(for: field).touched {
                touched[field] = uid(at: field.itemScope?.basePath) ?? -1
            }
            return touched
        }

        /// How many times each uid appears in `array` (rows included).
        private func uids(_ array: String) -> [Int: Int] {
            var counts: [Int: Int] = [:]
            Self.visit(session.store.peek(at: array)) { item in
                if let uid = item["uid"]?.doubleValue { counts[Int(uid), default: 0] += 1 }
            }
            return counts
        }

        /// Calls `body` with every item (an object with a `uid`) in `value`.
        private static func visit(_ value: JSONValue?, _ body: (JSONValue) -> Void) {
            switch value {
            case .array(let items)?:
                for item in items { visit(item, body) }
            case .object(let members)?:
                if members["uid"] != nil { body(.object(members)) }
                for member in members.values { visit(member, body) }
            default:
                break
            }
        }

        /// Applies one random change to an array of items (`nested`: of groups).
        private func mutate(_ items: inout [JSONValue], nested: Bool) {
            switch random.int(0..<4) {
            case 0: items.insert(newItem(nested: nested), at: random.int(0..<(items.count + 1)))
            case 1: if !items.isEmpty { items.remove(at: random.int(0..<items.count)) }
            case 2: items.shuffle(using: &random)
            default: if items.count > 1 { items.swapAt(0, items.count - 1) }
            }
        }

        /// A random array of items in `array` of the live state, as a pointer: the groups or the
        /// rows of one group when nested.
        private func randomArray(in array: String) -> (pointer: String, ofGroups: Bool) {
            guard nested, random.chance(60), let groups = session.store.peek(at: array)?.arrayValue, !groups.isEmpty else {
                return (array, nested)
            }
            return ("\(array)/\(random.int(0..<groups.count))/rows", false)
        }

        // MARK: Steps

        func step() async {
            let before = (todos: uids("/todos"), other: uids("/other"))
            var chainUID: Int?
            switch random.int(0..<21) {
            case 0, 1:
                guard let (context, uid) = context("title") else { break }
                let binding = context.binding("value", emitsChange: false)
                binding.wrappedValue = nextTag("w", uid)
                handles.append(.binding(binding, uid: uid))
                log.append("edit \(uid) at \(context.path)")
            case 2:
                guard let (context, uid) = context("draft") else { break }
                let binding = context.binding("value", emitsChange: false)
                binding.wrappedValue = nextTag("l", uid)
                localPaths.insert(context.path)
                handles.append(.local(binding, path: context.path, uid: uid))
                log.append("draft \(uid) at \(context.path)")
            case 3:
                guard let field = random.pick(session.visibleFields), let uid = uid(at: field.itemScope?.basePath) else { break }
                await blur(field, uid: uid)
                handles.append(.field(field, uid: uid))
                log.append("blur \(uid)")
            case 4, 5:
                let key = nested || random.chance(50) ? "mark" : "remove"
                guard let (context, uid) = context(key) else { break }
                handles.append(.button(context, uid: uid))
                await press(context, uid: uid)
                log.append("press \(key) \(uid) at \(context.path)")
            case 6, 7, 8:
                guard let handle = random.pick(handles) else { break }
                switch handle {
                case .binding(let binding, let uid):
                    binding.wrappedValue = nextTag("w", uid)
                    log.append("late edit \(uid)")
                case .local(let binding, let path, let uid):
                    binding.wrappedValue = nextTag("l", uid)
                    localPaths.insert(path)
                    log.append("late draft \(uid) at \(path)")
                case .field(let field, let uid):
                    await blur(field, uid: uid)
                    log.append("late blur \(uid)")
                case .button(let context, let uid):
                    await press(context, uid: uid)
                    log.append("late press \(context.key) \(uid) at \(context.path)")
                }
            case 9, 10:
                guard let uid = pending else { break }
                let confirmed = random.chance(70)
                chainUID = confirmed ? uid : nil
                pending = nil
                session.resolveConfirmation(confirmed)
                log.append("confirm \(confirmed) \(uid)")
            case 11, 12:
                let target = randomArray(in: source)
                var items = session.store.peek(at: target.pointer)?.arrayValue ?? []
                mutate(&items, nested: target.ofGroups)
                session.store.set(.array(items), at: target.pointer)
                log.append("state \(target.pointer)")
            case 13:
                let target = randomArray(in: source)
                let count = session.store.peek(at: target.pointer)?.arrayValue?.count ?? 0
                guard count > 0 else { break }
                let index = random.int(0..<count)
                let key: JSONValue? = random.chance(20) ? nil : .string(random.pick(IdentityPropertyTests.keys)!)
                session.store.set(key, at: "\(target.pointer)/\(index)/id")
                log.append("key \(target.pointer)/\(index) → \(key?.stringValue ?? "none")")
            case 14:
                let target = randomArray(in: source)
                guard session.store.peek(at: target.pointer)?.arrayValue != nil else { break }
                await session.perform("pushState", params: ["statePath": .string(target.pointer), "value": newItem(nested: target.ofGroups)])
                log.append("push \(target.pointer)")
            case 15, 16, 17:
                stream()
            case 19:
                batch()
            case 18:
                source = source == "/todos" ? "/other" : "/todos"
                session.spec = IdentityPropertyTests.spec(source: source, nested: nested, state: seed)
                log.append("source \(source)")
            default:
                session.renderLimits = random.pick(IdentityPropertyTests.limits)!
                log.append("limits \(session.renderLimits)")
            }
            await settle()
            if !log.isEmpty { log[log.count - 1] += "   ⇒ \(summary("/todos")) \(summary("/other"))" }
            check(before: before, chainUID: chainUID)
        }

        /// Two or three writes in one ``StateStore/update(_:)``, each made against the state the
        /// writes before it leave: an array changed, an item's slot replaced (a new item, sometimes
        /// with the key the old one had), or a key changed.
        private func batch() {
            var state = session.store.peek(at: "") ?? [:]
            var writes: [(pointer: String, value: JSONValue?)] = []
            for _ in 0..<random.int(2..<4) {
                var target = source
                var ofGroups = nested
                if nested, random.chance(60), let groups = state.value(at: source)?.arrayValue, !groups.isEmpty {
                    target = "\(source)/\(random.int(0..<groups.count))/rows"
                    ofGroups = false
                }
                var items = state.value(at: target)?.arrayValue ?? []
                switch random.int(0..<3) {
                case 0:
                    mutate(&items, nested: ofGroups)
                    writes.append((target, .array(items)))
                case 1:
                    guard !items.isEmpty else { continue }
                    let index = random.int(0..<items.count)
                    var item = newItem(nested: ofGroups)
                    if random.chance(50), let key = items[index]["id"] { item = item.setting(key, at: "/id") }
                    writes.append(("\(target)/\(index)", item))
                default:
                    guard !items.isEmpty else { continue }
                    writes.append(("\(target)/\(random.int(0..<items.count))/id", .string(random.pick(IdentityPropertyTests.keys)!)))
                }
                state = state.setting(writes.last!.value, at: writes.last!.pointer)
            }
            session.store.update(writes)
            log.append("batch \(writes.map(\.pointer))")
        }

        /// A streamed state that changes the seeded arrays one way (so it never hands a key to
        /// another item in the same update).
        private func stream() {
            let array = random.chance(50) ? "/todos" : "/other"
            var pointer = array
            var ofGroups = nested
            if nested, random.chance(60), let groups = seed.value(at: array)?.arrayValue, !groups.isEmpty {
                pointer = "\(array)/\(random.int(0..<groups.count))/rows"
                ofGroups = false
            }
            var items = seed.value(at: pointer)?.arrayValue ?? []
            switch random.int(0..<5) {
            case 0, 1, 2:
                mutate(&items, nested: ofGroups)
            case 3:
                if !items.isEmpty {
                    let index = random.int(0..<items.count)
                    items[index] = items[index].setting(.string(random.pick(IdentityPropertyTests.keys)!), at: "/id")
                }
            default:
                if !items.isEmpty {
                    let index = random.int(0..<items.count)
                    items[index] = items[index].setting(.string("s\(tag)"), at: "/title")
                }
            }
            seed = seed.setting(.array(items), at: pointer)
            session.spec = IdentityPropertyTests.spec(source: source, nested: nested, state: seed)
            log.append("stream \(pointer)")
        }

        private func summary(_ array: String) -> String {
            func describe(_ item: JSONValue) -> String {
                let own = "\(item["uid"]?.doubleValue.map { Int($0) } ?? -1):\(item["id"]?.stringValue ?? "_")"
                guard let rows = item["rows"]?.arrayValue else { return own }
                return own + "{" + rows.map(describe).joined(separator: " ") + "}"
            }
            return "\(array)[\((session.store.peek(at: array)?.arrayValue ?? []).map(describe).joined(separator: " "))]"
        }

        private func press(_ context: ComponentContext, uid: Int) async {
            // One chain waits at a time, so the confirmation that opens is this press's.
            if session.confirmation != nil {
                session.resolveConfirmation(false)
                await settle()
            }
            session.store.set(nextTag("a", uid), at: "/tag")
            context.emit("press")
            pending = nil
            for _ in 0..<20 {
                await Task.yield()
                if session.confirmation != nil { break }
            }
            if session.confirmation != nil { pending = uid }
        }

        private func blur(_ field: FormField, uid: Int) async {
            let before = touchedFields()
            session.fieldDidBlur(field)
            for (touched, owner) in touchedFields() where before[touched] == nil && owner != uid {
                violations.append("a blur for \(uid) marked \(owner)'s field \(touched.instance?.description ?? touched.path)")
            }
        }

        // MARK: Invariant

        private func check(before: (todos: [Int: Int], other: [Int: Int]), chainUID: Int?) {
            for array in ["/todos", "/other"] {
                Self.visit(session.store.peek(at: array)) { item in
                    guard let title = item["title"]?.stringValue, let kind = title.first, "wa".contains(kind),
                          let owner = Int(title.dropFirst().prefix { $0 != "-" }) else { return }
                    let uid = item["uid"]?.doubleValue.map { Int($0) }
                    if uid != owner { violations.append("\(title) landed on item \(uid.map(String.init) ?? "?") in \(array)") }
                }
            }
            // A confirmed chain removes nothing but its own item.
            if let chainUID {
                for (array, counts) in [("/todos", before.todos), ("/other", before.other)] {
                    let after = uids(array)
                    for (uid, count) in counts where (after[uid] ?? 0) < count && uid != chainUID {
                        violations.append("the chain for \(chainUID) removed item \(uid) from \(array)")
                    }
                }
            }
            // Unbound values stay with the item they were typed for.
            let plan = session.renderPlan
            for path in localPaths {
                guard let value = session.localValues.value("value", at: path)?.stringValue,
                      let owner = Int(value.dropFirst().prefix { $0 != "-" }) else { continue }
                let current = plan.instance(at: path).flatMap { plan.instances[$0].scope?.basePath }.flatMap { uid(at: $0) }
                if current != owner {
                    violations.append("\(value) is the unbound value of \(path) now rendering item \(current.map(String.init) ?? "?")")
                }
            }
        }
    }

    private func run(seed: Int, nested: Bool, steps: Int) async {
        let harness = Harness(seed: UInt64(seed) &* 0x2545_F491_4F6C_DD1D &+ (nested ? 11 : 7), nested: nested)
        for _ in 0..<steps {
            await harness.step()
            if !harness.violations.isEmpty { break }
        }
        if harness.pending != nil { harness.session.resolveConfirmation(false) }
        #expect(harness.violations.isEmpty, "seed \(seed): \(harness.violations)\n\(harness.log.suffix(40).joined(separator: "\n"))")
    }

    @Test(arguments: 0..<24)
    func noEffectLandsOnAnotherItemOfAList(_ seed: Int) async {
        await run(seed: seed, nested: false, steps: 150)
    }

    @Test(arguments: 0..<24)
    func noEffectLandsOnAnotherItemOfNestedGroups(_ seed: Int) async {
        await run(seed: seed, nested: true, steps: 150)
    }
}

extension IdentityPropertyTests.Random: RandomNumberGenerator {}
