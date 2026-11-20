/// Values filed under JSON Pointers, to find the ones a write can affect: those filed at, above or
/// below the written location, and no others.
///
/// Tokens are compared the way they can name the same value whatever the state holds: a token
/// `getByPath` would read as an array index (``JS/parseInt(_:)``: `01`, `1`, `1foo`, ` 1`) is filed
/// as that index, and `-` (an append) on either side matches every token. So a lookup may return
/// a value the write cannot affect (two object members `1a` and `1b`), never miss one it can: a
/// write at `W` changes what is read at `P` only if, token by token along the shorter of the two,
/// they reach the same member or index.
///
/// A lookup costs the depth of the written pointer plus the values below it.
struct PointerIndex<Value: Hashable> {
    private struct Node {
        var values: Set<Value> = []
        var children: [String: Int] = [:]
    }

    private var nodes = [Node()]

    /// Files `value` under `pointer`.
    mutating func insert(_ value: Value, at pointer: String) {
        var node = 0
        for token in Self.tokens(pointer) {
            if let child = nodes[node].children[token] {
                node = child
            } else {
                nodes.append(Node())
                nodes[node].children[token] = nodes.count - 1
                node = nodes.count - 1
            }
        }
        nodes[node].values.insert(value)
    }

    /// The values a write at any of `pointers` can affect.
    func related(to pointers: [String]) -> Set<Value> {
        var result: Set<Value> = []
        for pointer in pointers { visit(0, Self.tokens(pointer)[...]) { result.insert($0) } }
        return result
    }

    private func visit(_ node: Int, _ tokens: ArraySlice<String>, _ body: (Value) -> Void) {
        nodes[node].values.forEach(body)
        guard let token = tokens.first else {
            for child in nodes[node].children.values { visitAll(child, body) }
            return
        }
        let rest = tokens.dropFirst()
        if token == "-" {
            for child in nodes[node].children.values { visit(child, rest, body) }
            return
        }
        if let child = nodes[node].children[token] { visit(child, rest, body) }
        if let any = nodes[node].children["-"] { visit(any, rest, body) }
    }

    private func visitAll(_ node: Int, _ body: (Value) -> Void) {
        var pending = [node]
        while let next = pending.popLast() {
            nodes[next].values.forEach(body)
            pending.append(contentsOf: nodes[next].children.values)
        }
    }

    /// The pointer's tokens as filed: indices `getByPath` would read as such become `#n`.
    static func tokens(_ pointer: String) -> [String] {
        guard !pointer.isEmpty, pointer != "/" else { return [] }
        return JSONPointer.segments(pointer).map { token in
            token == "-" ? token : JS.parseInt(token).map { "#\($0)" } ?? token
        }
    }
}
