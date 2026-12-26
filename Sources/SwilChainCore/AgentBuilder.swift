// The declarative agent API. An @AgentBuilder closure lists components; each one adds to one AgentConfiguration, in order,
// and an agent type builds itself from the result (ToolAgent in SwilChainAgents). Core holds the protocol, the builder and the
// components made of Core types; other modules add their own: SubAgent (SwilChainAgents), MCPServer (SwilChainMCP),
// RemoteAgent (SwilChainA2A), and a ToolRegistry is a component (SwilChainTools). Tools, guardrails and middleware may be listed directly. A component may do async work while the
// agent is built (MCPServer starts its server and lists its tools), so building throws instead of failing on the first turn.
import Foundation

/// Everything an agent is built from, as its components contributed it.
///
/// Components add to the configuration in the order they are listed. Lists (``instructions``, ``tools``) grow; a setting that
/// is `nil` keeps the agent's default, and a later component's value replaces an earlier one. An agent takes one
/// ``Retrieval``, one ``Recall``, one ``History`` and one ``Tracing``; a second one is an error when the agent is built.
public struct AgentConfiguration: Sendable {
    /// System instructions, joined with blank lines in the order given.
    public var instructions: [String] = []
    /// Tools offered to the model, in order. Names must be unique; ``validate()`` checks them.
    public var tools: [any Tool] = []
    /// Provider model override; nil uses the model's own.
    public var model: String?
    /// Provider-specific reasoning effort.
    public var effort: String?
    /// Maximum output tokens requested per model call.
    public var maxTokens: Int?
    /// Sampling temperature for providers that support it.
    public var temperature: Double?
    /// Model calls per turn before the turn fails.
    public var maxSteps: Int?
    /// Tool results longer than this are cut before the model sees them.
    public var toolResultChars: Int?
    /// Tool calls from one model reply that run at the same time.
    public var parallelToolCalls: Int?
    /// Checks on the turn's input, tool calls, tool answers and output, run in order.
    public var guardrails: [any Guardrail] = []
    /// Hooks around each model call and tool call, run in order.
    public var middleware: [any AgentMiddleware] = []
    /// Long-term memory recalled into each turn.
    public var recall: Recall?
    /// Passages retrieved into each turn.
    public var retrieval: Retrieval?
    /// Per-thread conversation history.
    public var conversation: (any ConversationMemory)?
    /// Records a span for each turn, model call and tool call.
    public var tracer: (any Tracer)?

    /// An empty configuration: no instructions or tools, every setting at the agent's default.
    public init() {}

    /// Applies `components` to an empty configuration and validates the result. The closure runs where the caller is, for instance on the main
    /// actor, so it can use what belongs there.
    public static func build(isolation: isolated (any Actor)? = #isolation,
                             @AgentBuilder _ components: () throws -> AgentComponents) async throws -> AgentConfiguration {
        var configuration = AgentConfiguration()
        try await components().apply(to: &configuration)
        try configuration.validate()
        return configuration
    }

    /// Throws when a tool has no name or two tools share one. Models reject such tool lists, and the agent could not tell the
    /// tools apart. Give an ``AgentComponent`` that adds many tools a prefix to keep its names apart.
    public func validate() throws {
        if tools.contains(where: { $0.name.isEmpty }) { throw SwilError.value("a tool has an empty name") }
        var seen = Set<String>(), repeated: [String] = []
        for t in tools where !seen.insert(t.name).inserted && !repeated.contains(t.name) { repeated.append(t.name) }
        if !repeated.isEmpty { throw SwilError.value("duplicate tool names: " + repeated.joined(separator: ", ")) }
    }
}

/// One part of a declarative agent: instructions, tools, knowledge or settings.
///
/// A primitive component implements ``apply(to:)``. A composite component implements ``body`` instead, listing other
/// components, the way a SwiftUI view lists views:
///
/// ```swift
/// struct ResearchKit: AgentComponent {
///     let index: any Retriever
///     var body: some AgentComponent {
///         Instructions("Cite every source you use as [n].")
///         Retrieval(index, scopes: ["papers"])
///     }
/// }
/// ```
public protocol AgentComponent: Sendable {
    /// The type of the components this one is made of; `Never` for a primitive component.
    associatedtype Body: AgentComponent = Never
    /// The components this one is made of. A primitive component does not implement it.
    @AgentBuilder var body: Body { get }
    /// Adds this component's contribution to the configuration. Throws when the component cannot be used (a server that does
    /// not start, a second ``Retrieval``), which fails building the agent.
    func apply(to configuration: inout AgentConfiguration) async throws
}

extension AgentComponent {
    /// Applies ``body``.
    public func apply(to configuration: inout AgentConfiguration) async throws { try await body.apply(to: &configuration) }
}

extension AgentComponent where Body == Never {
    /// A primitive component has no body; it implements ``apply(to:)``.
    public var body: Never { fatalError("\(Self.self) implements neither body nor apply(to:)") }
}

extension Never: AgentComponent {
    /// Never called: there is no value of `Never`.
    public func apply(to configuration: inout AgentConfiguration) async throws {}
}

/// The components listed in one ``AgentBuilder`` closure, applied in order.
public struct AgentComponents: AgentComponent {
    /// The listed components.
    public let components: [any AgentComponent]
    /// Groups components so that they apply as one.
    public init(_ components: [any AgentComponent]) { self.components = components }

    public func apply(to configuration: inout AgentConfiguration) async throws {
        for c in components { try await c.apply(to: &configuration) }
    }
}

/// Collects an agent's components. Any ``Tool``, ``Guardrail`` or ``AgentMiddleware`` value, or an array of them, may be listed directly. `if`, `if let`,
/// `switch`, `for` and `if #available` work as in any Swift block.
@resultBuilder
public enum AgentBuilder {
    /// A component as listed.
    public static func buildExpression(_ component: some AgentComponent) -> [any AgentComponent] { [component] }
    /// A tool, offered to the model.
    public static func buildExpression(_ tool: some Tool) -> [any AgentComponent] { [ToolComponent(tool: tool)] }
    /// Tools, offered to the model in order.
    public static func buildExpression(_ tools: [any Tool]) -> [any AgentComponent] { tools.map { ToolComponent(tool: $0) } }
    /// A guardrail, run after those listed before it.
    public static func buildExpression(_ guardrail: some Guardrail) -> [any AgentComponent] { [GuardrailComponent(guardrail: guardrail)] }
    /// Guardrails, run in order.
    public static func buildExpression(_ guardrails: [any Guardrail]) -> [any AgentComponent] { guardrails.map { GuardrailComponent(guardrail: $0) } }
    /// Middleware, run after the middleware listed before it.
    public static func buildExpression(_ middleware: some AgentMiddleware) -> [any AgentComponent] { [MiddlewareComponent(middleware: middleware)] }
    /// Middleware, run in order.
    public static func buildExpression(_ middleware: [any AgentMiddleware]) -> [any AgentComponent] { middleware.map { MiddlewareComponent(middleware: $0) } }
    /// The statements of a block, in order.
    public static func buildBlock(_ parts: [any AgentComponent]...) -> [any AgentComponent] { parts.flatMap { $0 } }
    /// An `if` without an `else`: nothing when the condition is false.
    public static func buildOptional(_ part: [any AgentComponent]?) -> [any AgentComponent] { part ?? [] }
    /// The first branch of an `if`/`else` or `switch`.
    public static func buildEither(first part: [any AgentComponent]) -> [any AgentComponent] { part }
    /// The second branch of an `if`/`else` or `switch`.
    public static func buildEither(second part: [any AgentComponent]) -> [any AgentComponent] { part }
    /// The iterations of a `for` loop, in order.
    public static func buildArray(_ parts: [[any AgentComponent]]) -> [any AgentComponent] { parts.flatMap { $0 } }
    /// The body of an `if #available` block.
    public static func buildLimitedAvailability(_ part: [any AgentComponent]) -> [any AgentComponent] { part }
    /// The block's components as one group.
    public static func buildFinalResult(_ parts: [any AgentComponent]) -> AgentComponents { AgentComponents(parts) }
}

/// A tool listed directly in an ``AgentBuilder`` closure.
struct ToolComponent: AgentComponent {
    let tool: any Tool
    func apply(to configuration: inout AgentConfiguration) async throws { configuration.tools.append(tool) }
}

/// A guardrail listed directly in an ``AgentBuilder`` closure.
struct GuardrailComponent: AgentComponent {
    let guardrail: any Guardrail
    func apply(to configuration: inout AgentConfiguration) async throws { configuration.guardrails.append(guardrail) }
}

/// Middleware listed directly in an ``AgentBuilder`` closure.
struct MiddlewareComponent: AgentComponent {
    let middleware: any AgentMiddleware
    func apply(to configuration: inout AgentConfiguration) async throws { configuration.middleware.append(middleware) }
}

/// System instructions for the model. Several are joined with blank lines in the order listed; empty text adds nothing.
///
/// In a file that also imports FoundationModels, write `SwilChainCore.Instructions`.
public struct Instructions: AgentComponent {
    /// The instruction text.
    public let text: String
    /// Adds `text` to the agent's system instructions.
    public init(_ text: String) { self.text = text }

    public func apply(to configuration: inout AgentConfiguration) async throws {
        if !text.isEmpty { configuration.instructions.append(text) }
    }
}

/// Generation settings for each model call. A nil value leaves the current setting.
public struct ModelSettings: AgentComponent {
    /// Model, reasoning effort, output token limit and temperature to use.
    public let model: String?, effort: String?, maxTokens: Int?, temperature: Double?
    /// Overrides the given settings; omitted ones stay as they are.
    public init(model: String? = nil, effort: String? = nil, maxTokens: Int? = nil, temperature: Double? = nil) {
        self.model = model
        self.effort = effort
        self.maxTokens = maxTokens
        self.temperature = temperature
    }

    public func apply(to configuration: inout AgentConfiguration) async throws {
        if let v = model { configuration.model = v }
        if let v = effort { configuration.effort = v }
        if let v = maxTokens { configuration.maxTokens = v }
        if let v = temperature { configuration.temperature = v }
    }
}

/// Bounds on one turn. A nil value leaves the current bound.
public struct Limits: AgentComponent {
    /// Model calls per turn, the characters of a tool result the model sees, and the tool calls of one model reply that run
    /// at the same time.
    public let maxSteps: Int?, toolResultChars: Int?, parallelToolCalls: Int?
    /// Sets the given bounds; omitted ones stay as they are.
    public init(maxSteps: Int? = nil, toolResultChars: Int? = nil, parallelToolCalls: Int? = nil) {
        self.maxSteps = maxSteps
        self.toolResultChars = toolResultChars
        self.parallelToolCalls = parallelToolCalls
    }

    public func apply(to configuration: inout AgentConfiguration) async throws {
        if let v = maxSteps { configuration.maxSteps = max(1, v) }
        if let v = toolResultChars { configuration.toolResultChars = max(0, v) }
        if let v = parallelToolCalls { configuration.parallelToolCalls = max(1, v) }
    }
}

/// Passages retrieved for each turn's input and given to the model as cited, untrusted reference data.
public struct Retrieval: AgentComponent {
    /// The index searched each turn.
    public let retriever: any Retriever
    /// Scopes searched, the number of passages, and the characters kept from each.
    public let scopes: [String], k: Int, passageChars: Int
    /// Searches `scopes` of `retriever` for the top `k` passages, each cut to `passageChars`.
    public init(_ retriever: any Retriever, scopes: [String] = ["shared"], k: Int = 5, passageChars: Int = 1200) {
        self.retriever = retriever
        self.scopes = scopes
        self.k = max(0, k)
        self.passageChars = max(0, passageChars)
    }

    public func apply(to configuration: inout AgentConfiguration) async throws {
        guard configuration.retrieval == nil else { throw SwilError.value("an agent takes one Retrieval") }
        configuration.retrieval = self
    }
}

/// Long-term memory recalled for each turn's input. The agent only recalls; what is worth remembering is the caller's
/// decision (``Memory/remember(_:)``).
public struct Recall: AgentComponent {
    /// The memory recalled from.
    public let memory: any Memory
    /// The scope recalled, the number of items, and the characters shared by all of them.
    public let scope: String, k: Int, maxChars: Int
    /// Recalls at most `k` items and `maxChars` characters from `scope`.
    public init(_ memory: any Memory, scope: String = "shared", k: Int = 5, maxChars: Int = 4000) {
        self.memory = memory
        self.scope = scope
        self.k = max(0, k)
        self.maxChars = max(0, maxChars)
    }

    public func apply(to configuration: inout AgentConfiguration) async throws {
        guard configuration.recall == nil else { throw SwilError.value("an agent takes one Recall") }
        configuration.recall = self
    }
}

/// Conversation history replayed in each turn and appended after it, by the input's thread.
public struct History: AgentComponent {
    /// The store that keeps each thread's turns.
    public let memory: any ConversationMemory
    /// Keeps the agent's conversations in `memory`.
    public init(_ memory: any ConversationMemory) { self.memory = memory }

    public func apply(to configuration: inout AgentConfiguration) async throws {
        guard configuration.conversation == nil else { throw SwilError.value("an agent takes one History") }
        configuration.conversation = memory
    }
}

/// Records the agent's turns, model calls and tool calls as spans (kinds `agent`, `llm` and `tool`).
public struct Tracing: AgentComponent {
    /// The tracer that records spans.
    public let tracer: any Tracer
    /// Records spans with `tracer`.
    public init(_ tracer: any Tracer) { self.tracer = tracer }

    public func apply(to configuration: inout AgentConfiguration) async throws {
        guard configuration.tracer == nil else { throw SwilError.value("an agent takes one Tracing") }
        configuration.tracer = tracer
    }
}

/// The agent turn that the current task runs in. ``current`` is set by agents that call tools (ToolAgent), so an async tool
/// can see which agent and conversation called it and how deeply agents are nested. Synchronous tools run on a queue, outside
/// the task, and see nil.
public struct AgentContext: Sendable, Equatable {
    /// Name of the agent whose turn this is.
    public var agent: String
    /// The turn's conversation thread.
    public var thread: String
    /// 1 for a top-level turn, 2 for a turn of an agent that another agent's tool called, and so on.
    public var depth: Int

    /// Describes one agent turn.
    public init(agent: String, thread: String, depth: Int) {
        self.agent = agent
        self.thread = thread
        self.depth = depth
    }

    /// The innermost agent turn, inherited by child tasks; nil outside an agent.
    public static let current = TaskLocal<AgentContext?>(wrappedValue: nil)
}
