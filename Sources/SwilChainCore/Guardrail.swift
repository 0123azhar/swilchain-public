// Guardrails: checks an agent runs on what enters and leaves a turn. A guardrail sees the user's input, each tool call before
// it runs, each tool answer before the model reads it, and the final answer before it is returned or remembered. It allows,
// rewrites or blocks. A blocked input or answer ends the turn with GuardrailBlocked; a blocked tool call or tool answer becomes
// the tool's FAIL answer, so the model can change course. A guardrail that throws fails the turn: guardrails fail closed.
import Foundation

/// The point in a turn at which a guardrail is checked.
public enum GuardrailStage: String, Sendable, CaseIterable {
    /// The user's input, before the model sees it.
    case input
    /// A tool call the model requested, before the tool runs.
    case toolCall = "tool call"
    /// A tool's answer, before the model sees it.
    case toolResult = "tool result"
    /// The agent's answer, before it is returned or remembered.
    case output
}

/// What a guardrail is asked to check.
public enum GuardrailCheck: Sendable {
    /// The user's input text, or the data that came with it as JSON text: each is a check of its own.
    case input(String)
    /// A tool call the model requested.
    case toolCall(ToolCall)
    /// A tool's answer, already cut to the agent's tool-result limit.
    case toolResult(ToolCall, String)
    /// The agent's answer.
    case output(String)

    /// The stage this check belongs to.
    public var stage: GuardrailStage {
        switch self {
        case .input: .input
        case .toolCall: .toolCall
        case .toolResult: .toolResult
        case .output: .output
        }
    }

    /// The checked text: the input, the tool answer or the agent's answer; the call's JSON arguments for a tool call.
    public var text: String {
        switch self {
        case .input(let s), .output(let s), .toolResult(_, let s): s
        case .toolCall(let c): c.arguments.readable()
        }
    }
}

/// A guardrail's decision.
public enum GuardrailVerdict: Sendable, Equatable {
    /// Let the checked content through unchanged.
    case allow
    /// Use this text instead of the checked text. For a tool call the tool does not run and the model sees this text as its
    /// answer.
    case rewrite(String)
    /// Stop the content, for the given reason.
    case block(String)
}

/// A check that an agent runs on its input, its tool calls and answers, and its output.
///
/// An agent runs its guardrails in the order they are listed. Each sees the text as the guardrails before it left it, and the
/// first that blocks decides.
///
/// ```swift
/// let noDeletes = FunctionGuardrail("no-deletes") { check, _ in
///     if case .toolCall(let call) = check, call.name == "delete_file" { return .block("deleting files is not allowed") }
///     return .allow
/// }
/// ```
public protocol Guardrail: Sendable {
    /// Names the guardrail in errors and blocked tool answers.
    var name: String { get }
    /// Decides on one piece of a turn. Throwing fails the turn.
    func check(_ check: GuardrailCheck, context: AgentContext) async throws -> GuardrailVerdict
}

/// A guardrail that blocked a turn's input or answer.
public struct GuardrailBlocked: Error, CustomStringConvertible, Sendable, Equatable {
    /// Name of the guardrail that blocked.
    public var guardrail: String
    /// What it blocked: ``GuardrailStage/input`` or ``GuardrailStage/output``.
    public var stage: GuardrailStage
    /// The guardrail's reason.
    public var reason: String

    /// Describes a block.
    public init(guardrail: String, stage: GuardrailStage, reason: String) {
        self.guardrail = guardrail
        self.stage = stage
        self.reason = reason
    }

    /// "guardrail <name> blocked the <stage>: <reason>".
    public var description: String { "guardrail \(guardrail) blocked the \(stage.rawValue): \(reason)" }
}

/// A closure as a guardrail.
public struct FunctionGuardrail: Guardrail {
    public let name: String
    let run: @Sendable (GuardrailCheck, AgentContext) async throws -> GuardrailVerdict

    /// Checks with `check`, named `name`.
    public init(_ name: String, check: @escaping @Sendable (GuardrailCheck, AgentContext) async throws -> GuardrailVerdict) {
        self.name = name
        run = check
    }

    public func check(_ check: GuardrailCheck, context: AgentContext) async throws -> GuardrailVerdict { try await run(check, context) }
}

/// Replaces secrets (keys, tokens, passwords that ``Redactor`` recognises) with `<redacted>` in the stages given, by default in
/// tool answers and the agent's answer, so a secret a tool reads never reaches the model or the user.
public struct RedactingGuardrail: Guardrail {
    public let name: String
    /// The redactor applied.
    public let redactor: Redactor
    /// The stages redacted; tool calls are never rewritten.
    public let stages: Set<GuardrailStage>

    /// Redacts with `redactor` in `stages`.
    public init(_ name: String = "redact-secrets", redactor: Redactor = .standard, stages: Set<GuardrailStage> = [.toolResult, .output]) {
        self.name = name
        self.redactor = redactor
        self.stages = stages.subtracting([.toolCall])
    }

    public func check(_ check: GuardrailCheck, context: AgentContext) async throws -> GuardrailVerdict {
        guard stages.contains(check.stage) else { return .allow }
        let text = check.text
        return redactor.looksSecret(text) ? .rewrite(redactor.redact(text)) : .allow
    }
}

/// Runs an agent's guardrails in order, for agents in other modules (ToolAgent).
@_spi(Internal) public enum Guardrails: Sendable {
    /// The input after every guardrail, or ``GuardrailBlocked`` from the first that blocks.
    public static func input(_ guardrails: [any Guardrail], _ text: String, context: AgentContext) async throws -> String {
        try await self.text(guardrails, .input, text, context: context)
    }

    /// The answer after every guardrail, or ``GuardrailBlocked`` from the first that blocks.
    public static func output(_ guardrails: [any Guardrail], _ text: String, context: AgentContext) async throws -> String {
        try await self.text(guardrails, .output, text, context: context)
    }

    static func text(_ guardrails: [any Guardrail], _ stage: GuardrailStage, _ text: String, context: AgentContext) async throws -> String {
        var s = text
        for g in guardrails {
            switch try await g.check(stage == .input ? .input(s) : .output(s), context: context) {
            case .allow: continue
            case .rewrite(let r): s = r
            case .block(let why): throw GuardrailBlocked(guardrail: g.name, stage: stage, reason: why)
            }
        }
        return s
    }

    /// For a tool call: nil to run the tool, else the answer the model gets instead (`FAIL: …` when a guardrail blocks).
    public static func toolCall(_ guardrails: [any Guardrail], _ call: ToolCall, context: AgentContext) async throws -> String? {
        try await toolCallDecision(guardrails, call, context: context).answer
    }

    /// A tool's answer after every guardrail; `FAIL: …` when one blocks it.
    public static func toolResult(_ guardrails: [any Guardrail], _ call: ToolCall, _ result: String, context: AgentContext) async throws -> String {
        try await toolResultDecision(guardrails, call, result, context: context).text
    }

    /// What the guardrails decided at one stage of a tool request, and which one decided.
    public struct Decision: Sendable {
        /// `allow`, `block`, `substitute` (a rewrite) or `threw`.
        public var verdict: String
        /// The deciding guardrail's name; nil when every guardrail allowed.
        public var guardrail: String?
        /// For a call: the answer the model gets instead of running the tool. For a result: the text the model reads.
        public var answer: String?
        /// The result text after every guardrail (the result stage only).
        public var text: String { answer ?? "" }
    }

    /// One guardrail's verdict; `onThrow` hears its name if it throws.
    static func checking(_ g: any Guardrail, _ check: GuardrailCheck, context: AgentContext,
                         onThrow: (@Sendable (String) -> Void)?) async throws -> GuardrailVerdict {
        do { return try await g.check(check, context: context) } catch {
            onThrow?(g.name)
            throw error
        }
    }

    /// The tool-call stage: ``Decision/answer`` is nil to run the tool. `onThrow` hears the name of a guardrail that throws,
    /// before its error propagates unchanged.
    public static func toolCallDecision(_ guardrails: [any Guardrail], _ call: ToolCall, context: AgentContext,
                                        onThrow: (@Sendable (String) -> Void)? = nil) async throws -> Decision {
        for g in guardrails {
            switch try await checking(g, .toolCall(call), context: context, onThrow: onThrow) {
            case .allow: continue
            case .rewrite(let r): return Decision(verdict: "substitute", guardrail: g.name, answer: r)
            case .block(let why):
                return Decision(verdict: "block", guardrail: g.name, answer: ToolDispatch.fmt(false, "guardrail \(g.name) blocked \(call.name): \(why)"))
            }
        }
        return Decision(verdict: "allow", guardrail: nil, answer: nil)
    }

    /// The tool-result stage: ``Decision/text`` is what the model reads. The deciding guardrail is the first that rewrote or blocked.
    public static func toolResultDecision(_ guardrails: [any Guardrail], _ call: ToolCall, _ result: String, context: AgentContext,
                                          onThrow: (@Sendable (String) -> Void)? = nil) async throws -> Decision {
        var s = result, decided: Decision?
        for g in guardrails {
            switch try await checking(g, .toolResult(call, s), context: context, onThrow: onThrow) {
            case .allow: continue
            case .rewrite(let r):
                s = r
                if decided == nil { decided = Decision(verdict: "substitute", guardrail: g.name, answer: nil) }
            case .block(let why):
                let text = ToolDispatch.fmt(false, "guardrail \(g.name) withheld the answer of \(call.name): \(why)")
                return Decision(verdict: "block", guardrail: g.name, answer: text)
            }
        }
        var d = decided ?? Decision(verdict: "allow", guardrail: nil, answer: nil)
        d.answer = s
        return d
    }
}
