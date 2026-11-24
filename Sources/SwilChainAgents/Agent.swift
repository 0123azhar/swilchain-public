// Agents: async, actor-isolated responders. BackendAgent, ToolAgent and RouterAgent are the conformers here; Blocking (Core)
// is the only bridge to the synchronous code they call.
import Foundation
@_spi(Internal) import SwilChainCore

/// One turn in a named agent conversation.
public struct AgentInput: Sendable {
    /// The user's message for this turn.
    public var text: String
    /// Caller-chosen conversation identifier.
    public var thread: String
    /// Optional structured input accompanying the text.
    public var data: JSON? = nil
    /// Whether to begin with a fresh conversation context.
    public var fresh = false

    /// Builds a turn for the given conversation.
    public init(text: String, thread: String, data: JSON? = nil, fresh: Bool = false) {
        self.text = text
        self.thread = thread
        self.data = data
        self.fresh = fresh
    }
}

/// An agent's answer and the engine and session that produced it.
public struct AgentOutput: Sendable {
    /// Human-readable reply.
    public var text: String
    /// Optional structured result or execution metadata.
    public var data: JSON? = nil
    /// Backend session identifier when one is available.
    public var sessionId: String?
    /// Name of the answering backend or model.
    public var engine: String

    /// Packages a reply with its provenance and optional structured result.
    public init(text: String, data: JSON? = nil, sessionId: String? = nil, engine: String) {
        self.text = text
        self.data = data
        self.sessionId = sessionId
        self.engine = engine
    }
}

/// An actor guards its own state, but it is reentrant across awaits. A caller that needs one turn at a time (A2A) serialises turns itself.
public protocol Agent: Actor {
    /// Stable name used to identify and route to this agent.
    nonisolated var name: String { get }
    /// Handles one turn in the input's conversation and returns the reply.
    func respond(_ input: AgentInput) async throws -> AgentOutput
}
