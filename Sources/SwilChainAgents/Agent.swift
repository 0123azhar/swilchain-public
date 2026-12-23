// Agents: async, actor-isolated responders. BackendAgent, ToolAgent and RouterAgent are the conformers here; Blocking (Core)
// is the only bridge to the synchronous code they call.
import Foundation
@_spi(Internal) import SwilChainCore

/// One turn in a named agent conversation. An agent that wraps another hands on the input that it got, with its own changes, and does
/// not build a new one: a host such as `A2AServer` says more about a turn than the initializer takes.
public struct AgentInput: Sendable {
    /// The user's message for this turn.
    public var text: String
    /// Caller-chosen conversation identifier.
    public var thread: String
    /// Optional structured input accompanying the text.
    public var data: JSON? = nil
    /// Whether the conversation starts over with this turn. Later turns of the thread continue from here.
    public var fresh = false
    /// Set with `fresh` when this turn alone does without the earlier conversation: later turns of the thread see all of it.
    @_spi(Internal) public var onlyThisTurn = false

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

extension AgentOutput {
    /// The reply as another agent reads it. An answer that the provider cut off (`ToolAgent` says so in `data`) ends in a line that
    /// says so.
    @_spi(Internal) public var passedOn: String {
        guard let data, data["steps"].optInt != nil, let why = data["stopped"].str else { return text }
        return text + "\n... cut off here (\(why)): the answer is not complete"
    }
}

/// Progress of one streamed agent turn: model steps, text as it arrives, tool calls and their answers, then the output.
public enum AgentEvent: Sendable {
    /// Model call `n` of the turn (from 1) starts. A call that is retried reports the same `n` again before the next attempt.
    case step(Int)
    /// Text of the model's reply as it arrives, in any step. Output guardrails have not seen it: show ``done(_:)``'s text as
    /// the answer. Text sent since the latest ``step(_:)`` belongs to the model call in progress; a later step replaces it.
    case textDelta(String)
    /// A tool the model asked for starts. Calls from one reply may run at the same time.
    case toolCall(ToolCall)
    /// A tool's answer, as the model sees it (cut, and after guardrails). Calls from one reply may finish in any order.
    case toolResult(call: ToolCall, result: String)
    /// The turn's output, after output guardrails. Always the last event of a stream that does not throw.
    case done(AgentOutput)
}

/// A turn that was still calling tools when it reached its agent's step limit (`ToolAgent.Settings.maxSteps`).
public struct StepLimitExceeded: Error, CustomStringConvertible, Sendable, Equatable {
    /// Name of the agent whose turn stopped.
    public var agent: String
    /// Model calls the turn made.
    public var steps: Int

    /// Describes a turn that ran out of steps.
    public init(agent: String, steps: Int) {
        self.agent = agent
        self.steps = steps
    }

    /// "<agent>: still calling tools after <steps> steps".
    public var description: String { "\(agent): still calling tools after \(steps) steps" }
}

/// An actor guards its own state, but it is reentrant across awaits. A caller that needs one turn at a time (A2A) serialises turns itself.
public protocol Agent: Actor {
    /// Stable name used to identify and route to this agent.
    nonisolated var name: String { get }
    /// Handles one turn in the input's conversation and returns the reply.
    func respond(_ input: AgentInput) async throws -> AgentOutput
    /// Handles one turn like ``respond(_:)``, reporting its progress as it happens. The stream ends with ``AgentEvent/done(_:)``
    /// or throws what `respond` would throw. Stopping iteration cancels the turn.
    nonisolated func stream(_ input: AgentInput) -> AsyncThrowingStream<AgentEvent, Error>
}

extension Agent {
    /// The default stream: one ``AgentEvent/done(_:)`` with the output of ``respond(_:)``.
    public nonisolated func stream(_ input: AgentInput) -> AsyncThrowingStream<AgentEvent, Error> {
        agentEvents { c in c.yield(.done(try await self.respond(input))) }
    }
}

/// A stream that `body` feeds, finished when `body` returns or throws and cancelled when its consumer stops listening.
func agentEvents(_ body: @escaping @Sendable (AsyncThrowingStream<AgentEvent, Error>.Continuation) async throws -> Void)
    -> AsyncThrowingStream<AgentEvent, Error> {
    AsyncThrowingStream { c in
        let task = Task {
            do { try await body(c); c.finish() } catch { c.finish(throwing: error) }
        }
        c.onTermination = { _ in task.cancel() }
    }
}
