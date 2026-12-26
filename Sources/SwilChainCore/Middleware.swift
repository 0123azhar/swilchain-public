// Middleware: hooks an agent runs around each model call and each tool call, and when a model call fails. Middleware observes
// (logging, metrics), changes what passes through (a request's settings, a tool's arguments or answer) and retries failed model
// calls. Guardrails run after middleware on tool calls and answers, so a guardrail always has the last word. Hooks run in the
// order listed; a hook that throws fails the turn.
import Foundation
@preconcurrency import os

/// What an agent does after a model call fails.
public enum ErrorRecovery: Sendable, Equatable {
    /// Fail the turn with the error.
    case fail
    /// Call the model again with the same request after the delay.
    case retry(after: Duration)
}

/// Hooks an agent runs around its model calls and tool calls.
///
/// Every hook has a default that changes nothing, so a middleware implements only the hooks it needs. An agent runs its
/// middleware in the order listed, and each hook sees what the middleware before it returned.
///
/// For each model call the agent runs ``beforeLLM(_:context:)``, calls the model, then runs ``afterLLM(_:context:)``. When the
/// call throws, it tells every middleware through ``onError(_:attempt:context:)``, in order, and the first that does not answer
/// ``ErrorRecovery/fail`` decides. A cancelled turn is never retried and throws `CancellationError`. For each tool call the agent runs
/// ``beforeTool(_:context:)``, the guardrails on the call, the tool, ``afterTool(_:result:context:)``, then the guardrails on the
/// answer.
///
/// ```swift
/// let agent = try await ToolAgent(name: "helper", llm: claude) {
///     Instructions("Answer briefly.")
///     RetryPolicy(maxAttempts: 4)
///     LoggingMiddleware()
///     Hooks(afterTool: { call, result, _ in
///         metrics.count(call.name)
///         return result
///     })
/// }
/// ```
public protocol AgentMiddleware: Sendable {
    /// The request sent to the model. Runs once per model call, before any retry.
    func beforeLLM(_ request: CompletionRequest, context: AgentContext) async throws -> CompletionRequest
    /// The completion the agent acts on: its text answers, its tool calls run. A refusal fails the turn, unless a hook writes another
    /// text, which is then the answer. So a hook that edits every text leaves one with the stop reason `refusal` as it is.
    func afterLLM(_ completion: Completion, context: AgentContext) async throws -> Completion
    /// The tool call that runs. The call keeps the model's id whatever this returns.
    func beforeTool(_ call: ToolCall, context: AgentContext) async throws -> ToolCall
    /// The tool's answer as the model reads it, before the guardrails check it. A call that a guardrail blocked never ran and
    /// does not come here.
    func afterTool(_ call: ToolCall, result: String, context: AgentContext) async throws -> String
    /// Decides what happens after model call `attempt` (from 1) throws `error`.
    func onError(_ error: any Error, attempt: Int, context: AgentContext) async -> ErrorRecovery
    /// Decides whether a tool request whose attempt threw ``RetryableToolError`` runs again. The first middleware that does not
    /// answer ``ToolRetryDecision/pass`` decides, but one that declines because it does not list the tool
    /// (``ToolRetryDecision/Reason/notListed``) leaves the decision to those after it; see ``ToolRetryPolicy``.
    func onToolFailure(_ failure: ToolFailure, context: AgentContext) async -> ToolRetryDecision
}

extension AgentMiddleware {
    /// Sends the request unchanged.
    public func beforeLLM(_ request: CompletionRequest, context: AgentContext) async throws -> CompletionRequest { request }
    /// Keeps the completion unchanged.
    public func afterLLM(_ completion: Completion, context: AgentContext) async throws -> Completion { completion }
    /// Runs the call unchanged.
    public func beforeTool(_ call: ToolCall, context: AgentContext) async throws -> ToolCall { call }
    /// Keeps the answer unchanged.
    public func afterTool(_ call: ToolCall, result: String, context: AgentContext) async throws -> String { result }
    /// Fails the turn.
    public func onError(_ error: any Error, attempt: Int, context: AgentContext) async -> ErrorRecovery { .fail }
    /// No opinion.
    public func onToolFailure(_ failure: ToolFailure, context: AgentContext) async -> ToolRetryDecision { .pass }
}

/// Middleware made of closures. A hook left nil changes nothing.
public struct Hooks: AgentMiddleware {
    let beforeLLM: (@Sendable (CompletionRequest, AgentContext) async throws -> CompletionRequest)?
    let afterLLM: (@Sendable (Completion, AgentContext) async throws -> Completion)?
    let beforeTool: (@Sendable (ToolCall, AgentContext) async throws -> ToolCall)?
    let afterTool: (@Sendable (ToolCall, String, AgentContext) async throws -> String)?
    let onError: (@Sendable (any Error, Int, AgentContext) async -> ErrorRecovery)?

    /// Runs the given closures as the hooks of the same names.
    public init(beforeLLM: (@Sendable (CompletionRequest, AgentContext) async throws -> CompletionRequest)? = nil,
                afterLLM: (@Sendable (Completion, AgentContext) async throws -> Completion)? = nil,
                beforeTool: (@Sendable (ToolCall, AgentContext) async throws -> ToolCall)? = nil,
                afterTool: (@Sendable (ToolCall, String, AgentContext) async throws -> String)? = nil,
                onError: (@Sendable (any Error, Int, AgentContext) async -> ErrorRecovery)? = nil) {
        self.beforeLLM = beforeLLM
        self.afterLLM = afterLLM
        self.beforeTool = beforeTool
        self.afterTool = afterTool
        self.onError = onError
    }

    public func beforeLLM(_ request: CompletionRequest, context: AgentContext) async throws -> CompletionRequest {
        try await beforeLLM?(request, context) ?? request
    }
    public func afterLLM(_ completion: Completion, context: AgentContext) async throws -> Completion {
        try await afterLLM?(completion, context) ?? completion
    }
    public func beforeTool(_ call: ToolCall, context: AgentContext) async throws -> ToolCall { try await beforeTool?(call, context) ?? call }
    public func afterTool(_ call: ToolCall, result: String, context: AgentContext) async throws -> String {
        try await afterTool?(call, result, context) ?? result
    }
    public func onError(_ error: any Error, attempt: Int, context: AgentContext) async -> ErrorRecovery {
        await onError?(error, attempt, context) ?? .fail
    }
}

/// Retries a failed model call with exponential backoff: the first retry waits `initialDelay`, each later one twice as long, up
/// to `maxDelay`. A provider that says how long to wait is given that time, up to a minute; when it asks for more, the turn fails at
/// once. A turn makes at most `maxAttempts` calls for one step; the last error then fails it.
public struct RetryPolicy: AgentMiddleware {
    /// Model calls per step, the first included.
    public let maxAttempts: Int
    /// Wait before the first retry, and the most any retry waits.
    public let initialDelay: Duration, maxDelay: Duration
    let retryable: @Sendable (any Error) -> Bool

    /// Retries errors for which `retryIf` is true, by default those ``isTransient(_:)`` accepts.
    public init(maxAttempts: Int = 3, initialDelay: Duration = .milliseconds(500), maxDelay: Duration = .seconds(8),
                retryIf: @escaping @Sendable (any Error) -> Bool = RetryPolicy.isTransient) {
        self.maxAttempts = max(1, maxAttempts)
        self.initialDelay = initialDelay
        self.maxDelay = max(initialDelay, maxDelay)
        retryable = retryIf
    }

    public func onError(_ error: any Error, attempt: Int, context: AgentContext) async -> ErrorRecovery {
        guard attempt < maxAttempts, retryable(error) else { return .fail }
        let delay = min(initialDelay * (1 << min(attempt - 1, 30)), maxDelay)
        guard case .transport(let message)? = error as? SwilError, let r = message.range(of: #"\(retry after \d{1,9} s\)$"#, options: .regularExpression),
              let asked = Int(message[r].filter(\.isNumber)) else { return .retry(after: delay) }
        return asked > Self.longestWait ? .fail : .retry(after: max(delay, .seconds(asked)))
    }

    /// The most seconds that a turn waits because the provider asks for it. A try before that time would only fail again.
    static let longestWait = 60

    /// True for a transport failure that may pass on a later try: a dropped connection, a broken stream, or an HTTP status of
    /// 408, 409, 429 or 5xx. Other HTTP 4xx answers (a bad key, a malformed request) and all other errors fail again, and so does a
    /// 429 that says that the account's money is used up.
    public static func isTransient(_ error: any Error) -> Bool {
        guard case .transport(let message)? = error as? SwilError else { return false }
        if message.contains("enforced_spend_limit_reached") || message.contains("insufficient_quota") { return false }
        guard let r = message.range(of: #"HTTP \d{3}"#, options: .regularExpression), let code = Int(message[r].suffix(3)) else { return true }
        return code == 408 || code == 409 || code == 429 || code >= 500
    }
}

/// Logs each model call, tool call and model failure to the unified log (Console, or
/// `log stream --level debug --predicate 'subsystem == "SwilChain"'`).
///
/// Agent and tool names, counts and token usage are logged public. Arguments, answers and error texts are logged private, so
/// the system redacts them unless private data logging is enabled.
public struct LoggingMiddleware: AgentMiddleware {
    /// Where entries go.
    public let logger: Logger
    /// Logs to `logger`.
    public init(logger: Logger = Logger(subsystem: "SwilChain", category: "agent")) { self.logger = logger }

    public func beforeLLM(_ request: CompletionRequest, context: AgentContext) async throws -> CompletionRequest {
        logger.debug("\(context.agent, privacy: .public) calls the model: \(request.messages.count) messages, \(request.tools.count) tools")
        return request
    }

    public func afterLLM(_ completion: Completion, context: AgentContext) async throws -> Completion {
        let u = completion.usage
        logger.info("""
            \(context.agent, privacy: .public) model \(completion.model, privacy: .public) answered (\(String(describing: completion.stopReason), privacy: .public)): \
            \(completion.message.toolCalls.count) tool calls, in=\(u.input) cached=\(u.cached) out=\(u.output)
            """)
        return completion
    }

    public func beforeTool(_ call: ToolCall, context: AgentContext) async throws -> ToolCall {
        logger.info("\(context.agent, privacy: .public) calls \(call.name, privacy: .public) \(call.arguments.dump(), privacy: .private)")
        return call
    }

    public func afterTool(_ call: ToolCall, result: String, context: AgentContext) async throws -> String {
        let head = result.prefix { $0 != "\n" }
        if result.hasPrefix("FAIL:") { logger.error("\(context.agent, privacy: .public) \(call.name, privacy: .public) failed: \(head, privacy: .private)") }
        else { logger.debug("\(context.agent, privacy: .public) \(call.name, privacy: .public) answered: \(head, privacy: .private)") }
        return result
    }

    public func onError(_ error: any Error, attempt: Int, context: AgentContext) async -> ErrorRecovery {
        logger.error("\(context.agent, privacy: .public) model call \(attempt) failed: \(String(describing: error), privacy: .private)")
        return .fail
    }
}

/// Runs an agent's middleware in order, for agents in other modules (ToolAgent).
@_spi(Internal) public enum Middlewares: Sendable {
    /// The request after every ``AgentMiddleware/beforeLLM(_:context:)``.
    public static func request(_ middleware: [any AgentMiddleware], _ request: CompletionRequest, context: AgentContext) async throws -> CompletionRequest {
        var r = request
        for m in middleware { r = try await m.beforeLLM(r, context: context) }
        return r
    }

    /// The completion after every ``AgentMiddleware/afterLLM(_:context:)``.
    public static func completion(_ middleware: [any AgentMiddleware], _ completion: Completion, context: AgentContext) async throws -> Completion {
        var c = completion
        for m in middleware { c = try await m.afterLLM(c, context: context) }
        return c
    }

    /// The call after every ``AgentMiddleware/beforeTool(_:context:)``, with the model's id.
    public static func toolCall(_ middleware: [any AgentMiddleware], _ call: ToolCall, context: AgentContext) async throws -> ToolCall {
        var c = call
        for m in middleware { c = try await m.beforeTool(c, context: context) }
        c.id = call.id
        return c
    }

    /// The answer after every ``AgentMiddleware/afterTool(_:result:context:)``.
    public static func toolResult(_ middleware: [any AgentMiddleware], _ call: ToolCall, _ result: String, context: AgentContext) async throws -> String {
        var s = result
        for m in middleware { s = try await m.afterTool(call, result: s, context: context) }
        return s
    }

    /// Asks every middleware, so each one sees the failure; the first decision other than ``ErrorRecovery/fail`` wins. Always
    /// `fail`, without asking, for a cancelled task or a `CancellationError`.
    public static func recovery(_ middleware: [any AgentMiddleware], _ error: any Error, attempt: Int, context: AgentContext) async -> ErrorRecovery {
        if error is CancellationError || Task.isCancelled { return .fail }
        var decision = ErrorRecovery.fail
        for m in middleware {
            let r = await m.onError(error, attempt: attempt, context: context)
            if decision == .fail { decision = r }
        }
        return decision
    }
}
