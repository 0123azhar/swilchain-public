// One model completion, independent of transport.

import Foundation

/// A model's request to invoke a named tool.
public struct ToolCall: Sendable {
    /// Identifier used to associate the result with this call.
    public var id: String
    /// Name of the requested tool.
    public var name: String
    /// Decoded JSON arguments supplied by the model.
    public var arguments: JSON
    /// Describes one requested invocation and its correlation identifier.
    public init(id: String, name: String, arguments: JSON) {
        self.id = id
        self.name = name
        self.arguments = arguments
    }
}

/// A text, image or structured JSON part of a message.
public enum ContentPart: Sendable {
    /// A plain text fragment.
    case text(String)
    /// Image bytes labeled with their media type.
    case image(data: Data, mimeType: String)
    /// Structured data supplied as part of a message.
    case json(JSON)
}

/// An answer in the form in which its provider sent it. Some of it means something only to that provider, such as reasoning that is signed and may be encrypted.
///
/// The adapter that received the answer writes this, and reads it again when the answer goes back as part of a conversation. It uses it only as long as the
/// message still says the same: after a change to the text or the tool calls, the message itself is sent.
public struct ProviderContent: Sendable {
    /// The wire format, such as "anthropic". An adapter for another one ignores the content.
    public let format: String
    /// The parts of the answer, unchanged and in order.
    public let blocks: [JSON]
    /// The text that all of them say together.
    public let text: String
    /// What the adapter itself told the model right before this answer; it stays in the conversation at that place.
    public let asked: String?
    /// Keeps an answer for its provider.
    public init(format: String, blocks: [JSON], text: String, asked: String? = nil) {
        self.format = format
        self.blocks = blocks
        self.text = text
        self.asked = asked
    }
}

/// An ordered collection of content parts from one participant.
public struct Message: Sendable {
    /// The source or purpose of a conversational message.
    public enum Role: String, Sendable {
        /// Instructions that apply to the conversation.
        case system
        /// Input from the person or application asking a question.
        case user
        /// A model response, optionally requesting tools.
        case assistant
        /// The result of a tool invocation.
        case tool
    }
    /// Participant that produced this message.
    public var role: Role
    /// Ordered text, image or structured data parts.
    public var content: [ContentPart]
    /// Tool invocations requested by the assistant.
    public var toolCalls: [ToolCall] = []
    /// The call answered by a tool result message.
    public var toolCallId: String?
    /// In a tool result message: the tool failed, and the content says why.
    public var isError = false
    /// The answer as its provider sent it. Leave it in place when you send an answer back; your own messages have none.
    public var provider: ProviderContent?

    /// Creates a message and optionally associates it with tool invocations or a result.
    public init(role: Role, content: [ContentPart], toolCalls: [ToolCall] = [], toolCallId: String? = nil) {
        self.role = role
        self.content = content
        self.toolCalls = toolCalls
        self.toolCallId = toolCallId
    }
}

/// Model-facing description of an available tool.
public struct ToolSpec: Sendable {
    /// Name the model uses when requesting the tool.
    public var name: String
    /// Explains when and how to use the tool.
    public var description: String
    /// Schema of the JSON arguments accepted by the tool.
    public var inputSchema: JSONSchema
    /// Describes a callable tool to a model.
    public init(name: String, description: String, inputSchema: JSONSchema) {
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
    }
}

/// Controls whether the model may, must or must never request a tool.
public enum ToolChoice: Sendable {
    /// Let the model decide whether to call a tool.
    case auto
    /// Disable tool calls for this request.
    case none
    /// Require a tool invocation.
    case required
    /// Require the tool with the given name.
    case tool(String)
}

/// Conversation, available tools and generation options for one model call.
public struct CompletionRequest: Sendable {
    /// Conversation in chronological order.
    public var messages: [Message]
    /// Tools available during this completion.
    public var tools: [ToolSpec] = []
    /// Tool selection policy for this request.
    public var toolChoice: ToolChoice = .auto
    /// Provider model override.
    public var model: String?
    /// Provider-specific reasoning effort override.
    public var effort: String?
    /// Maximum number of tokens requested in the answer.
    public var maxTokens: Int?
    /// Sampling temperature for providers that support it.
    public var temperature: Double?
    /// Optional schema requested for structured output.
    public var outputSchema: JSONSchema?
    /// Sequences that end text generation.
    public var stop: [String] = []

    /// Creates a request from conversation history and optional generation controls.
    public init(messages: [Message], tools: [ToolSpec] = [], toolChoice: ToolChoice = .auto, model: String? = nil, effort: String? = nil,
                maxTokens: Int? = nil, temperature: Double? = nil, outputSchema: JSONSchema? = nil, stop: [String] = []) {
        self.messages = messages
        self.tools = tools
        self.toolChoice = toolChoice
        self.model = model
        self.effort = effort
        self.maxTokens = maxTokens
        self.temperature = temperature
        self.outputSchema = outputSchema
        self.stop = stop
    }
}

/// Token counts and optional cost for a model completion.
///
/// `cached` is part of `input`, not added to it. ``reported`` says which counts the provider actually reported: a count it
/// left out reads 0 here but means "unavailable", not "zero tokens".
public struct Usage: Sendable {
    /// Input, cached input and generated output token counts.
    public var input = 0, cached = 0, output = 0
    /// Cost in US dollars when pricing or provider billing is available.
    public var costUsd: Double?
    /// The counts the provider reported. Defaults to ``Fields/all``, so existing callers keep their meaning.
    public var reported: Fields = .all
    /// Where ``costUsd`` came from, when known.
    public var costSource: CostSource?

    /// Records token usage and any known cost.
    public init(input: Int = 0, cached: Int = 0, output: Int = 0, costUsd: Double? = nil) {
        self.input = input
        self.cached = cached
        self.output = output
        self.costUsd = costUsd
    }

    /// A set of token counts.
    public struct Fields: OptionSet, Sendable, Hashable {
        public let rawValue: Int
        /// Creates a set from its raw bits.
        public init(rawValue: Int) { self.rawValue = rawValue }
        /// Input tokens, cached ones included.
        public static let input = Fields(rawValue: 1)
        /// Cached input tokens.
        public static let cached = Fields(rawValue: 2)
        /// Generated output tokens.
        public static let output = Fields(rawValue: 4)
        /// Every count.
        public static let all: Fields = [.input, .cached, .output]
    }

    /// Where a cost figure came from.
    public struct CostSource: RawRepresentable, Sendable, Hashable, Codable {
        public let rawValue: String
        /// Creates a source from its stable code.
        public init(rawValue: String) { self.rawValue = rawValue }
        /// The provider billed or reported this amount.
        public static let provider = CostSource(rawValue: "provider")
        /// Computed locally from token counts and a price table.
        public static let estimate = CostSource(rawValue: "estimate")
    }
}

/// The reason the model stopped generating a response.
public enum StopReason: Sendable {
    /// The model finished its answer.
    case endTurn
    /// The model requested one or more tool calls.
    case toolUse
    /// Generation reached the token limit.
    case maxTokens
    /// A configured stop sequence ended generation.
    case stopSequence
    /// The provider declined the request.
    case refusal
    /// A provider-specific reason outside the standard cases.
    case other(String)
}

/// Final assistant message with its model, stop reason and resource usage.
public struct Completion: Sendable {
    /// Assistant content and any requested tool calls.
    public var message: Message
    /// Provider's reason for ending this completion.
    public var stopReason: StopReason
    /// Token counts and cost reported or calculated for the completion.
    public var usage: Usage
    /// Model that generated the response.
    public var model: String
    /// Packages a final message and its generation metadata.
    public init(message: Message, stopReason: StopReason, usage: Usage, model: String) {
        self.message = message
        self.stopReason = stopReason
        self.usage = usage
        self.model = model
    }
}

/// An incremental text or tool update, a usage reading, or the completed answer.
public enum CompletionEvent: Sendable {
    /// Additional assistant text in arrival order.
    case textDelta(String)
    /// A fragment of the JSON arguments for the identified tool call.
    case toolCallDelta(id: String, name: String?, argumentsFragment: String)
    /// Token and cost information received during generation.
    case usage(Usage)
    /// The final assembled completion.
    case done(Completion)
}

/// A provider-independent interface for completing and streaming model requests.
public protocol LLM: Sendable {
    /// "provider:model"
    var id: String { get }
    /// Returns the final assistant response or throws a provider or transport error.
    func complete(_ request: CompletionRequest) async throws -> Completion
    /// Emits incremental events followed by the final completion on success.
    func stream(_ request: CompletionRequest) -> AsyncThrowingStream<CompletionEvent, Error>
}

extension LLM {
    /// Default stream: one `done` event from `complete`.
    public func stream(_ request: CompletionRequest) -> AsyncThrowingStream<CompletionEvent, Error> {
        AsyncThrowingStream { c in
            let task = Task {
                do { c.yield(.done(try await complete(request))); c.finish() } catch { c.finish(throwing: error) }
            }
            c.onTermination = { _ in task.cancel() }
        }
    }
}
