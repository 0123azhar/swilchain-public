// Typed outputs for agents (StudioCore calls them FieldType / Field / Model). Every agent answer is validated against one of these.
import Foundation

/// A field type supported by the structured output validator.
public indirect enum OutputType: Sendable {
    /// A JSON string.
    case str
    /// A JSON Boolean.
    case bool
    /// A string chosen from a fixed list.
    case lit([String])
    /// An array whose elements share the specified type.
    case list(OutputType)
    /// A nested object validated against another model.
    case model(OutputModel)
}

/// One named field in a model's structured answer.
public struct OutputField: Sendable {
    /// JSON property name.
    public let name: String
    /// Expected shape of the property's value.
    public let type: OutputType
    /// Optional model-facing description.
    public let desc: String?
    /// Used when an answer omits the field: lets a field be added without invalidating answers saved before it existed.
    /// Providers are still asked for it (the strict schema lists every field as required).
    public let fallback: JSON?
    /// Defines a field and an optional value for reading older answers that omit it.
    public init(_ name: String, _ type: OutputType, _ desc: String? = nil, fallback: JSON? = nil) {
        self.name = name
        self.type = type
        self.desc = desc
        self.fallback = fallback
    }
}

/// Named object schema for validating structured agent output.
public struct OutputModel: Sendable {
    /// Model name used in validation errors.
    public let name: String
    /// Fields requested from the model and checked on receipt.
    public let fields: [OutputField]
    /// Optional description included in the JSON schema.
    public let doc: String?

    /// Defines the fields and description of an output object.
    public init(_ name: String, _ fields: [OutputField], doc: String? = nil) {
        self.name = name
        self.fields = fields
        self.doc = doc
    }

    private static func schema(_ t: OutputType) -> JSON {
        switch t {
        case .str: return ["type": "string"]
        case .bool: return ["type": "boolean"]
        case .lit(let v): return ["type": "string", "enum": J(v)]
        case .list(let e): return ["type": "array", "items": schema(e)]
        case .model(let m): return m.strictSchema()
        }
    }

    /// JSON Schema accepted by both `claude --json-schema` and `codex --output-schema`: no refs, every property required,
    /// no extra properties, no defaults or titles.
    public func strictSchema() -> JSON {
        var props: JSON = [:]
        for f in fields {
            var s = OutputModel.schema(f.type)
            if let d = f.desc { s["description"] = .string(d) }
            props[f.name] = s
        }
        var out: JSON = ["type": "object", "properties": props, "required": J(fields.map { $0.name }), "additionalProperties": false]
        if let d = doc { out["description"] = .string(d) }
        return out
    }

    private static func check(_ v: JSON, _ t: OutputType, _ path: String) throws -> JSON {
        switch t {
        case .str:
            guard case .string = v else { throw SwilError.value("\(path): expected a string") }
            return v
        case .bool:
            guard case .bool = v else { throw SwilError.value("\(path): expected a boolean") }
            return v
        case .lit(let allowed):
            guard let s = v.str, allowed.contains(s) else { throw SwilError.value("\(path): expected one of \(allowed.joined(separator: ", "))") }
            return v
        case .list(let e):
            guard case .array(let a) = v else { throw SwilError.value("\(path): expected a list") }
            return .array(try a.enumerated().map { try check($0.element, e, "\(path)[\($0.offset)]") })
        case .model(let m):
            return try m.validate(v, path: path)
        }
    }

    /// Check an agent answer; returns it with unknown keys dropped. Throws `.value` naming the first bad field.
    public func validate(_ data: JSON?, path: String = "") throws -> JSON {
        guard let data = data, case .object(let o) = data else { throw SwilError.value("\(path.isEmpty ? name : path): expected an object") }
        var out: JSON = [:]
        for f in fields {
            let p = path.isEmpty ? f.name : "\(path).\(f.name)"
            guard let v = o[f.name] ?? f.fallback else { throw SwilError.value("\(p): field required") }
            out[f.name] = try OutputModel.check(v, f.type, p)
        }
        return out
    }
}
