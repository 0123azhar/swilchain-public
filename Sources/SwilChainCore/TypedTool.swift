// Typed tools: a tool whose arguments are a Decodable Swift type. The JSON schema the model sees is derived from the type, and the
// model's arguments are decoded into it before the tool runs, so a tool never reads JSON by hand. The schema comes from decoding a
// placeholder value with a probing Decoder: each container the type's init(from:) asks for records the shape it reads. That needs
// no macro and no dependency, and it works for any synthesised Decodable type.
import Foundation

/// What an argument's Swift type cannot say: a description for the model and the bounds applied before the tool runs.
public struct ArgumentInfo: Sendable, ExpressibleByStringLiteral {
    /// Shown to the model as the property's description.
    public var description: String
    /// For an integer argument: values outside it are clamped into it.
    public var range: ClosedRange<Int>?
    /// For a text argument: longer text is refused (else ``ToolDispatch/maxText``).
    public var maxLength: Int?

    /// Describes an argument and its bounds.
    public init(_ description: String, range: ClosedRange<Int>? = nil, maxLength: Int? = nil) {
        self.description = description
        self.range = range
        self.maxLength = maxLength
    }

    /// An argument with a description only.
    public init(stringLiteral value: String) { self.init(value) }
}

/// The arguments of a ``TypedTool``: a `Decodable` type whose properties are the tool's arguments.
///
/// Properties may be strings, numbers, Booleans, `URL`, `UUID`, `Date` (ISO 8601), `CaseIterable` enums with string raw values,
/// arrays, and nested `Decodable` types, which may conform to `ToolArguments` to describe their own properties. An optional
/// property is an optional argument. Each argument is named by its coding key, so a `CodingKeys` rename is what the model sees.
public protocol ToolArguments: Decodable, Sendable {
    /// Descriptions and bounds by argument name (the coding key's string value); empty by default.
    ///
    /// Bounds (`range`, `maxLength`) apply to this type's arguments when it is a tool's `Arguments`. A nested type's entries
    /// supply descriptions only.
    static var argumentInfo: [String: ArgumentInfo] { get }
}

extension ToolArguments {
    /// No descriptions or bounds.
    public static var argumentInfo: [String: ArgumentInfo] { [:] }
}

/// A tool whose arguments are decoded into `Arguments` before `run` sees them.
///
/// ```swift
/// struct Forecast: ToolArguments {
///     var city: String
///     var days: Int?
///     static let argumentInfo: [String: ArgumentInfo] = ["city": "City name", "days": .init("Days ahead", range: 1...14)]
/// }
///
/// let forecast = TypedTool(name: "forecast", description: "The weather for a city") { (a: Forecast) in
///     "OK: \(a.city) is sunny for \(a.days ?? 1) days"
/// }
/// ```
///
/// The model sees the schema of `Arguments`. Arguments that do not decode are the tool's `FAIL` answer, naming the field, so the
/// model can correct its call.
public struct TypedTool<Arguments: ToolArguments>: Tool {
    public let name: String
    public let description: String
    public let params: [ToolParam]
    public let inputSchema: JSONSchema
    public let hints: ToolHints
    let run: @Sendable (Arguments) async throws -> String

    /// A tool named `name` that decodes its arguments and runs `run`, which answers in sentinel text (`OK: …` or `FAIL: …`).
    public init(name: String, description: String, hints: ToolHints = ToolHints(), run: @escaping @Sendable (Arguments) async throws -> String) {
        self.name = name
        self.description = description
        self.hints = hints
        self.run = run
        let schema = JSONSchema(for: Arguments.self), required = Set(schema.required), info = Arguments.argumentInfo
        inputSchema = schema
        params = schema.json["properties"].obj.keys.sorted().map { key in
            ToolParam(name: key, type: schema.json["properties"][key]["type"].s, required: required.contains(key), range: info[key]?.range,
                      maxLength: info[key]?.maxLength)
        }
    }

    public func call(_ args: JSON) async throws -> String { try await run(Self.decode(args)) }

    /// `args` decoded into `Arguments`; throws ``SwilError/value(_:)`` naming the first field that does not decode.
    public static func decode(_ args: JSON) throws -> Arguments {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { d in                              // .iso8601 reports a wrong date without its coding path
            let c = try d.singleValueContainer()
            if let date = try? Date.ISO8601FormatStyle().parse(c.decode(String.self)) { return date }
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "expected an ISO 8601 date and time, such as 2026-01-31T09:30:00Z")
        }
        do { return try decoder.decode(Arguments.self, from: Data(args.dump().utf8)) } catch let e as DecodingError {
            if case .dataCorrupted(let c) = e, c.codingPath.isEmpty, let p = SchemaProbe.notInteger(args, JSONSchema(for: Arguments.self).json) {
                throw SwilError.value("\(p): expected an integer")
            }
            throw SwilError.value(SchemaProbe.reason(e))
        }
    }
}

extension JSONSchema {
    /// The schema of a `Decodable` type's JSON form: an object with its properties (an optional one is not required), an array
    /// with its element's schema, a string-backed `CaseIterable` enum as an `enum` of its raw values. Descriptions come from
    /// ``ToolArguments/argumentInfo``. A type that decodes itself by hand gets the schema of what its `init(from:)` reads.
    public init<T: Decodable>(for type: T.Type) {
        let node = SchemaProbe.Node()
        _ = try? SchemaProbe.probe(type, into: node, depth: 0)
        self.init(raw: node.schema.obj.isEmpty ? ["type": "object", "properties": [:], "required": []] : node.schema)
    }
}

/// Derives schemas by decoding placeholder values.
enum SchemaProbe {
    /// The schema of one value, filled in by the containers its type asks for.
    final class Node {
        var schema: JSON = [:]
        /// Keys asked about with `contains` (as `decodeIfPresent` does): optional properties.
        var optional: Set<String> = []
    }

    /// Recursive types stop being followed this deep.
    static let maxDepth = 12

    static let integer: JSON = ["type": "integer"], number: JSON = ["type": "number"]
    static let placeholders: [ObjectIdentifier: (JSON, any Sendable)] = [
        ObjectIdentifier(String.self): (["type": "string"], ""), ObjectIdentifier(Bool.self): (["type": "boolean"], false),
        ObjectIdentifier(Int.self): (integer, Int(0)), ObjectIdentifier(Int8.self): (integer, Int8(0)), ObjectIdentifier(Int16.self): (integer, Int16(0)),
        ObjectIdentifier(Int32.self): (integer, Int32(0)), ObjectIdentifier(Int64.self): (integer, Int64(0)), ObjectIdentifier(UInt.self): (integer, UInt(0)),
        ObjectIdentifier(UInt8.self): (integer, UInt8(0)), ObjectIdentifier(UInt16.self): (integer, UInt16(0)), ObjectIdentifier(UInt32.self): (integer, UInt32(0)),
        ObjectIdentifier(UInt64.self): (integer, UInt64(0)), ObjectIdentifier(Double.self): (number, Double(0)), ObjectIdentifier(Float.self): (number, Float(0)),
        ObjectIdentifier(Decimal.self): (number, Decimal(0)),
        ObjectIdentifier(URL.self): (["type": "string", "format": "uri"], URL(fileURLWithPath: "/")),
        ObjectIdentifier(UUID.self): (["type": "string", "format": "uuid"], UUID()),
        ObjectIdentifier(Date.self): (["type": "string", "format": "date-time"], Date(timeIntervalSince1970: 0)),
    ]

    /// A placeholder `T`, with its schema recorded in `node`.
    static func probe<T: Decodable>(_ type: T.Type, into node: Node, depth: Int) throws -> T {
        if let (schema, value) = placeholders[ObjectIdentifier(type)], let v = value as? T {
            node.schema = schema
            return v
        }
        if let cases = type as? any CaseIterable.Type, let v = enumeration(cases, node) as? T { return v }
        guard depth < maxDepth else { throw SwilError.value("\(T.self) nests more than \(maxDepth) levels deep") }
        let info = (type as? any ToolArguments.Type)?.argumentInfo ?? [:]
        return try T(from: Decoder(node: node, depth: depth + 1, info: info))
    }

    /// A string- or integer-backed enum: the schema lists its raw values and the placeholder is its first case.
    static func enumeration<C: CaseIterable>(_ type: C.Type, _ node: Node) -> C? {
        let all = Array(type.allCases), raw = all.compactMap { ($0 as? any RawRepresentable)?.rawValue }
        guard let first = all.first, raw.count == all.count else { return nil }
        let strings = raw.compactMap { $0 as? String }, ints = raw.compactMap { $0 as? Int }
        if strings.count == all.count { node.schema = ["type": "string", "enum": J(strings)] }
        else if ints.count == all.count { node.schema = ["type": "integer", "enum": J(ints)] }
        else { return nil }
        return first
    }

    /// "field.path: what is wrong", for a model to correct its call.
    static func reason(_ e: DecodingError) -> String {
        func path(_ c: DecodingError.Context, _ last: (any CodingKey)? = nil) -> String {
            var s = ""
            for k in c.codingPath + (last.map { [$0] } ?? []) {
                if let i = k.intValue { s += "[\(i)]" } else { s += (s.isEmpty ? "" : ".") + k.stringValue }
            }
            return s
        }
        switch e {
        case .keyNotFound(let key, let c): return "missing argument '\(path(c, key))'"
        case .typeMismatch(let t, let c), .valueNotFound(let t, let c): return "\(path(c).isEmpty ? "arguments" : path(c)): expected \(t)"
        case .dataCorrupted(let c): return "\(path(c).isEmpty ? "arguments" : path(c)): \(c.debugDescription)"
        @unknown default: return "\(e)"
        }
    }

    /// The first path where an `integer` property holds a number that no integer type can hold: a fraction, or a value outside
    /// Int64 and UInt64. JSONDecoder reports that case as invalid JSON without a coding path, so the field is found from the
    /// schema instead.
    static func notInteger(_ v: JSON, _ schema: JSON, _ path: String = "") -> String? {
        switch schema["type"].s {
        case "integer":
            if case .double(let d) = v, d != d.rounded() || !(d >= -0x1p63 && d < 0x1p64) { return path.isEmpty ? "arguments" : path }
        case "object":
            for k in schema["properties"].obj.keys.sorted() {
                if let p = notInteger(v[k], schema["properties"][k], path.isEmpty ? k : "\(path).\(k)") { return p }
            }
        case "array":
            for (n, e) in v.arr.enumerated() { if let p = notInteger(e, schema["items"], "\(path)[\(n)]") { return p } }
        default: break
        }
        return nil
    }

    struct Decoder: Swift.Decoder {
        let node: Node, depth: Int, info: [String: ArgumentInfo]
        var codingPath: [any CodingKey] { [] }
        var userInfo: [CodingUserInfoKey: Any] { [:] }

        func container<Key: CodingKey>(keyedBy type: Key.Type) throws -> KeyedDecodingContainer<Key> {
            if node.schema["type"] != "object" { node.schema = ["type": "object", "properties": [:], "required": []] }
            return KeyedDecodingContainer(Keyed<Key>(node: node, depth: depth, info: info))
        }
        func unkeyedContainer() throws -> any UnkeyedDecodingContainer {
            node.schema = ["type": "array"]
            return Unkeyed(node: node, depth: depth)
        }
        func singleValueContainer() throws -> any SingleValueDecodingContainer { Single(node: node, depth: depth) }
    }

    struct Keyed<Key: CodingKey>: KeyedDecodingContainerProtocol {
        let node: Node, depth: Int, info: [String: ArgumentInfo]
        var codingPath: [any CodingKey] { [] }
        var allKeys: [Key] { [] }

        /// Records `key` as optional; past the depth limit it is absent, which ends a recursive optional property.
        func contains(_ key: Key) -> Bool {
            node.optional.insert(key.stringValue)
            return depth < maxDepth
        }
        func decodeNil(forKey key: Key) -> Bool { false }

        /// Records the property's schema, description and whether it is required.
        func field<T: Decodable>(_ type: T.Type, _ key: Key) throws -> T {
            let child = Node(), name = key.stringValue
            defer {
                if let d = info[name]?.description, !d.isEmpty { child.schema["description"] = .string(d) }
                node.schema["properties"][name] = child.schema
                if !node.optional.contains(name), !node.schema["required"].strings.contains(name) { node.schema["required"].append(.string(name)) }
            }
            return try probe(type, into: child, depth: depth)
        }

        func decode<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T { try field(type, key) }
        func decode(_ type: Bool.Type, forKey key: Key) throws -> Bool { try field(type, key) }
        func decode(_ type: String.Type, forKey key: Key) throws -> String { try field(type, key) }
        func decode(_ type: Double.Type, forKey key: Key) throws -> Double { try field(type, key) }
        func decode(_ type: Float.Type, forKey key: Key) throws -> Float { try field(type, key) }
        func decode(_ type: Int.Type, forKey key: Key) throws -> Int { try field(type, key) }
        func decode(_ type: Int8.Type, forKey key: Key) throws -> Int8 { try field(type, key) }
        func decode(_ type: Int16.Type, forKey key: Key) throws -> Int16 { try field(type, key) }
        func decode(_ type: Int32.Type, forKey key: Key) throws -> Int32 { try field(type, key) }
        func decode(_ type: Int64.Type, forKey key: Key) throws -> Int64 { try field(type, key) }
        func decode(_ type: UInt.Type, forKey key: Key) throws -> UInt { try field(type, key) }
        func decode(_ type: UInt8.Type, forKey key: Key) throws -> UInt8 { try field(type, key) }
        func decode(_ type: UInt16.Type, forKey key: Key) throws -> UInt16 { try field(type, key) }
        func decode(_ type: UInt32.Type, forKey key: Key) throws -> UInt32 { try field(type, key) }
        func decode(_ type: UInt64.Type, forKey key: Key) throws -> UInt64 { try field(type, key) }

        func nestedContainer<NestedKey: CodingKey>(keyedBy type: NestedKey.Type, forKey key: Key) throws -> KeyedDecodingContainer<NestedKey> {
            let child = Node()
            node.schema["properties"][key.stringValue] = ["type": "object", "properties": [:], "required": []]
            defer { node.schema["properties"][key.stringValue] = child.schema }
            return try Decoder(node: child, depth: depth + 1, info: [:]).container(keyedBy: type)
        }
        func nestedUnkeyedContainer(forKey key: Key) throws -> any UnkeyedDecodingContainer {
            node.schema["properties"][key.stringValue] = ["type": "array"]
            return Unkeyed(node: Node(), depth: depth + 1)
        }
        func superDecoder() throws -> any Swift.Decoder { Decoder(node: node, depth: depth, info: info) }
        func superDecoder(forKey key: Key) throws -> any Swift.Decoder { Decoder(node: Node(), depth: depth + 1, info: [:]) }
    }

    /// One element: an array's schema is its element's.
    struct Unkeyed: UnkeyedDecodingContainer {
        let node: Node, depth: Int
        var codingPath: [any CodingKey] { [] }
        var count: Int? { nil }
        var currentIndex = 0
        var isAtEnd: Bool { currentIndex > 0 || depth >= maxDepth }

        init(node: Node, depth: Int) {
            self.node = node
            self.depth = depth
        }

        mutating func decodeNil() -> Bool { false }
        mutating func element<T: Decodable>(_ type: T.Type) throws -> T {
            let child = Node()
            defer { node.schema["items"] = child.schema }
            currentIndex += 1
            return try probe(type, into: child, depth: depth)
        }

        mutating func decode<T: Decodable>(_ type: T.Type) throws -> T { try element(type) }
        mutating func decode(_ type: Bool.Type) throws -> Bool { try element(type) }
        mutating func decode(_ type: String.Type) throws -> String { try element(type) }
        mutating func decode(_ type: Double.Type) throws -> Double { try element(type) }
        mutating func decode(_ type: Float.Type) throws -> Float { try element(type) }
        mutating func decode(_ type: Int.Type) throws -> Int { try element(type) }
        mutating func decode(_ type: Int8.Type) throws -> Int8 { try element(type) }
        mutating func decode(_ type: Int16.Type) throws -> Int16 { try element(type) }
        mutating func decode(_ type: Int32.Type) throws -> Int32 { try element(type) }
        mutating func decode(_ type: Int64.Type) throws -> Int64 { try element(type) }
        mutating func decode(_ type: UInt.Type) throws -> UInt { try element(type) }
        mutating func decode(_ type: UInt8.Type) throws -> UInt8 { try element(type) }
        mutating func decode(_ type: UInt16.Type) throws -> UInt16 { try element(type) }
        mutating func decode(_ type: UInt32.Type) throws -> UInt32 { try element(type) }
        mutating func decode(_ type: UInt64.Type) throws -> UInt64 { try element(type) }

        mutating func nestedContainer<NestedKey: CodingKey>(keyedBy type: NestedKey.Type) throws -> KeyedDecodingContainer<NestedKey> {
            currentIndex += 1
            let child = Node()
            defer { node.schema["items"] = child.schema }
            return try Decoder(node: child, depth: depth + 1, info: [:]).container(keyedBy: type)
        }
        mutating func nestedUnkeyedContainer() throws -> any UnkeyedDecodingContainer {
            currentIndex += 1
            node.schema["items"] = ["type": "array"]
            return Unkeyed(node: Node(), depth: depth + 1)
        }
        mutating func superDecoder() throws -> any Swift.Decoder {
            currentIndex += 1
            return Decoder(node: Node(), depth: depth + 1, info: [:])
        }
    }

    /// A value that wraps one other value (URL, a raw-value type): its schema is the wrapped value's.
    struct Single: SingleValueDecodingContainer {
        let node: Node, depth: Int
        var codingPath: [any CodingKey] { [] }

        func decodeNil() -> Bool { false }
        func value<T: Decodable>(_ type: T.Type) throws -> T { try probe(type, into: node, depth: depth) }

        func decode<T: Decodable>(_ type: T.Type) throws -> T { try value(type) }
        func decode(_ type: Bool.Type) throws -> Bool { try value(type) }
        func decode(_ type: String.Type) throws -> String { try value(type) }
        func decode(_ type: Double.Type) throws -> Double { try value(type) }
        func decode(_ type: Float.Type) throws -> Float { try value(type) }
        func decode(_ type: Int.Type) throws -> Int { try value(type) }
        func decode(_ type: Int8.Type) throws -> Int8 { try value(type) }
        func decode(_ type: Int16.Type) throws -> Int16 { try value(type) }
        func decode(_ type: Int32.Type) throws -> Int32 { try value(type) }
        func decode(_ type: Int64.Type) throws -> Int64 { try value(type) }
        func decode(_ type: UInt.Type) throws -> UInt { try value(type) }
        func decode(_ type: UInt8.Type) throws -> UInt8 { try value(type) }
        func decode(_ type: UInt16.Type) throws -> UInt16 { try value(type) }
        func decode(_ type: UInt32.Type) throws -> UInt32 { try value(type) }
        func decode(_ type: UInt64.Type) throws -> UInt64 { try value(type) }
    }
}
