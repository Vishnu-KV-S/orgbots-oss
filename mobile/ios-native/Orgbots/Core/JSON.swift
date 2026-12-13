import Foundation

/// A JSON value, as the server sends it. Models read it leniently, field by field —
/// the same way the Flutter app's `fromJson` factories do — so a field the server
/// leaves out or changes type never takes a screen down.
enum JSON: Hashable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSON])
    case object([String: JSON])

    init(any value: Any?) {
        switch value {
        case nil, is NSNull: self = .null
        case let v as JSON: self = v
        case let v as NSNumber:
            // NSNumber hides Bools: CFBoolean is the one to check for.
            if CFGetTypeID(v) == CFBooleanGetTypeID() { self = .bool(v.boolValue) } else { self = .number(v.doubleValue) }
        case let v as Bool: self = .bool(v)
        case let v as Int: self = .number(Double(v))
        case let v as Double: self = .number(v)
        case let v as String: self = .string(v)
        case let v as [Any?]: self = .array(v.map { JSON(any: $0) })
        case let v as [String: Any?]: self = .object(v.mapValues { JSON(any: $0) })
        case let v as [String: Any]: self = .object(v.mapValues { JSON(any: $0) })
        case let v as [Any]: self = .array(v.map { JSON(any: $0) })
        case let v as Date: self = .string(ISO8601DateFormatter.full.string(from: v))
        default: self = .null
        }
    }

    static func parse(_ data: Data) throws -> JSON {
        JSON(any: try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]))
    }

    /// Plain Foundation values, for `JSONSerialization`.
    var any: Any {
        switch self {
        case .null: NSNull()
        case .bool(let b): b
        case .number(let n): n == n.rounded() && abs(n) < 1e15 ? Int(n) as Any : n as Any
        case .string(let s): s
        case .array(let a): a.map(\.any)
        case .object(let o): o.mapValues(\.any)
        }
    }

    func encoded() -> Data { (try? JSONSerialization.data(withJSONObject: any, options: [.fragmentsAllowed, .sortedKeys])) ?? Data() }

    subscript(key: String) -> JSON {
        if case .object(let o) = self { return o[key] ?? .null }
        return .null
    }

    subscript(index: Int) -> JSON {
        if case .array(let a) = self, a.indices.contains(index) { return a[index] }
        return .null
    }

    var string: String { if case .string(let s) = self { return s }; return "" }
    var stringOrNil: String? { if case .string(let s) = self { return s }; return nil }
    var bool: Bool { if case .bool(let b) = self { return b }; return false }
    var boolOrNil: Bool? { if case .bool(let b) = self { return b }; return nil }
    var int: Int { if case .number(let n) = self { return Int(n) }; return 0 }
    var intOrNil: Int? { if case .number(let n) = self { return Int(n) }; return nil }
    var double: Double { if case .number(let n) = self { return n }; return 0 }
    var doubleOrNil: Double? { if case .number(let n) = self { return n }; return nil }
    var array: [JSON] { if case .array(let a) = self { return a }; return [] }
    var object: [String: JSON] { if case .object(let o) = self { return o }; return [:] }
    var isNull: Bool { if case .null = self { return true }; return false }
    var isObject: Bool { if case .object = self { return true }; return false }
    var strings: [String] { array.compactMap(\.stringOrNil) }
    var date: Date? { stringOrNil.flatMap(parseDate) }

    /// What a cell or a value shows as text.
    var display: String {
        switch self {
        case .null: ""
        case .bool(let b): b ? "true" : "false"
        case .number(let n): n == n.rounded() && abs(n) < 1e15 ? String(Int(n)) : String(n)
        case .string(let s): s
        case .array, .object: String(data: encoded(), encoding: .utf8) ?? ""
        }
    }
}

extension JSON: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByFloatLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral, ExpressibleByNilLiteral
{
    init(stringLiteral value: String) { self = .string(value) }
    init(booleanLiteral value: Bool) { self = .bool(value) }
    init(integerLiteral value: Int) { self = .number(Double(value)) }
    init(floatLiteral value: Double) { self = .number(value) }
    init(arrayLiteral elements: JSON...) { self = .array(elements) }
    init(dictionaryLiteral elements: (String, JSON)...) { self = .object(Dictionary(elements, uniquingKeysWith: { $1 })) }
    init(nilLiteral: ()) { self = .null }
}

extension JSON {
    init(_ s: String?) { self = s.map { .string($0) } ?? .null }
    init(_ b: Bool) { self = .bool(b) }
    init(_ i: Int?) { self = i.map { .number(Double($0)) } ?? .null }
    init(_ d: Double?) { self = d.map { .number($0) } ?? .null }
    init(_ a: [String]) { self = .array(a.map { .string($0) }) }
    init(_ d: Date?) { self = d.map { .string(ISO8601DateFormatter.full.string(from: $0)) } ?? .null }
}

typealias Json = [String: JSON]

extension ISO8601DateFormatter {
    nonisolated(unsafe) static let full: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    nonisolated(unsafe) static let plain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
}

/// The server writes ISO 8601 with or without fractions, and sometimes without a zone
/// (then it is UTC).
nonisolated func parseDate(_ s: String) -> Date? {
    if s.isEmpty { return nil }
    if let d = ISO8601DateFormatter.full.date(from: s) ?? ISO8601DateFormatter.plain.date(from: s) { return d }
    // No zone: read as UTC.
    let zoned = s + "Z"
    if let d = ISO8601DateFormatter.full.date(from: zoned) ?? ISO8601DateFormatter.plain.date(from: zoned) { return d }
    // Microseconds, which ISO8601DateFormatter refuses: trim to milliseconds.
    if let dot = s.firstIndex(of: ".") {
        var tail = s[s.index(after: dot)...]
        let digits = tail.prefix { $0.isNumber }
        tail = tail.dropFirst(digits.count)
        let fixed = s[..<dot] + "." + digits.prefix(3) + (tail.isEmpty ? "Z" : tail)
        return ISO8601DateFormatter.full.date(from: String(fixed))
    }
    return nil
}
