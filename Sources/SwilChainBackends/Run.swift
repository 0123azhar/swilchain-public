// One whole headless CLI agent turn (tools, MCP and session resume happen inside the CLI). StudioCore's `Provider` is
// `SyncAgentBackend`. Field meanings in generic terms: `workId` is the run id, `project` the scope, `node` the step, `tier` the cost
// tier and `mcpRole` the tool server the CLI is given. Unknown or missing output is a failed run, never a success.
import Foundation
@_spi(Internal) import SwilChainCore

/// Instructions, working directory and execution policy for one backend invocation.
public struct RunSpec: Sendable {
    /// User request sent to the backend.
    public var prompt: String
    /// Working directory of the provider process.
    public var cwd: String
    /// Logical role for the agent performing this run.
    public var role = "general"
    /// Application scope associated with the run.
    public var project = ""
    /// Optional run identifier used for activity, tracing and cancellation.
    public var workId: Int?
    /// Name of the workflow step requesting the run.
    public var node = ""
    /// System instructions for the provider.
    public var system = ""
    /// Optional JSON schema for the structured answer.
    public var outSchema: JSON?
    /// Cost tier used to select a model and effort level.
    public var tier = "standard"
    /// Model override for this run.
    public var model: String?
    /// Reasoning effort override for this run.
    public var effort: String?
    /// Built-in capabilities available to the backend.
    public var tools: [String] = []
    /// Role used to configure the host's MCP server.
    public var mcpRole: String?
    /// Session identifier to resume, when supported.
    public var resumeId: String?
    /// Maximum runtime in seconds.
    public var timeoutS: Double = 1800
    /// Name passed to the backend for this run.
    public var name = ""
    /// Whether the provider should persist session state.
    public var persist = true

    /// Creates a run with the standard cost tier and default execution limits.
    public init(prompt: String, cwd: String) {
        self.prompt = prompt
        self.cwd = cwd
    }
}

/// Output, usage and failure information collected during a backend run.
public struct RunResult: Sendable {
    /// Whether the backend completed the run successfully.
    public var ok: Bool
    /// Backend that handled the request.
    public var provider: String
    /// Model reported by the backend.
    public var model = ""
    /// Text returned by the backend.
    public var text = ""
    /// Parsed structured answer when one was produced.
    public var data: JSON?
    /// Session identifier for a subsequent turn.
    public var sessionId: String?
    /// Provider usage counters, including earlier attempts when recorded.
    public var usage: JSON = [:]
    /// Errors from earlier attempts repeated by the retry wrapper.
    public var retries: [String] = []
    /// Tool calls observed in the stream, with name, start time, end time and error.
    public var tools: [JSON] = []
    /// Estimated cost in US dollars, when available.
    public var costUsd: Double?
    /// Elapsed runtime in seconds.
    public var durationS: Double = 0
    /// Whether a provider usage limit prevented completion.
    public var throttled = false
    /// Reported quota reset time in Unix seconds.
    public var resetsAt: Double?
    /// Whether the provider requires a new login.
    public var needsAuth = false
    /// Explanation of an unsuccessful run.
    public var error = ""

    /// Records the initial status and identity of the responding provider.
    public init(ok: Bool, provider: String, model: String = "", sessionId: String? = nil) {
        self.ok = ok
        self.provider = provider
        self.model = model
        self.sessionId = sessionId
    }
}

/// Executes a complete agent turn through a provider backend.
public protocol AgentBackend: Sendable {
    /// Identifier used for settings, usage and tracing.
    var name: String { get }
    /// Runs the specification and reports a session identifier through the optional callback.
    func run(_ spec: RunSpec, onSession: (@Sendable (String) -> Void)?) async throws -> RunResult
}

/// Synchronous tier: CLI backends block their thread for a whole turn, so they run on plain threads or via Blocking.run.
public protocol SyncAgentBackend: AgentBackend {
    /// Runs on the caller's thread and reports a session identifier as it becomes available.
    func run(_ spec: RunSpec, onSession: (@Sendable (String) -> Void)?) throws -> RunResult
}
