#if !arch(wasm32)
import Foundation

/// The API uses both numeric strings and JSON numbers, sometimes in the same
/// page. Keep that flexibility at the network boundary and publish typed models.
enum JSON: Sendable, Codable, Equatable, ExpressibleByDictionaryLiteral, ExpressibleByStringLiteral,
           ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral, ExpressibleByArrayLiteral {
    case object([String: JSON]), array([JSON]), string(String), int(Int64), double(Double), bool(Bool), null

    init(dictionaryLiteral elements: (String, JSON)...) { self = .object(Dictionary(uniqueKeysWithValues: elements)) }
    init(arrayLiteral elements: JSON...) { self = .array(elements) }
    init(stringLiteral value: String) { self = .string(value) }
    init(integerLiteral value: Int64) { self = .int(value) }
    init(booleanLiteral value: Bool) { self = .bool(value) }
    init(_ string: String) { self = .string(string) }
    init(_ strings: [String]) { self = .array(strings.map { .string($0) }) }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Int64.self) { self = .int(n) }
        else if let n = try? c.decode(Double.self) { self = .double(n) }
        else if let a = try? c.decode([JSON].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSON].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .object(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .int(let v): try c.encode(v)
        case .double(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }

    init(data: Data) throws { self = try JSONDecoder().decode(Self.self, from: data) }
    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
    var serialized: String { String(decoding: (try? encoded()) ?? Data(), as: UTF8.self) }
    var members: [String: JSON] { if case .object(let m) = self { return m }; return [:] }
    var list: [JSON] { if case .array(let v) = self { return v }; return [] }
    func requireList() throws -> [JSON] {
        guard case .array(let v) = self else { throw PikError.malformed }
        return v
    }
    subscript(_ key: String) -> JSON {
        get { members[key] ?? .null }
        set { var m = members; m[key] = newValue; self = .object(m) }
    }
    var text: String {
        switch self {
        case .string(let v): v
        case .int(let v): String(v)
        case .double(let v): String(v)
        default: ""
        }
    }
    func required() throws -> String {
        guard let value = text.nonempty else { throw PikError.malformed }
        return value
    }
    var flag: Bool? { if case .bool(let v) = self { return v }; return nil }
    var integer: Int? { Int(text) }
    var size: Int64? { Int64(text).flatMap { $0 >= 0 ? $0 : nil } }
    var number: Double? { Double(text).flatMap { $0.isFinite ? $0 : nil } }
    var url: URL? { text.asHTTPS }
    var date: Date? { Date.cloud(text) }
}
#endif
