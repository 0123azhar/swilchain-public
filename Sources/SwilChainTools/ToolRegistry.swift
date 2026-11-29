// A set of tools looked up by name, and the one dispatch path every call takes: required arguments present, arguments bounded
// (ToolDispatch.bounded), then the tool. `Tool`, `FunctionTool`, `ToolParam` and `ToolDispatch` are SwilChainCore's.
@_spi(Internal) import SwilChainCore
import Foundation

extension ToolParam {
    /// Text, at most `max` characters (default `ToolDispatch.maxText`).
    public static func s(_ name: String, required: Bool = true, max: Int? = nil) -> ToolParam {
        ToolParam(name: name, type: "string", required: required, maxLength: max)
    }
    /// An integer clamped into `range` at dispatch. Every integer declares the range its tool can use (`ToolDispatch.anyInt`
    /// only for ids and stored values).
    public static func i(_ name: String, _ range: ClosedRange<Int>, required: Bool = false) -> ToolParam {
        ToolParam(name: name, type: "integer", required: required, range: range)
    }
    /// Declares a Boolean tool argument.
    public static func b(_ name: String, required: Bool = false) -> ToolParam { ToolParam(name: name, type: "boolean", required: required) }
    /// An array of strings.
    public static func l(_ name: String, required: Bool = true) -> ToolParam { ToolParam(name: name, type: "array", required: required) }
}

/// An ordered set of available tools with schema lookup and bounded dispatch.
public struct ToolRegistry: Sendable {
    /// In registration order; a lookup finds the first tool with the name.
    public private(set) var tools: [any Tool]

    /// Initializes the registry with tools in their advertised order.
    public init(_ tools: [any Tool] = []) { self.tools = tools }

    /// Appends one tool to the registry.
    public mutating func register(_ tool: any Tool) { tools.append(tool) }
    /// Appends tools in their supplied order.
    public mutating func register(_ more: [any Tool]) { tools += more }

    /// Returns the first tool matching the name.
    public subscript(name: String) -> (any Tool)? { tools.first { $0.name == name } }
    /// Registered tool names in declaration order.
    public var names: [String] { tools.map(\.name) }

    /// Only the tools named in `allowed` (a role's tool set), order kept.
    public func only(_ allowed: Set<String>) -> ToolRegistry { ToolRegistry(tools.filter { allowed.contains($0.name) }) }

    /// What an LLM is offered.
    public var specs: [ToolSpec] { tools.map { ToolSpec(name: $0.name, description: $0.description, inputSchema: $0.inputSchema) } }

    /// Run the named tool. Throws for an unknown tool, a missing required argument, an argument out of bounds, or the tool's own error.
    public func invoke(_ name: String, _ args: JSON) async throws -> String {
        guard let t = self[name] else { throw SwilError.value("unknown tool \(name)") }
        return try await Self.invoke(t, args)
    }

    /// The dispatch path for one tool: `missing argument 'x'`, then `ToolDispatch.bounded`, then the call.
    public static func invoke(_ t: any Tool, _ args: JSON) async throws -> String {
        if let missing = ToolDispatch.missing(t, args) { throw SwilError.value("missing argument '\(missing)'") }
        return try await t.call(ToolDispatch.bounded(t, args))
    }

    /// From a plain thread: a SyncTool runs on the calling thread, any other tool through `Blocking.wait`.
    @available(*, noasync)
    public func invoke(_ name: String, _ args: JSON) throws -> String {
        guard let t = self[name] else { throw SwilError.value("unknown tool \(name)") }
        if let s = t as? any SyncTool { return try Self.invoke(s, args) }
        return try Blocking.wait { try await Self.invoke(t, args) }
    }

    /// The synchronous dispatch path for one SyncTool (same checks, same order).
    public static func invoke(_ t: any SyncTool, _ args: JSON) throws -> String {
        if let missing = ToolDispatch.missing(t, args) { throw SwilError.value("missing argument '\(missing)'") }
        return try t.call(ToolDispatch.bounded(t, args))
    }
}

/// Listed in an `@AgentBuilder` closure, a registry offers all of its tools, in order.
extension ToolRegistry: AgentComponent {
    public func apply(to configuration: inout AgentConfiguration) async throws { configuration.tools += tools }
}
