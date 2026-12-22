// Tool retry: an opt-in, bounded second try of the same logical tool request. Only a tool that throws RetryableToolError is
// eligible, and only when a middleware (ToolRetryPolicy) lists it. Each attempt is a separate entry into the tool body; the hooks
// around a request (beforeTool, call guardrails, afterTool, result guardrails) run once per request, not per attempt. A
// declined or exhausted retry answers the model exactly as before: "FAIL: <error>".
import Foundation

/// A tool failure that may pass if the same request runs again (a busy log, a lock held by another process).
///
/// A tool throws it to make the failure eligible for ``ToolRetryPolicy``. Without a policy the model reads
/// `FAIL: <message>`, as for any other thrown error.
public struct RetryableToolError: Error, CustomStringConvertible, Sendable, Equatable {
    /// What failed, as the model reads it after `FAIL: `.
    public var message: String
    /// Describes a failure worth retrying.
    public init(_ message: String) { self.message = message }
    /// The message itself, so the model-facing answer is `FAIL: <message>`.
    public var description: String { message }
}

/// One failed attempt of a tool request, as a middleware sees it in ``AgentMiddleware/onToolFailure(_:context:)``.
public struct ToolFailure: Sendable {
    /// The call as it ran (after `beforeTool`).
    public var call: ToolCall
    /// What the tool threw.
    public var error: any Error
    /// The attempt that failed, from 1.
    public var attempt: Int
    /// The tool's declared hints; `readOnly` gates ``ToolRetryPolicy``.
    public var hints: ToolHints

    /// Describes a failed attempt.
    public init(call: ToolCall, error: any Error, attempt: Int, hints: ToolHints) {
        self.call = call
        self.error = error
        self.attempt = attempt
        self.hints = hints
    }
}

/// A middleware's answer to a retryable tool failure. A struct, not an enum, so new answers never break a client.
public struct ToolRetryDecision: Sendable, Equatable {
    /// Why a retry was declined, or why the agent overrode a request to retry. Stable codes, safe to export.
    public struct Reason: RawRepresentable, Sendable, Hashable, Codable, CustomStringConvertible {
        public let rawValue: String
        /// Creates a reason from its stable code.
        public init(rawValue: String) { self.rawValue = rawValue }
        public var description: String { rawValue }
        /// A retry was granted.
        public static let eligible = Reason(rawValue: "eligible")
        /// The policy does not list this tool.
        public static let notListed = Reason(rawValue: "notListed")
        /// The policy requires a read-only tool and this one is not declared read-only.
        public static let notReadOnly = Reason(rawValue: "notReadOnly")
        /// The attempts allowed for the request are used up.
        public static let budgetExhausted = Reason(rawValue: "budgetExhausted")
        /// No middleware had an opinion.
        public static let noPolicy = Reason(rawValue: "noPolicy")
        /// The agent's own ceiling of ``ToolRetryDecision/agentCeiling`` attempts was reached.
        public static let agentCeiling = Reason(rawValue: "agentCeiling")
        /// The turn was cancelled.
        public static let cancelled = Reason(rawValue: "cancelled")
        /// The reasons this version defines. A capture exports any other reason as `custom` unless it is declared safe.
        public static let builtIn: Set<Reason> = [.eligible, .notListed, .notReadOnly, .budgetExhausted, .noPolicy, .agentCeiling, .cancelled]
    }

    /// Whether the request runs again.
    public var retry: Bool
    /// Wait before the next attempt.
    public var delay: Duration
    /// Why the request does not run again (``Reason/eligible`` for a retry).
    public var reason: Reason
    /// Attempts the deciding policy allows, the first included, when it has a budget.
    public var budget: Int?
    /// Whether the middleware gave no opinion; the next one is asked.
    public var isPass: Bool

    /// No opinion: ask the next middleware. The default.
    public static let pass = ToolRetryDecision(retry: false, delay: .zero, reason: .noPolicy, budget: nil, isPass: true)
    /// Run the same request again after `after`.
    public static func retry(after: Duration = .zero, budget: Int? = nil) -> ToolRetryDecision {
        ToolRetryDecision(retry: true, delay: after, reason: .eligible, budget: budget, isPass: false)
    }
    /// Do not run it again, for `reason`.
    public static func decline(_ reason: Reason, budget: Int? = nil) -> ToolRetryDecision {
        ToolRetryDecision(retry: false, delay: .zero, reason: reason, budget: budget, isPass: false)
    }

    /// Attempts an agent makes for one tool request at most, whatever a middleware answers.
    public static let agentCeiling = 8
}

/// Retries a tool request whose attempt threw ``RetryableToolError``, for the tools listed only.
///
/// `maxAttempts` counts the first attempt, so 2 allows one retry. With `requireReadOnly` (the default) a listed tool must
/// also declare ``ToolHints/readOnly``: running a tool twice is only safe when running it once changes nothing.
/// Cancellation, blocked or rewritten calls, invalid arguments and plain `FAIL:` answers are never retried.
/// List several policies to give different tools different budgets: each decides about the tools it lists.
///
/// ```swift
/// let agent = ToolAgent(name: "builder", llm: model, tools: [readBuildLog],
///                       middleware: [ToolRetryPolicy(tools: ["read_build_log"], maxAttempts: 2)])
/// ```
public struct ToolRetryPolicy: AgentMiddleware {
    /// Tools the policy may retry.
    public let tools: Set<String>
    /// Attempts per request, the first included.
    public let maxAttempts: Int
    /// Wait before each retry.
    public let delay: Duration
    /// Whether a listed tool must also declare itself read-only.
    public let requireReadOnly: Bool

    /// Retries the listed tools up to `maxAttempts` attempts per request.
    public init(tools: Set<String>, maxAttempts: Int = 2, delay: Duration = .zero, requireReadOnly: Bool = true) {
        self.tools = tools
        self.maxAttempts = max(1, maxAttempts)
        self.delay = delay
        self.requireReadOnly = requireReadOnly
    }

    public func onToolFailure(_ failure: ToolFailure, context: AgentContext) async -> ToolRetryDecision {
        guard tools.contains(failure.call.name) else { return .decline(.notListed) }
        if requireReadOnly, !failure.hints.readOnly { return .decline(.notReadOnly) }
        guard failure.attempt < maxAttempts else { return .decline(.budgetExhausted, budget: maxAttempts) }
        return .retry(after: delay, budget: maxAttempts)
    }
}

/// The decision an agent applies to a retryable tool failure, and who made it.
@_spi(Internal) public struct ToolRetryOutcome: Sendable {
    /// What the deciding middleware answered (``ToolRetryDecision/pass`` when none did).
    public var requested: ToolRetryDecision
    /// What the agent does after its ceiling and cancellation check.
    public var effective: ToolRetryDecision
    /// Type name of the deciding middleware, or nil when none decided.
    public var source: String?
}

extension Middlewares {
    /// Asks every middleware in order; the first answer other than ``ToolRetryDecision/pass`` decides. A policy that does not list the
    /// tool leaves the decision to a later middleware; its reason stands when no other decides. The agent then applies its ceiling
    /// and declines for a cancelled task.
    public static func toolRetry(_ middleware: [any AgentMiddleware], _ failure: ToolFailure, context: AgentContext) async -> ToolRetryOutcome {
        var requested = ToolRetryDecision.pass, source: String?
        for m in middleware {
            let d = await m.onToolFailure(failure, context: context)
            let undecided = requested.isPass || (requested.reason == .notListed && d.reason != .notListed)
            if undecided, !d.isPass { requested = d; source = String(describing: type(of: m)) }
        }
        var effective = requested.isPass ? .decline(.noPolicy) : requested
        if effective.retry, failure.attempt >= ToolRetryDecision.agentCeiling { effective = .decline(.agentCeiling, budget: requested.budget) }
        if effective.retry, Task.isCancelled { effective = .decline(.cancelled, budget: requested.budget) }
        return ToolRetryOutcome(requested: requested, effective: effective, source: source)
    }

    /// ``recovery(_:_:attempt:context:)`` and the type name of the middleware whose answer decided, nil when none did.
    public static func recoveryDecision(_ middleware: [any AgentMiddleware], _ error: any Error, attempt: Int,
                                        context: AgentContext) async -> (ErrorRecovery, source: String?) {
        if error is CancellationError || Task.isCancelled { return (.fail, nil) }
        var decision = ErrorRecovery.fail, source: String?
        for m in middleware {
            let r = await m.onError(error, attempt: attempt, context: context)
            if decision == .fail, r != .fail { decision = r; source = String(describing: type(of: m)) }
        }
        return (decision, source)
    }
}
