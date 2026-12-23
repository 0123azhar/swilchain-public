// Dynamic JSON value with a canonical serializer (sorted keys, ASCII-only, Python-compatible number text) so that
// digests and the audit hash chain written by the earlier Python engine still verify.
import Foundation

/// A JSON value with literal support and deterministic, sorted-key serialization.
public enum JSON: Equatable, Sendable {
    /// An explicit null value.
    case null
    /// A Boolean value.
    case bool(Bool)
    /// An integer preserved without floating-point conversion.
    case int(Int)
    /// A floating-point number.
    case double(Double)
    /// A Unicode string.
    case string(String)
    /// An ordered sequence of JSON values.
    case array([JSON])
    /// An object with string keys.
    case object([String: JSON])

    /// The string value, if this is a string.
    public var str: String? { if case .string(let v) = self { return v }; return nil }
    /// The string value, defaulting to an empty string.
    public var s: String { str ?? "" }
    /// An integer, an exactly integral supported double, or a Boolean converted to zero or one.
    public var optInt: Int? {
        switch self {
        case .int(let v): return v
        case .double(let v): return v == v.rounded() && abs(v) < 9e18 ? Int(v) : nil
        case .bool(let v): return v ? 1 : 0
        default: return nil
        }
    }
    /// The integral value, defaulting to zero.
    public var int: Int { optInt ?? 0 }
    /// A number converted to double, or nil for other types.
    public var optDbl: Double? {
        switch self {
        case .int(let v): return Double(v)
        case .double(let v): return v
        default: return nil
        }
    }
    /// The numeric value, defaulting to zero.
    public var dbl: Double { optDbl ?? 0 }
    /// Array elements, defaulting to an empty array.
    public var arr: [JSON] { if case .array(let v) = self { return v }; return [] }
    /// Object members, defaulting to an empty dictionary.
    public var obj: [String: JSON] { if case .object(let v) = self { return v }; return [:] }
    /// String elements of an array, in their original order.
    public var strings: [String] { arr.compactMap { $0.str } }
    /// Whether the value is JSON null.
    public var isNull: Bool { if case .null = self { return true }; return false }
    /// Python-style truthiness.
    public var truthy: Bool {
        switch self {
        case .null: return false
        case .bool(let v): return v
        case .int(let v): return v != 0
        case .double(let v): return v != 0
        case .string(let v): return !v.isEmpty
        case .array(let v): return !v.isEmpty
        case .object(let v): return !v.isEmpty
        }
    }

    /// Reads a member with a null fallback, or sets a member in an object.
    public subscript(key: String) -> JSON {
        get { if case .object(let o) = self { return o[key] ?? .null }; return .null }
        set { var o = obj; o[key] = newValue; self = .object(o) }
    }
    /// Reads an array element with a null fallback for an invalid index.
    public subscript(i: Int) -> JSON { let a = arr; return a.indices.contains(i) ? a[i] : .null }

    /// Dotted lookup: `j.at("a.b.c")`.
    public func at(_ path: String) -> JSON {
        var cur = self
        for k in path.split(separator: ".") { cur = cur[String(k)] }
        return cur
    }

    /// Appends an array element, starting an array if needed.
    public mutating func append(_ v: JSON) { self = .array(arr + [v]) }

    // ---------------------------------------------------------------- serialize
    /// Serializes with sorted keys and optional indentation in spaces per level.
    public func dump(indent: Int? = nil) -> String {
        var out = ""
        write(&out, indent, 0)
        return out
    }

    /// The same JSON for a person, a model or a guardrail to read: letters outside ASCII are themselves, not `\u` escapes.
    @_spi(Internal) public func readable(indent: Int? = nil) -> String {
        var out = ""
        write(&out, indent, 0, readable: true)
        return out
    }

    private func write(_ out: inout String, _ indent: Int?, _ level: Int, readable: Bool = false) {
        func nl(_ l: Int) { if let i = indent { out += "\n" + String(repeating: " ", count: i * l) } }
        switch self {
        case .null: out += "null"
        case .bool(let b): out += b ? "true" : "false"
        case .int(let i): out += String(i)
        case .double(let d): out += d.isNaN ? "NaN" : d.isInfinite ? (d < 0 ? "-Infinity" : "Infinity") : "\(d)"
        case .string(let s): JSON.quote(s, &out, readable: readable)
        case .array(let a):
            if a.isEmpty { out += "[]"; return }
            out += "["
            for (n, v) in a.enumerated() {
                if n > 0 { out += "," }
                nl(level + 1)
                v.write(&out, indent, level + 1, readable: readable)
            }
            nl(level)
            out += "]"
        case .object(let o):
            if o.isEmpty { out += "{}"; return }
            out += "{"
            let keys = o.keys.sorted { $0.unicodeScalars.lexicographicallyPrecedes($1.unicodeScalars) }
            for (n, k) in keys.enumerated() {
                if n > 0 { out += "," }
                nl(level + 1)
                JSON.quote(k, &out, readable: readable)
                out += indent == nil ? ":" : ": "
                o[k]!.write(&out, indent, level + 1, readable: readable)
            }
            nl(level)
            out += "}"
        }
    }

    static func quote(_ s: String, _ out: inout String, readable: Bool = false) {
        out += "\""
        for u in s.unicodeScalars {
            switch u.value {
            case 0x22: out += "\\\""
            case 0x5c: out += "\\\\"
            case 0x0a: out += "\\n"
            case 0x0d: out += "\\r"
            case 0x09: out += "\\t"
            case 0x08: out += "\\b"
            case 0x0c: out += "\\f"
            case 0x20...0x7e: out.unicodeScalars.append(u)
            case 0xa0... where readable && u.value != 0x2028 && u.value != 0x2029: out.unicodeScalars.append(u)   // those two break lines
            case 0x10000...:
                let v = u.value - 0x10000
                out += String(format: "\\u%04x\\u%04x", 0xd800 + (v >> 10), 0xdc00 + (v & 0x3ff))
            default: out += String(format: "\\u%04x", u.value)
            }
        }
        out += "\""
    }

    // ---------------------------------------------------------------- parse
    /// Parses a complete JSON value, returning nil for absent or malformed input (including anything after the value).
    ///
    /// Numbers follow RFC 8259 section 6, so `+1`, `01`, `1.` and `.5` are refused. An integer that fits in `Int` becomes
    /// ``int(_:)``; any other number becomes ``double(_:)``, with an overflowing exponent read as an infinity. One extension
    /// is accepted everywhere: `NaN`, `Infinity` and `-Infinity`, which ``dump(indent:)`` writes and stored records contain.
    /// A `\u` escape takes exactly four hex digits; a lone surrogate becomes U+FFFD. Inside strings, unescaped control
    /// characters and unknown escapes (`\x` reads as `x`) are tolerated, as model-written JSON can contain them.
    public static func parse(_ text: String?) -> JSON? {
        guard let text = text, !text.isEmpty else { return nil }
        var p = Parser(b: Array(text.utf8))
        guard let v = p.value() else { return nil }
        p.ws()
        // Not `cond ? v : nil`: JSON is ExpressibleByNilLiteral, so that nil became .null and trailing garbage parsed.
        guard p.i == p.b.count else { return nil }
        return v
    }

    /// Deeper nesting is refused: the parser recurses, and an untrusted body of "[[[[…" must not overflow a thread's stack.
    @_spi(Internal) public static let maxDepth = 256

    private struct Parser {
        let b: [UInt8]
        var i = 0, depth = 0

        mutating func ws() { while i < b.count, b[i] == 0x20 || b[i] == 0x0a || b[i] == 0x0d || b[i] == 0x09 { i += 1 } }

        mutating func lit(_ word: String, _ v: JSON) -> JSON? {
            let w = Array(word.utf8)
            guard i + w.count <= b.count, Array(b[i..<i + w.count]) == w else { return nil }
            i += w.count
            return v
        }

        mutating func value() -> JSON? {
            ws()
            guard i < b.count else { return nil }
            let container = b[i] == UInt8(ascii: "{") || b[i] == UInt8(ascii: "[")
            if container {
                guard depth < JSON.maxDepth else { return nil }
                depth += 1
            }
            defer { if container { depth -= 1 } }
            switch b[i] {
            case UInt8(ascii: "{"):
                i += 1
                var o: [String: JSON] = [:]
                ws()
                if i < b.count, b[i] == UInt8(ascii: "}") { i += 1; return .object(o) }
                while true {
                    ws()
                    guard let k = string() else { return nil }
                    ws()
                    guard i < b.count, b[i] == UInt8(ascii: ":") else { return nil }
                    i += 1
                    guard let v = value() else { return nil }
                    o[k] = v
                    ws()
                    guard i < b.count else { return nil }
                    if b[i] == UInt8(ascii: ",") { i += 1; continue }
                    if b[i] == UInt8(ascii: "}") { i += 1; return .object(o) }
                    return nil
                }
            case UInt8(ascii: "["):
                i += 1
                var a: [JSON] = []
                ws()
                if i < b.count, b[i] == UInt8(ascii: "]") { i += 1; return .array(a) }
                while true {
                    guard let v = value() else { return nil }
                    a.append(v)
                    ws()
                    guard i < b.count else { return nil }
                    if b[i] == UInt8(ascii: ",") { i += 1; continue }
                    if b[i] == UInt8(ascii: "]") { i += 1; return .array(a) }
                    return nil
                }
            case UInt8(ascii: "\""):
                guard let s = string() else { return nil }
                return .string(s)
            case UInt8(ascii: "t"): return lit("true", .bool(true))
            case UInt8(ascii: "f"): return lit("false", .bool(false))
            case UInt8(ascii: "n"): return lit("null", .null)
            case UInt8(ascii: "N"): return lit("NaN", .double(.nan))
            // dump() writes these (Python-compatible), so they must read back: an audit row holding one failed verification
            case UInt8(ascii: "I"): return lit("Infinity", .double(.infinity))
            case UInt8(ascii: "-") where i + 1 < b.count && b[i + 1] == UInt8(ascii: "I"): return lit("-Infinity", .double(-.infinity))
            default: return number()
            }
        }

        /// The number of ASCII digits skipped.
        mutating func digits() -> Int {
            let start = i
            while i < b.count, b[i] >= 0x30, b[i] <= 0x39 { i += 1 }
            return i - start
        }

        /// RFC 8259 section 6: `[ "-" ] ( "0" / digit1-9 *DIGIT ) [ "." 1*DIGIT ] [ ( "e" / "E" ) [ "-" / "+" ] 1*DIGIT ]`.
        /// A leading zero ends the integer part, so `01` leaves `1` behind and the caller refuses it as trailing input.
        mutating func number() -> JSON? {
            let start = i
            if i < b.count, b[i] == UInt8(ascii: "-") { i += 1 }
            guard i < b.count, b[i] >= 0x30, b[i] <= 0x39 else { return nil }
            if b[i] == 0x30 { i += 1 } else { _ = digits() }
            var isFloat = false
            if i < b.count, b[i] == UInt8(ascii: ".") {
                i += 1
                isFloat = true
                guard digits() > 0 else { return nil }
            }
            if i < b.count, b[i] == UInt8(ascii: "e") || b[i] == UInt8(ascii: "E") {
                i += 1
                isFloat = true
                if i < b.count, b[i] == UInt8(ascii: "+") || b[i] == UInt8(ascii: "-") { i += 1 }
                guard digits() > 0 else { return nil }
            }
            let t = String(decoding: b[start..<i], as: UTF8.self)
            if !isFloat, let v = Int(t) { return .int(v) }
            return Double(t).map { .double($0) }
        }

        /// Exactly four hex digits (`UInt32(_:radix:)` alone would also take a sign, reading `\u-000` as NUL).
        mutating func hex4() -> UInt32? {
            guard i + 4 <= b.count, b[i..<i + 4].allSatisfy({ Character(Unicode.Scalar($0)).isHexDigit }),
                  let v = UInt32(String(decoding: b[i..<i + 4], as: UTF8.self), radix: 16) else { return nil }
            i += 4
            return v
        }

        mutating func string() -> String? {
            guard i < b.count, b[i] == UInt8(ascii: "\"") else { return nil }
            i += 1
            var buf: [UInt8] = []
            while i < b.count {
                let c = b[i]
                i += 1
                if c == UInt8(ascii: "\"") { return String(decoding: buf, as: UTF8.self) }
                if c != UInt8(ascii: "\\") { buf.append(c); continue }
                guard i < b.count else { return nil }
                let e = b[i]
                i += 1
                switch e {
                case UInt8(ascii: "n"): buf.append(0x0a)
                case UInt8(ascii: "r"): buf.append(0x0d)
                case UInt8(ascii: "t"): buf.append(0x09)
                case UInt8(ascii: "b"): buf.append(0x08)
                case UInt8(ascii: "f"): buf.append(0x0c)
                case UInt8(ascii: "u"):
                    guard var v = hex4() else { return nil }
                    if v >= 0xd800, v < 0xdc00, i + 1 < b.count, b[i] == UInt8(ascii: "\\"), b[i + 1] == UInt8(ascii: "u") {
                        i += 2
                        guard let lo = hex4() else { return nil }
                        if (0xdc00..<0xe000).contains(lo) { v = 0x10000 + ((v - 0xd800) << 10) + (lo - 0xdc00) }
                        else { buf.append(contentsOf: Array("\u{fffd}".utf8)); v = lo }   // lone high surrogate; keep what follows
                    }
                    buf.append(contentsOf: Array(String(Character(Unicode.Scalar(v) ?? "\u{fffd}")).utf8))
                default: buf.append(e)
                }
            }
            return nil
        }
    }
}

extension JSON: CustomStringConvertible {
    /// Strings print raw (for interpolation); everything else prints as compact JSON.
    public var description: String { str ?? dump() }
}

extension JSON: ExpressibleByNilLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral,
    ExpressibleByStringInterpolation, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    public init(nilLiteral: ()) { self = .null }
    public init(booleanLiteral v: Bool) { self = .bool(v) }
    public init(integerLiteral v: Int) { self = .int(v) }
    public init(floatLiteral v: Double) { self = .double(v) }
    public init(stringLiteral v: String) { self = .string(v) }
    public init(arrayLiteral e: JSON...) { self = .array(e) }
    public init(dictionaryLiteral e: (String, JSON)...) { self = .object(Dictionary(e, uniquingKeysWith: { $1 })) }
}

/// A value that can be represented in a JSON object or bound to a database statement.
public protocol JSONable: Sendable {
    /// The JSON representation of this value.
    var json: JSON { get }
}
extension JSON: JSONable { public var json: JSON { self } }
extension String: JSONable { public var json: JSON { .string(self) } }
extension Substring: JSONable { public var json: JSON { .string(String(self)) } }
extension Int: JSONable { public var json: JSON { .int(self) } }
extension Double: JSONable { public var json: JSON { .double(self) } }
extension Bool: JSONable { public var json: JSON { .bool(self) } }
extension Array: JSONable where Element: JSONable { public var json: JSON { .array(map { $0.json }) } }
extension Dictionary: JSONable where Key == String, Value: JSONable { public var json: JSON { .object(mapValues { $0.json }) } }
extension Optional: JSONable where Wrapped: JSONable { public var json: JSON { self?.json ?? .null } }

/// Wrap any JSON-convertible value: `["name": J(name), "n": J(count)]`.
public func J(_ v: JSONable?) -> JSON { v?.json ?? .null }
