// Apple's on-device model (FoundationModels, macOS 26 and iOS 26 or later) as an LLM. A LanguageModelSession runs tools itself, but an
// LLM hands tool calls back to its agent. So each offered tool is bridged by a stand-in (ToolStandIn) that stops the session at
// the first call it has no result for, and that call is returned. The agent runs it and asks again; the next request replays the
// turn's prompt, and the stand-ins answer the calls it replays: the n-th call with a given name and arguments gets the result of
// the n-th such call, so a repeated call still reaches the agent. Every step re-runs the turn from its prompt, which costs time on
// device but no money; greedy sampling in `options` keeps replayed calls stable.
// Compiled only with an SDK that has FoundationModels; elsewhere the module is empty.
#if canImport(FoundationModels)
import Foundation
import FoundationModels
import os
@_spi(Internal) import SwilChainCore

/// Apple's on-device foundation model as an `LLM`.
///
/// Text, structured output (`outputSchema`) and tool calls are supported; images, stop sequences, `effort` and `model` are
/// ignored, and token counts are unavailable. `toolChoice` `.none` and `.tool(name)` limit the tools offered, but no choice can
/// force a call. `stream` delivers only the final `done` event. Each tool step replays the turn from its prompt.
///
/// A completion checks for cancellation twice: when it starts and immediately after the model's availability query, which
/// can take seconds. If the task is cancelled by either check, the completion throws `CancellationError` and never reaches
/// the model, whatever the query answered. After the second check, FoundationModels decides how a cancellation ends the
/// call; cancelling during live inference is not verified. A completion throws when the model is unavailable on this device (Apple Intelligence
/// is off or not supported, or the model is not downloaded yet).
@available(macOS 26.0, iOS 26.0, *)
public struct FoundationModelsLLM: LLM {
    /// The system model that answers.
    public let model: SystemLanguageModel
    /// Generation options; a request's `temperature` and `maxTokens` override theirs.
    public let options: GenerationOptions
    public var id: String { "apple:foundation-models" }
    /// `model.availability`; tests replace it.
    let availability: @Sendable () -> SystemLanguageModel.Availability

    /// Answers with `model`. Pass options with greedy sampling for tool loops that replay the same calls.
    public init(model: SystemLanguageModel = .default, options: GenerationOptions = GenerationOptions()) {
        self.init(model: model, options: options) { model.availability }
    }

    init(model: SystemLanguageModel = .default, options: GenerationOptions = GenerationOptions(),
         availability: @escaping @Sendable () -> SystemLanguageModel.Availability) {
        self.model = model
        self.options = options
        self.availability = availability
    }

    /// One completion: the final text, or the tool calls the model asked for that have no result yet.
    public func complete(_ request: CompletionRequest) async throws -> Completion {
        try Task.checkCancellation()                   // the first availability query can take seconds
        let availability = availability()
        try Task.checkCancellation()                   // cancelled during the query: no session, whatever it answered
        if case .unavailable(let reason) = availability {
            throw SwilError.runtime("Apple Foundation Models are unavailable: \(reason)")
        }
        let turn = try FoundationModelsTurn(request.messages)
        let calls = OSAllocatedUnfairLock<[ToolCall]>(initialState: [])
        let offered: [ToolSpec]
        switch request.toolChoice {
        case .none: offered = []
        case .tool(let name): offered = request.tools.filter { $0.name == name }
        case .auto, .required: offered = request.tools
        }
        let known = OSAllocatedUnfairLock(initialState: turn.known)
        let tools = try offered.map { try ToolStandIn(spec: $0, known: known, calls: calls) }
        let session = LanguageModelSession(model: model, tools: tools, transcript: turn.transcript(tools: tools))
        var options = self.options
        if let t = request.temperature { options.temperature = t }
        if let n = request.maxTokens { options.maximumResponseTokens = n }
        let text: String
        do {
            if let schema = request.outputSchema {
                let s = try GenerationSchema(root: FoundationModelsSchema.dynamic(schema.json, name: "Response"), dependencies: [])
                text = try await session.respond(to: turn.prompt, schema: s, options: options).content.jsonString
            } else {
                text = try await session.respond(to: turn.prompt, options: options).content
            }
        } catch let e as LanguageModelSession.ToolCallError where e.underlyingError is ToolStandIn.Stop {
            return Completion(message: Message(role: .assistant, content: [], toolCalls: calls.withLock { $0 }), stopReason: .toolUse,
                              usage: Self.unreported, model: id)
        }
        return Completion(message: Message(role: .assistant, content: [.text(text)]), stopReason: .endTurn, usage: Self.unreported, model: id)
    }
}

@available(macOS 26.0, iOS 26.0, *)
extension FoundationModelsLLM {
    /// The on-device model reports no token counts: every count is unavailable, not zero.
    static var unreported: Usage {
        var u = Usage()
        u.reported = []
        return u
    }
}

/// A request's messages as a session transcript: system messages become the instructions, the last run of user messages is
/// the prompt, everything before it is history, and the tool calls and results after it are the results known so far.
@available(macOS 26.0, iOS 26.0, *)
struct FoundationModelsTurn {
    var instructions: String
    var history: [Transcript.Entry] = []
    var prompt: String
    /// ToolStandIn.key(name, arguments) → result texts, in the order of the calls.
    var known: [String: [String]] = [:]

    init(_ messages: [Message]) throws {
        guard let last = messages.lastIndex(where: { $0.role == .user }) else { throw SwilError.value("the request has no user message") }
        var first = last
        while first > 0, messages[first - 1].role == .user { first -= 1 }
        instructions = messages.filter { $0.role == .system }.map(Self.text).filter { !$0.isEmpty }.joined(separator: "\n\n")
        prompt = messages[first...last].map(Self.text).filter { !$0.isEmpty }.joined(separator: "\n\n")
        var names: [String: String] = [:], asked: [String] = []
        for m in messages[..<first] {
            if m.role != .user, !asked.isEmpty {
                history.append(.prompt(Transcript.Prompt(segments: [Self.segment(asked.joined(separator: "\n\n"))])))
                asked = []
            }
            switch m.role {
            case .system: continue
            case .user: asked.append(Self.text(m))
            case .assistant:
                let t = Self.text(m)
                if !t.isEmpty { history.append(.response(Transcript.Response(assetIDs: [], segments: [Self.segment(t)]))) }
                if !m.toolCalls.isEmpty {
                    history.append(.toolCalls(Transcript.ToolCalls(try m.toolCalls.map { c in
                        names[c.id] = c.name
                        return Transcript.ToolCall(id: c.id, toolName: c.name, arguments: try GeneratedContent(json: c.arguments.dump()))
                    })))
                }
            case .tool:
                let id = m.toolCallId ?? ""
                history.append(.toolOutput(Transcript.ToolOutput(id: id, toolName: names[id] ?? "", segments: [Self.segment(Self.text(m))])))
            }
        }
        var calls: [ToolCall] = [], results: [String: String] = [:]
        for m in messages[(last + 1)...] {
            calls += m.toolCalls
            if m.role == .tool, let id = m.toolCallId { results[id] = Self.text(m) }
        }
        for c in calls { if let r = results[c.id] { known[ToolStandIn.key(c.name, c.arguments), default: []].append(r) } }
    }

    /// The instructions entry (with the tools' definitions) followed by the history.
    func transcript(tools: [ToolStandIn]) -> Transcript {
        let definitions = tools.map { Transcript.ToolDefinition(name: $0.name, description: $0.description, parameters: $0.parameters) }
        guard !instructions.isEmpty || !definitions.isEmpty else { return Transcript(entries: history) }
        let head = Transcript.Instructions(segments: instructions.isEmpty ? [] : [Self.segment(instructions)], toolDefinitions: definitions)
        return Transcript(entries: [.instructions(head)] + history)
    }

    static func segment(_ text: String) -> Transcript.Segment { .text(Transcript.TextSegment(content: text)) }

    /// Text and JSON parts; images are left out.
    static func text(_ m: Message) -> String {
        m.content.compactMap { part -> String? in
            switch part {
            case .text(let t): return t
            case .json(let j): return j.readable()
            case .image: return nil
            }
        }.joined(separator: "\n")
    }
}

/// Stands in for an agent's tool inside a session: answers a replayed call with its result, else records the call and stops.
@available(macOS 26.0, iOS 26.0, *)
struct ToolStandIn: FoundationModels.Tool {
    typealias Arguments = GeneratedContent
    typealias Output = String
    /// Thrown to end the session at a call that has no result yet.
    struct Stop: Error {}

    let name: String, description: String, parameters: GenerationSchema
    /// Results not replayed yet, shared by the session's stand-ins.
    let known: OSAllocatedUnfairLock<[String: [String]]>
    let calls: OSAllocatedUnfairLock<[ToolCall]>

    init(spec: ToolSpec, known: OSAllocatedUnfairLock<[String: [String]]>, calls: OSAllocatedUnfairLock<[ToolCall]>) throws {
        name = spec.name
        description = spec.description
        parameters = try GenerationSchema(root: FoundationModelsSchema.dynamic(spec.inputSchema.json, name: spec.name), dependencies: [])
        self.known = known
        self.calls = calls
    }

    func call(arguments: GeneratedContent) async throws -> String {
        let args = JSON.parse(arguments.jsonString) ?? [:]
        let key = Self.key(name, args)
        let result: String? = known.withLock { k in
            guard let first = k[key]?.first else { return nil }
            k[key]?.removeFirst()
            return first
        }
        if let result { return result }
        calls.withLock { $0.append(ToolCall(id: "call_" + UUID().uuidString.lowercased(), name: name, arguments: args)) }
        throw Stop()
    }

    /// Calls match on name and canonical (sorted-key) arguments, in order.
    static func key(_ name: String, _ args: JSON) -> String { name + "\u{0}" + args.dump() }
}

/// JSON Schema as a generation schema.
@available(macOS 26.0, iOS 26.0, *)
enum FoundationModelsSchema {
    /// Objects, arrays, booleans, integers, numbers and strings, where a string `enum` becomes a choice. Other types are
    /// generated as strings. Nested objects are named after their path from `name`, which keeps the names unique.
    static func dynamic(_ s: JSON, name: String) -> DynamicGenerationSchema {
        let type = s["type"].str ?? s["type"].strings.first { $0 != "null" } ?? (s["properties"].isNull ? "string" : "object")
        let description = s["description"].str
        switch type {
        case "object":
            let required = Set(s["required"].strings)
            return DynamicGenerationSchema(name: name, description: description, properties: s["properties"].obj.keys.sorted().map { k in
                let p = s["properties"][k]
                return DynamicGenerationSchema.Property(name: k, description: p["description"].str, schema: dynamic(p, name: name + "_" + k),
                                                        isOptional: !required.contains(k))
            })
        case "array": return DynamicGenerationSchema(arrayOf: dynamic(s["items"].isNull ? ["type": "string"] : s["items"], name: name + "_item"))
        case "boolean": return DynamicGenerationSchema(type: Bool.self)
        case "integer": return DynamicGenerationSchema(type: Int.self)
        case "number": return DynamicGenerationSchema(type: Double.self)
        default:
            let choices = s["enum"].strings
            return choices.isEmpty ? DynamicGenerationSchema(type: String.self) : DynamicGenerationSchema(name: name, description: description, anyOf: choices)
        }
    }
}
#endif
