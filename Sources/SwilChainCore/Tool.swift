// Tools an agent can call. Inside StudioCore's MCPServer, `Tool` means `FunctionTool` and `Param` means `ToolParam`, and its
// statics (bounded, fmt, audited, schema and the ranges) forward to `ToolDispatch`.
import Foundation

/// A tool argument. Every integer declares the range its tool can use and text has a length limit (`maxLength`, else
/// `ToolDispatch.maxText`): agents and remote callers send any JSON number or string, and `bounded` applies both before the
/// tool runs, so no tool can be handed Int.min, Int.max or a megabyte of text.
public struct ToolParam: Sendable {
    /// The argument name and its JSON schema type.
    public let name: String, type: String
    /// Whether calls must supply a non-null value.
    public var required = true
    /// Allowed range for integer arguments, applied before dispatch.
    public var range: ClosedRange<Int>? = nil
    /// Maximum accepted string length in characters.
    public var maxLength: Int? = nil

    /// Declares an argument and any presence, integer or text bounds.
    public init(name: String, type: String, required: Bool = true, range: ClosedRange<Int>? = nil, maxLength: Int? = nil) {
        self.name = name
        self.type = type
        self.required = required
        self.range = range
        self.maxLength = maxLength
    }
}

/// A tool's input schema as sent on the wire. Built from params it carries `type` only (arrays are of strings) and never ranges
/// or lengths: bounds are enforced at dispatch, not advertised.
public struct JSONSchema: Equatable, Sendable {
    /// The schema object sent to the model or tool client.
    public let json: JSON
    /// Passed through as is (bridged MCP tools).
    public init(raw: JSON) { json = raw }

    /// Builds an object schema with required keys and typed properties.
    public static func object(_ params: [ToolParam]) -> JSONSchema {
        var props: JSON = [:]
        for p in params { props[p.name] = p.type == "array" ? ["type": "array", "items": ["type": "string"]] : ["type": J(p.type)] }
        return JSONSchema(raw: ["type": "object", "properties": props, "required": J(params.filter { $0.required }.map { $0.name })])
    }

    /// Names listed in the schema's required array.
    public var required: [String] { json["required"].strings }
}

/// Behavioral annotations advertised to tool clients.
public struct ToolHints: Sendable {
    /// Whether the tool reads only, can make destructive changes, or interacts with external systems.
    public var readOnly = false, destructive = false, openWorld = false
    /// Sets the annotations published by a tool.
    public init(readOnly: Bool = false, destructive: Bool = false, openWorld: Bool = false) {
        self.readOnly = readOnly
        self.destructive = destructive
        self.openWorld = openWorld
    }
    /// MCP tool annotations.
    public var json: JSON {
        ["readOnlyHint": .bool(readOnly), "destructiveHint": .bool(destructive), "idempotentHint": .bool(readOnly), "openWorldHint": .bool(openWorld)]
    }
}

/// An operation that accepts JSON arguments and returns text to an agent.
public protocol Tool: Sendable {
    /// Identifier used by models and remote clients to select this tool.
    var name: String { get }
    /// Model-facing explanation of the operation.
    var description: String { get }
    /// Drive bounds; empty for raw-schema tools.
    var params: [ToolParam] { get }
    /// Schema advertised for the argument object.
    var inputSchema: JSONSchema { get }
    /// Behavioral annotations for clients deciding how to invoke the tool.
    var hints: ToolHints { get }
    /// Sentinel text: first line "OK: …" or "FAIL: …". What a tool reports itself stays within 20 lines. Text that it passes on, such as
    /// a server's or another agent's answer, comes whole, and the calling agent cuts it to its own limit. Throws only for unusable
    /// arguments.
    func call(_ args: JSON) async throws -> String
}

/// A tool that also supports calls from a synchronous dispatcher.
public protocol SyncTool: Tool {
    /// The sentinel text of ``Tool/call(_:)``, on the calling thread. Throws only for unusable arguments.
    func call(_ args: JSON) throws -> String
}

/// A tool whose work is another agent's turn. A capture that holds no turn of that agent reports an opaque boundary.
@_spi(Internal) public protocol DelegatingTool: Tool {}

/// A synchronous closure exposed as an agent tool.
public struct FunctionTool: SyncTool {
    public let name: String
    @_spi(Internal) public let desc: String
    public let params: [ToolParam]
    /// Passed through as is (bridged tools); else built from params.
    public var schema: JSON? = nil
    public var hints: ToolHints
    let run: @Sendable (JSON) throws -> String

    /// Wraps the supplied closure, deriving a schema from parameters unless one is supplied.
    public init(name: String, desc: String, params: [ToolParam], schema: JSON? = nil, hints: ToolHints = .init(),
                run: @escaping @Sendable (JSON) throws -> String) {
        self.name = name
        self.desc = desc
        self.params = params
        self.schema = schema
        self.hints = hints
        self.run = run
    }

    public var description: String { desc }
    public var inputSchema: JSONSchema { schema.map(JSONSchema.init(raw:)) ?? .object(params) }
    public func call(_ args: JSON) throws -> String { try run(args) }
}

// async main API
extension FunctionTool {
    /// Runs the closure on `Blocking.io`: it may block for minutes (a build, a provider CLI).
    public func call(_ args: JSON) async throws -> String { try await Blocking.run { try self.call(args) } }
}

/// Validates arguments and formats bounded tool replies and audit records.
public enum ToolDispatch: Sendable {
    /// Ranges for `ToolParam`: `anyInt` only for values that are looked up or stored as given (ids, pids, priorities, settings
    /// validated where they are stored), never for a size, count, offset, distance or duration.
    public static let anyInt = Int.min...Int.max
    /// Range for nonnegative line or character offsets.
    @_spi(Internal) public static let offset = 0...1_000_000_000              // a line or character offset: past the end of anything a tool reads
    /// Range for signed screen coordinates.
    @_spi(Internal) public static let coord = -1_000_000...1_000_000          // a screen point: outside every display
    /// Default maximum characters accepted in a text argument.
    public static let maxText = 1_000_000
    /// Maximum data lines included before the truncation marker.
    public static let maxLines = 20

    /// The first required argument that is absent or null.
    public static func missing(_ t: any Tool, _ args: JSON) -> String? { t.inputSchema.required.first { args[$0].isNull } }

    /// The arguments a tool sees: integers clamped into their declared range (each tool already clamped its own; this is the
    /// one place that cannot be forgotten), non-finite numbers and over-long text refused.
    public static func bounded(_ t: any Tool, _ args: JSON) throws -> JSON {
        var a = args
        for p in t.params {
            let v = args[p.name]
            switch p.type {
            case "integer":
                if let r = p.range, let n = v.optInt, !r.contains(n) { a[p.name] = .int(min(max(n, r.lowerBound), r.upperBound)) }
            case "number":
                if let d = v.optDbl, !d.isFinite { throw SwilError.value("\(p.name) must be a finite number") }
            case "string":
                let cap = p.maxLength ?? maxText
                if let s = v.str, s.count > cap { throw SwilError.value("\(p.name) is \(s.count) characters; at most \(cap)") }
            default: break
            }
        }
        return a
    }

    /// Sentinel output: "OK: head" or "FAIL: head", then at most `maxLines` lines of data.
    public static func fmt(_ ok: Bool, _ head: String, _ data: JSON? = nil) -> String {
        var lines = ["\(ok ? "OK" : "FAIL"): \(head)"]
        if let d = data {
            let body = (d.str ?? d.dump(indent: 1)).lines
            lines += body.prefix(maxLines)
            if body.count > maxLines { lines.append("... \(body.count - maxLines) more lines") }
        }
        return lines.joined(separator: "\n")
    }

    /// Sentinel output for text that somebody else wrote (a server, another agent): "OK: head", then all of it.
    @_spi(Internal) public static func answer(_ head: String, _ text: String) -> String { "OK: \(head)" + (text.isEmpty ? "" : "\n" + text) }

    /// Tool arguments as an audit row keeps them: each one over `cap` bytes (as JSON) cut there, ending in a marker with
    /// its original size. Redacted before the cut, so a cut never leaves part of a secret that redaction would not recognise.
    public static func audited(_ args: JSON, cap: Int = 4096, redactor: Redactor = .standard) -> JSON {
        guard case .object(let o) = redactor.redact(args) else { return args }
        return .object(o.mapValues { v in
            let s = v.str ?? v.dump(), n = s.utf8.count
            guard n > cap else { return v }
            var k = cap
            while k > 0, String(s.utf8.prefix(k)) == nil { k -= 1 }                  // cut on a character boundary
            return .string((String(s.utf8.prefix(k)) ?? "") + "…[truncated: \(n) bytes]")
        })
    }
}
