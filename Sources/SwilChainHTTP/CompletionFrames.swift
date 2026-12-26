import Foundation
@_spi(Internal) import SwilChainCore

/// Per-request state. Both wire formats identify concurrent tool calls by index.
struct CompletionFrames {
    typealias Sink = AsyncThrowingStream<CompletionEvent, Error>.Continuation
    struct Call {
        var id = "", name = "", arguments = ""
    }
    /// A part of an Anthropic answer as it grows: what it began as, and the text and signature so far.
    struct Block {
        let start: JSON
        var text: String, signature = ""
    }
    /// The parts that hold reasoning. Only the provider can read all of it.
    static let reasoning: Set = ["thinking", "redacted_thinking"]

    let adapter: HTTPLLM
    let request: CompletionRequest
    /// The key, which stays out of every error.
    let secret: String?
    var blocks = [Int: Block]()
    var model: String
    var text = ""
    var calls = [Int: Call]()
    var reason: StopReason?
    var usage = Usage()
    var counts: JSON = [:]
    var refused = false

    init(adapter: HTTPLLM, request: CompletionRequest, secret: String?) {
        self.adapter = adapter
        self.request = request
        self.secret = secret
        model = request.model ?? adapter.model
    }

    mutating func consume(_ payload: String, _ sink: Sink) throws -> Bool {
        if adapter.api == .openAI && payload == "[DONE]" { try finish(sink); return true }
        guard let frame = JSON.parse(payload), !frame.obj.isEmpty else { throw SwilError.transport("Malformed completion frame") }
        guard frame["error"].isNull && frame["type"] != "error" else {
            let why = HTTPLLM.reason(frame, secret: secret)
            throw SwilError.transport("Provider stream error" + (why.isEmpty ? "" : ": " + why))
        }
        if adapter.api == .openAI {
            if let value = frame["model"].str { model = value }
            let choice = frame["choices"][0], delta = choice["delta"]
            appendText(delta["content"], sink)
            if let refusal = delta["refusal"].str, !refusal.isEmpty { refused = true; appendText(J(refusal), sink) }
            for call in delta["tool_calls"].arr {
                try appendCall(call["index"], id: call["id"], name: call["function"]["name"],
                               arguments: call["function"]["arguments"], sink)
            }
            setReason(choice["finish_reason"])
            try updateUsage(frame["usage"], sink)
        } else {
            let block = frame["content_block"], delta = frame["delta"]
            switch frame["type"].s {
            case "message_start":
                if let value = frame["message"]["model"].str { model = value }
                try updateUsage(frame["message"]["usage"], sink)
            case "content_block_start":
                if let i = frame["index"].optInt { blocks[i] = Block(start: block, text: block["text"].s + block["thinking"].s, signature: block["signature"].s) }
                if block["type"] == "tool_use" {
                    try appendCall(frame["index"], id: block["id"], name: block["name"],
                                   arguments: block["input"].obj.isEmpty ? .null : J(block["input"].dump()), sink)
                } else if block["type"] == "text" { appendText(block["text"], sink) }
            case "content_block_delta":
                if let i = frame["index"].optInt {
                    blocks[i]?.text += delta["text"].s + delta["thinking"].s
                    blocks[i]?.signature += delta["signature"].s
                }
                if delta["type"] == "text_delta" { appendText(delta["text"], sink) }
                if delta["type"] == "input_json_delta" {
                    try appendCall(frame["index"], id: .null, name: .null, arguments: delta["partial_json"], sink)
                }
            case "message_delta":
                setReason(delta["stop_reason"])
                try updateUsage(frame["usage"], sink)
            case "message_stop": try finish(sink); return true
            default: break
            }
        }
        return false
    }

    mutating func appendText(_ value: JSON, _ sink: Sink) {
        guard let fragment = value.str, !fragment.isEmpty else { return }
        text += fragment
        sink.yield(.textDelta(fragment))
    }

    mutating func appendCall(_ index: JSON, id: JSON, name: JSON, arguments: JSON, _ sink: Sink) throws {
        guard let i = index.optInt, i >= 0 else { throw SwilError.transport("Missing tool call index") }
        var call = calls[i] ?? Call()
        if let id = id.str, !id.isEmpty { call.id = id }                         // some servers send "" with the later pieces
        guard !call.id.isEmpty else { throw SwilError.transport("Missing tool call ID") }
        call.name += name.s
        call.arguments += arguments.s
        calls[i] = call
        sink.yield(.toolCallDelta(id: call.id, name: name.str, argumentsFragment: arguments.s))
    }

    mutating func setReason(_ value: JSON) {
        guard let raw = value.str else { return }
        switch raw {
        case "end_turn", "stop", "eos", "eos_token": reason = .endTurn          // the last two from Together and Hugging Face
        case "tool_use", "tool_calls": reason = .toolUse
        case "length", "max_tokens": reason = .maxTokens
        case "stop_sequence": reason = .stopSequence
        case "refusal", "content_filter": reason = .refusal
        default: reason = .other(raw)
        }
    }

    mutating func updateUsage(_ update: JSON, _ sink: Sink) throws {
        guard !update.obj.isEmpty else { return }
        for (field, value) in update.obj where !value.isNull { counts[field] = value }
        func tokens(_ path: String) throws -> Int {
            let value = counts.at(path)
            if value.isNull { return 0 }
            guard let n = value.optInt, (0...Int.max / 4).contains(n) else { throw SwilError.transport("Invalid token count") }
            return n
        }
        // Which counts the provider sent at all: a missing count reads 0 but is unavailable, not zero.
        func reported(_ paths: [String: Usage.Fields]) -> Usage.Fields {
            paths.reduce(into: []) { if !counts.at($1.key).isNull { $0.insert($1.value) } }
        }
        let written: Int
        let hour: Int
        if adapter.api == .anthropic {
            written = try tokens("cache_creation_input_tokens")
            hour = try tokens("cache_creation.ephemeral_1h_input_tokens")
            usage.cached = try tokens("cache_read_input_tokens")
            usage.input = try tokens("input_tokens") + usage.cached + written
            usage.output = try tokens("output_tokens")
            usage.reported = reported(["input_tokens": .input, "cache_read_input_tokens": .cached, "output_tokens": .output])
        } else {
            written = 0
            hour = 0
            usage.cached = try tokens("prompt_tokens_details.cached_tokens")
            usage.input = try tokens("prompt_tokens")
            usage.output = try tokens("completion_tokens")
            usage.reported = reported(["prompt_tokens": .input, "prompt_tokens_details.cached_tokens": .cached, "completion_tokens": .output])
        }
        guard hour <= written, usage.cached <= usage.input else { throw SwilError.transport("Invalid cached token count") }
        if let r = adapter.rates(model) {
            let inputCost = Double(usage.input - usage.cached - written) * r.input + Double(usage.cached) * r.cached
            let writeCost = Double(written - hour) * r.cacheWrite + Double(hour) * r.hourWrite
            usage.costUsd = (inputCost + writeCost + Double(usage.output) * r.output) / 1_000_000
            usage.costSource = .estimate
        }
        sink.yield(.usage(usage))
    }

    func finish(_ sink: Sink) throws {
        guard let reason else { throw SwilError.transport("Missing completion stop reason") }
        if case .other("schema_enforcement_failed") = reason { throw SwilError.transport("The answer did not match its schema") }   // sending again can help
        let limit: String? = switch reason {
        case .maxTokens: "The reply reached its token limit inside a tool call; raise maxTokens"
        case .other("model_context_window_exceeded"): "The reply filled the model's context inside a tool call"
        default: nil
        }
        // A refusal can come in the middle of a call. Then no call of the reply is to be made.
        var stopped = refused
        if case .refusal = reason { stopped = true }
        let made = stopped ? [:] : calls
        let tools = try made.sorted { $0.key < $1.key }.map { _, call -> ToolCall in
            let raw = call.arguments.isEmpty && adapter.api == .anthropic && limit == nil ? "{}" : call.arguments
            guard !call.name.isEmpty, let args = JSON.parse(raw), case .object = args else {
                throw limit.map(SwilError.runtime) ?? SwilError.transport("Invalid tool call")      // a transport error would be sent again
            }
            return ToolCall(id: call.id, name: call.name, arguments: args)
        }
        var content: [ContentPart] = text.isEmpty ? [] : [.text(text)]
        if request.outputSchema != nil, tools.isEmpty, !stopped {
            switch reason {
            case .endTurn, .stopSequence:
                guard let json = JSON.parse(text) else { throw SwilError.transport("Invalid structured output") }
                content = [.json(json)]
            default: break
            }
        }
        var message = Message(role: .assistant, content: content, toolCalls: tools)
        if !stopped { message.provider = provided(tools) }
        sink.yield(.done(Completion(message: message, stopReason: refused ? .refusal : reason, usage: usage, model: model)))
    }

    /// The answer as it came, when there is reasoning in it: that belongs before exactly the words and calls that it led to.
    private func provided(_ tools: [ToolCall]) -> ProviderContent? {
        let kinds = Set(blocks.values.map { $0.start["type"].s })
        guard !kinds.isDisjoint(with: Self.reasoning), kinds.isSubset(of: Self.reasoning.union(["text", "tool_use"])) else { return nil }
        var parts = [JSON](), calls = tools[...]
        for (_, block) in blocks.sorted(by: { $0.key < $1.key }) {
            var part = block.start
            switch part["type"].s {
            case "text":
                if block.text.trimmed.isEmpty { continue }                      // a blank one is refused
                part["text"] = J(block.text)
            case "thinking":
                part["thinking"] = J(block.text)
                part["signature"] = J(block.signature)
            case "tool_use":
                guard let call = calls.popFirst() else { return nil }
                part["input"] = call.arguments
            default: break
            }
            parts.append(part)
        }
        guard let last = parts.last, !Self.reasoning.contains(last["type"].s) else { return nil }     // reasoning alone is no answer that can go back
        return ProviderContent(format: adapter.api.rawValue, blocks: parts, text: text, asked: adapter.order(request))
    }
}
