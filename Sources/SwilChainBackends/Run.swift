// One whole headless CLI agent turn (tools, MCP and session resume happen inside the CLI). StudioCore's `Provider` is
// `SyncAgentBackend`. Field meanings in generic terms: `workId` is the run id, `project` the scope, `node` the step, `tier` the cost
// tier and `mcpRole` the tool server the CLI is given. Unknown or missing output is a failed run, never a success.
import Foundation
import os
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
    /// The capture that records this run's attempts and the provider's tool calls; nil records nothing. Not part of any stored
    /// or replayed form of the run.
    public var capture: CaptureScope? = nil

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
    /// Provider usage counters, including earlier attempts when recorded: `input` (without the cached tokens, except from Gemini, which
    /// counts them in), `cached` and `output`.
    public var usage: JSON = [:]
    /// Keys of ``usage`` (`input`, `cached`, `output`) the provider did not report, so a capture shows them as unavailable.
    /// ``usage`` keeps its stored shape (an unreported count reads 0); this is never stored or replayed.
    @_spi(Internal) public var usageUnreported: Set<String> = []
    /// Whether the `input` of ``usage`` counts the cached tokens in. Never stored or replayed.
    @_spi(Internal) public var inputHoldsCached = false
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

extension RunResult {
    /// Sets usage counters in their stored shape (every key, 0 when not reported) and records which ones the provider did not
    /// supply in ``usageUnreported``, so a capture reads them as unavailable.
    mutating func setUsage(input: Int?, cached: Int?, output: Int?) {
        usage = ["input": .int(input ?? 0), "cached": .int(cached ?? 0), "output": .int(output ?? 0)]
        usageUnreported = Set([("input", input), ("cached", cached), ("output", output)].filter { $0.1 == nil }.map(\.0))
    }

    /// The sum of the counts present, nil when none is.
    static func sum(_ counts: Int?...) -> Int? {
        let present = counts.compactMap { $0 }
        return present.isEmpty ? nil : present.reduce(0, +)
    }
}

extension CaptureUsage {
    /// A backend run's usage: a count the run did not report stays unavailable, and a reported zero stays zero. Cached tokens are
    /// part of the input here, whichever way the run counts them.
    @_spi(Internal) public init(_ r: RunResult) {
        func count(_ k: String) -> Int? { r.usageUnreported.contains(k) ? nil : r.usage[k].optInt }
        let cached = count("cached"), input = count("input").map { r.inputHoldsCached ? $0 : $0 + (cached ?? 0) }
        self.init(inputTokens: input, cachedTokens: cached, outputTokens: count("output"), costUsd: r.costUsd)
    }
}

/// Records the tools a provider reports in its stream, paired by the provider's tool id. When the stream names the response
/// that requested a tool (Claude Code's assistant message id), the tool is `issuedBy` that response; otherwise the issuer is
/// recorded as unknown. Ids are kept for the run only.
@_spi(Internal) public final class ProviderToolRecorder: Sendable {
    let scope: CaptureScope
    struct State {
        var open: [String: CaptureEventID] = [:]
        var responses: [String: (event: CaptureEventID, calls: Int)] = [:]
    }
    let state = OSAllocatedUnfairLock(initialState: State())

    /// Nil unless `scope` is an active capture.
    public init?(_ scope: CaptureScope?) {
        guard let scope, scope.session.isActive else { return nil }
        self.scope = scope
    }

    /// The provider started tool `name` with id `id`, requested by the response with id `response` when the stream says so.
    public func started(id: String, name: String, response: String? = nil) {
        let s = scope.session
        var issuer = CaptureLink(.issuedBy, nil)
        if let response, !response.isEmpty {
            let known = state.withLock { st -> (CaptureEventID, Int)? in
                guard let r = st.responses[response] else { return nil }
                st.responses[response]?.calls += 1
                return (r.event, r.calls)
            }
            if let (event, position) = known { issuer = CaptureLink(.issuedBy, event, position: position) } else {
                let e = s.record(.providerResponded, turn: scope.turn, links: scope.parent.map { [CaptureLink(.partOf, $0)] } ?? []) {
                    $0.providerId = s.providerId(response)
                }
                state.withLock { $0.responses[response] = (e, 1) }
                issuer = CaptureLink(.issuedBy, e, position: 0)
            }
        }
        let links = [issuer] + (scope.parent.map { [CaptureLink(.partOf, $0)] } ?? [])
        let e = s.record(.providerToolStarted, turn: scope.turn, links: links) {
            $0.name = s.name(name, "tool")
            $0.providerId = s.providerId(id)
            $0.position = issuer.position
        }
        if !id.isEmpty { state.withLock { $0.open[id] = e } }
    }

    /// The tool with id `id` ended; an id never started is ignored.
    public func ended(id: String, failed: Bool) {
        guard let start = state.withLock({ $0.open.removeValue(forKey: id) }) else { return }
        let s = scope.session
        s.record(.providerToolEnded, turn: scope.turn, links: [CaptureLink(.endOf, start)]) {
            $0.outcome = failed ? .failed : .ok
            $0.providerId = s.providerId(id)
            $0.durationNs = s.since(start)
        }
    }
}
