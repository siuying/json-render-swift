import Foundation

/// A json-render spec: a flat element map plus optional initial state.
///
/// `Spec` is a tolerant, parsed view over the raw JSON document so that partially
/// streamed specs (missing root, half-filled elements, dangling children) decode
/// without failing. The raw document is preserved in ``json`` for round-tripping
/// (fields the SDK does not model, such as `repeat` or `slots`, survive).
public struct Spec: Sendable, Hashable {
    /// The raw spec document.
    public let json: JSONValue
    /// Root element key; `nil` until the stream has provided one.
    public let root: String?
    /// Elements by key. Entries that are not objects are skipped.
    public let elements: [String: Element]
    /// Initial state (`spec.state`), if present.
    public let state: JSONValue?
    /// Whether some element declares `repeat` or is a `NavigationStack` (whose path expands like
    /// one).
    let hasRepeats: Bool
    /// A 128-bit digest of ``json`` (two independently salted hashes), computed once when the
    /// spec is made, in time linear in the document like decoding it.
    let digest: Digest

    /// Two salted `Hasher` values: specs with equal digests have equal documents except with
    /// negligible probability (the hasher is seeded per process, so collisions can't be chosen).
    struct Digest: Hashable, Sendable {
        let first: Int
        let second: Int

        init(_ json: JSONValue) {
            var first = Hasher(), second = Hasher()
            first.combine(0x6A73_6F6E)
            second.combine(0x7370_6563)
            first.combine(json)
            second.combine(json)
            self.first = first.finalize()
            self.second = second.finalize()
        }
    }

    /// Shared by copies of this value and by nothing else, so "is this the same spec" is one
    /// pointer comparison (see ``isIdentical(to:)``).
    private final class Identity: Sendable {}
    private let identity = Identity()

    public init(json: JSONValue) {
        self.json = json
        root = json["root"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        var elements: [String: Element] = [:]
        var hasRepeats = false
        for (key, value) in json["elements"]?.objectValue ?? [:] {
            if let element = Element(json: value) {
                elements[key] = element
                hasRepeats = hasRepeats || element.repeat != nil || element.type == NavigationElements.stack
            }
        }
        self.elements = elements
        self.hasRepeats = hasRepeats
        if let state = json["state"], state.objectValue != nil {
            self.state = state
        } else {
            self.state = nil
        }
        digest = Digest(json)
    }

    public init(jsonString: String) throws {
        self.init(json: try JSONValue(jsonString: jsonString))
    }

    public init(jsonData: Data) throws {
        self.init(json: try JSONValue(jsonData: jsonData))
    }

    /// An empty spec (useful as the starting point of a stream).
    public static let empty = Spec(json: .object([:]))

    /// The root element, when both the key and the element are present.
    public var rootElement: Element? {
        root.flatMap { elements[$0] }
    }

    /// Whether `other` is a copy of this value (made by assignment, not decoded or built again).
    /// Constant time; specs that are only equal are not identical.
    public func isIdentical(to other: Spec) -> Bool {
        identity === other.identity
    }

    /// Whether `other` has the same document, by ``digest``: constant time, never comparing the
    /// documents themselves.
    func hasSameContent(as other: Spec) -> Bool {
        isIdentical(to: other) || digest == other.digest
    }

    /// Specs are equal when their documents are; everything else is derived from ``json``.
    public static func == (lhs: Spec, rhs: Spec) -> Bool {
        lhs.isIdentical(to: rhs) || (lhs.digest == rhs.digest && lhs.json == rhs.json)
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(json)
    }
}

extension Spec: Codable {
    public init(from decoder: Decoder) throws {
        self.init(json: try JSONValue(from: decoder))
    }

    public func encode(to encoder: Encoder) throws {
        try json.encode(to: encoder)
    }
}
