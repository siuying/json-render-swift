import Foundation

/// The scope inside a `repeat` element: the current item, its index and its absolute
/// state pointer (core `PropResolutionContext.repeatItem/repeatIndex/repeatBasePath`).
/// Enables `$item`, `$index` and `$bindItem` expressions and conditions.
public struct RepeatScope: Sendable, Hashable {
    public var item: JSONValue?
    public var index: Int?
    /// Absolute pointer of the current item, e.g. `/todos/0`.
    public var basePath: String?

    public init(item: JSONValue?, index: Int?, basePath: String?) {
        self.item = item
        self.index = index
        self.basePath = basePath
    }

    /// `resolveBindItemPath`: `""` is the item itself, `"field"` → `basePath/field`.
    func absolutePath(_ itemPath: String) -> String? {
        guard let basePath else { return nil }
        return itemPath.isEmpty ? basePath : basePath + "/" + itemPath
    }

    /// `$item` lookup: `""` is the whole item.
    func itemValue(_ itemPath: String) -> JSONValue? {
        guard let item else { return nil }
        return itemPath.isEmpty ? item : item.value(at: itemPath)
    }
}

/// `repeat: { statePath, key? }` on an element. `statePath` is a pointer or an
/// item-relative `{ "$item": "field" }` for nested repeats.
public struct RepeatConfig: Sendable, Hashable {
    public var statePath: JSONValue
    public var key: String?

    public init(statePath: JSONValue, key: String? = nil) {
        self.statePath = statePath
        self.key = key
    }

    init?(json: JSONValue?) {
        guard let json, let statePath = json["statePath"] else { return nil }
        self.init(statePath: statePath, key: json["key"]?.stringValue)
    }

    /// `resolveRepeatStatePath`: the absolute array pointer, or `nil` for `$item` paths
    /// outside a repeat scope and for an unsupported path (``hasSupportedPath``).
    public func resolvedStatePath(in scope: RepeatScope?) -> String? {
        guard hasSupportedPath else { return nil }
        if case .string(let path) = statePath { return path }
        guard case .string(let itemPath)? = statePath["$item"], let base = scope?.basePath else { return nil }
        return itemPath.isEmpty || itemPath == "/" ? base : Self.join(base, itemPath)
    }

    /// Whether `statePath` writes every token that reads as an array index as a canonical index
    /// (`0`, `12`). A token such as `01`, `1st`, ` 1` or `-1` reads an index from an array but a
    /// member from an object, so which location it names depends on the state: such a repeat is
    /// not supported, and renders and declares nothing.
    var hasSupportedPath: Bool {
        switch statePath {
        case .string(let path): return Self.hasCanonicalIndices(path)
        default: return statePath["$item"]?.stringValue.map(Self.hasCanonicalIndices) ?? true
        }
    }

    static func hasCanonicalIndices(_ pointer: String) -> Bool {
        guard !pointer.isEmpty, pointer != "/" else { return true }
        return JSONPointer.segments(pointer).allSatisfy { token in
            JS.parseInt(token) == nil || (JSONPointer.isNumericToken(token) && (token == "0" || !token.hasPrefix("0")))
        }
    }

    /// The scopes for each item of the array at the resolved state path.
    public func scopes(state: some StateReading, in scope: RepeatScope?) -> [RepeatScope] {
        guard let path = resolvedStatePath(in: scope), let items = state.value(at: path)?.arrayValue else { return [] }
        return items.enumerated().map { index, item in
            RepeatScope(item: item, index: index, basePath: Self.join(path, String(index)))
        }
    }

    /// The key of `item` for item identity: its `key` field converted like JavaScript
    /// `String(value)`, when that field is a string, number or boolean; `nil` otherwise (the
    /// item is identified by its index).
    func identityKey(of item: JSONValue) -> String? {
        guard let key, let value = item[key] else { return nil }
        switch value {
        case .string, .number, .bool: return JS.toString(value)
        default: return nil
        }
    }

    /// Identity of an item: its `key` field when present, else the index.
    public func identity(of scope: RepeatScope) -> String {
        if let key, let value = scope.item?[key], value != .null { return JS.toString(value) }
        return String(scope.index ?? 0)
    }

    /// core `joinStatePath`.
    static func join(_ base: String, _ child: String) -> String {
        let trimmed = child.hasPrefix("/") ? String(child.dropFirst()) : child
        return base.isEmpty || base == "/" ? "/" + trimmed : base + "/" + trimmed
    }
}
