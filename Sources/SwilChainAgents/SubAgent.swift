// Agents as tools: AgentTool hands the model's message to another agent and returns its reply; SubAgent lists one in an
// @AgentBuilder closure. The sub-agent's thread is the caller's thread plus its name, so a sub-agent with History keeps one
// conversation per caller conversation. Nesting is bounded: a call more than `maxDepth` agents deep answers FAIL instead of
// running, so agents that call each other cannot recurse without end.
import Foundation
@_spi(Internal) import SwilChainCore

/// Another agent as a tool: `message` in, the agent's whole reply out.
public struct AgentTool: Tool {
    /// The agent that answers.
    public let agent: any Agent
    /// The tool's name and its model-facing description.
    public let name: String, description: String
    /// Characters accepted in a message, and the deepest agent nesting at which the agent still runs.
    public let maxText: Int, maxDepth: Int
    public var params: [ToolParam] { [ToolParam(name: "message", type: "string", maxLength: maxText)] }
    public var inputSchema: JSONSchema { .object(params) }
    public var hints: ToolHints { ToolHints() }

    /// Offers `agent` as a tool named `name` (default: the agent's name, with characters other than letters, digits, `_` and
    /// `-` replaced by `_`).
    public init(_ agent: any Agent, name: String? = nil, description: String, maxText: Int = 20_000, maxDepth: Int = 4) {
        self.agent = agent
        self.name = name ?? String(agent.name.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") ? $0 : "_" }.prefix(64))
        self.description = description
        self.maxText = maxText
        self.maxDepth = max(1, maxDepth)
    }

    /// `OK: <name>` and the agent's reply, or `FAIL: <name>: <error>`. The agent's thread is the calling turn's thread followed
    /// by `/<agent name>`, or the agent's name outside an agent turn.
    public func call(_ args: JSON) async throws -> String {
        let a = try ToolDispatch.bounded(self, args)
        if let m = ToolDispatch.missing(self, a) { return ToolDispatch.fmt(false, "\(name): missing argument '\(m)'") }
        let caller = AgentContext.current.get()
        if let depth = caller?.depth, depth >= maxDepth {
            return ToolDispatch.fmt(false, "\(name): agents are already nested \(depth) deep (at most \(maxDepth))")
        }
        let thread = caller.map { "\($0.thread)/\(agent.name)" } ?? agent.name
        do {
            let out = try await agent.respond(AgentInput(text: a["message"].s, thread: thread))
            return ToolDispatch.answer(name, out.passedOn)
        } catch { return ToolDispatch.fmt(false, "\(name): \(error)") }
    }
}

@_spi(Internal) extension AgentTool: DelegatingTool {}

/// Another agent that the model can delegate to, offered as an ``AgentTool``.
public struct SubAgent: AgentComponent {
    /// The tool that calls the agent.
    public let tool: AgentTool
    /// Offers `agent` to the model; `description` tells the model when to delegate to it.
    public init(_ agent: any Agent, name: String? = nil, description: String, maxDepth: Int = 4) {
        tool = AgentTool(agent, name: name, description: description, maxDepth: maxDepth)
    }

    public func apply(to configuration: inout AgentConfiguration) async throws { configuration.tools.append(tool) }
}
