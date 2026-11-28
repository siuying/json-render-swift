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
    /// Whether some element declares `repeat`.
    let hasExplicitRepeats: Bool
    /// Whether some element is a `NavigationStack` (whose path expands like a `repeat` with screen
    /// semantics only, ``FormSession/hasScreenSemantics``; otherwise it is an ordinary type name).
    let hasNavigationStacks: Bool
    /// A 128-bit digest of ``json`` (two independently salted hashes), computed once when the
    /// spec is made, in time linear in the document like decoding it.
    let digest: Digest

    /// Two 64-bit hashes of the document, each accumulated on its own under its own salt: Swift's
    /// `Hasher` (SipHash, seeded randomly per process) over the document's values in order, with
    /// each object's members combined order-independently as a wrapping sum of salted member
    /// hashes. Nothing is shared between the halves (not even a per-object aggregate), so modelling
    /// the salted hashes as independent random functions, two different documents get equal
    /// digests with probability about 2^-128. The seed is per process, so a spec author can't
    /// choose a collision; it is not a cryptographic digest.
    struct Digest: Hashable, Sendable {
        let first: Int
        let second: Int

        init(_ json: JSONValue) {
            first = Self.hash(json, salt: 0x6A73_6F6E)
            second = Self.hash(json, salt: 0x7370_6563)
        }

        private static func hash(_ json: JSONValue, salt: UInt64) -> Int {
            var hasher = Hasher()
            hasher.combine(salt)
            combine(json, into: &hasher, salt: salt)
            return hasher.finalize()
        }

        private static func combine(_ value: JSONValue, into hasher: inout Hasher, salt: UInt64) {
            switch value {
            case .null:
                hasher.combine(0 as UInt8)
            case .bool(let bool):
                hasher.combine(1 as UInt8)
                hasher.combine(bool)
            case .number(let number):
                hasher.combine(2 as UInt8)
                hasher.combine(number)
            case .string(let string):
                hasher.combine(3 as UInt8)
                combine(string, into: &hasher)
            case .array(let items):
                hasher.combine(4 as UInt8)
                hasher.combine(items.count)
                for item in items { combine(item, into: &hasher, salt: salt) }
            case .object(let members):
                hasher.combine(5 as UInt8)
                hasher.combine(members.count)
                var sum: UInt64 = 0
                for (key, member) in members {
                    var entry = Hasher()
                    entry.combine(salt)
                    combine(key, into: &entry)
                    combine(member, into: &entry, salt: salt)
                    sum &+= UInt64(bitPattern: Int64(entry.finalize()))
                }
                hasher.combine(sum)
            }
        }

        /// A string by its UTF-16 code units, as documents compare them.
        private static func combine(_ string: String, into hasher: inout Hasher) {
            hasher.combine(string.utf16.count)
            for unit in string.utf16 { hasher.combine(unit) }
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
        var hasExplicitRepeats = false
        var hasNavigationStacks = false
        for (key, value) in json["elements"]?.objectValue ?? [:] {
            if let element = Element(json: value) {
                elements[key] = element
                hasExplicitRepeats = hasExplicitRepeats || element.repeat != nil
                hasNavigationStacks = hasNavigationStacks || element.type == NavigationElements.stack
            }
        }
        self.elements = elements
        self.hasExplicitRepeats = hasExplicitRepeats
        self.hasNavigationStacks = hasNavigationStacks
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
