import Foundation
@_spi(Internal) import SwilChainCore

extension HTTPLLM {
    /// What a model that does not let itself be made to call a tool is told instead. nil: the choice is sent as it is.
    func order(_ r: CompletionRequest) -> String? {
        guard api == .anthropic, !r.tools.isEmpty, ClaudeModel(r.model ?? model)?.choosesItsTools == true else { return nil }
        let from = "The application that runs this conversation asks for this: "
        switch r.toolChoice {
        case .auto, .none: return nil
        case .required: return from + "answer with a tool call."
        case .tool(let name): return from + "call the tool `\(name)` now."
        }
    }

    /// The answer in the provider's own form, while the message still says what that says.
    private func provided(_ m: Message) -> ProviderContent? {
        guard m.role == .assistant, let p = m.provider, p.format == api.rawValue else { return nil }
        let calls = p.blocks.filter { $0["type"] == "tool_use" }
        guard calls.count == m.toolCalls.count, zip(calls, m.toolCalls).allSatisfy({ $0["id"].s == $1.id && $0["name"].s == $1.name && $0["input"] == $1.arguments }) else { return nil }
        switch m.content.first {
        case nil: return p.text.isEmpty ? p : nil
        case .text(let text): return m.content.count == 1 && text == p.text ? p : nil
        case .json(let json): return m.content.count == 1 && JSON.parse(p.text) == json ? p : nil
        case .image: return nil
        }
    }

    /// `reasoning`: with the reasoning that the model wrote earlier in this conversation.
    func body(_ r: CompletionRequest, reasoning: Bool = true) throws -> JSON {
        let anthropic = api == .anthropic, claude = anthropic ? ClaudeModel(r.model ?? model) : nil
        var body: JSON = ["model": J(r.model ?? model), "stream": true]
        var system = [JSON]()
        var messages = [JSON]()
        for (i, message) in r.messages.enumerated() {
            if anthropic, let p = provided(message) {
                if let asked = p.asked { messages.append(["role": "system", "content": J(asked)]) }
                messages.append(["role": "assistant", "content": .array(reasoning ? p.blocks : p.blocks.filter { !CompletionFrames.reasoning.contains($0["type"].s) })])
                continue
            }
            let blocks: [JSON] = message.content.compactMap {
                switch $0 {
                case let .image(data, mime):
                    let encoded = data.base64EncodedString()
                    return anthropic
                        ? ["type": "image", "source": ["type": "base64", "media_type": J(mime), "data": J(encoded)]]
                        : ["type": "image_url", "image_url": ["url": J("data:" + mime + ";base64," + encoded)]]
                case .text(let text): return anthropic && text.trimmed.isEmpty ? nil : ["type": "text", "text": J(text)]   // a blank block is refused
                case .json(let json): return ["type": "text", "text": J(json.readable())]
                }
            }
            if anthropic && message.role == .system { system += blocks; continue }
            if anthropic && blocks.isEmpty && message.toolCalls.isEmpty && message.role != .tool {               // so is a message without one
                if message.role == .user, i == r.messages.count - 1 { throw SwilError.value("The last message has no text") }
                continue
            }
            var wire: JSON = ["role": J(message.role.rawValue), "content": .array(blocks)]
            if !anthropic, blocks.allSatisfy({ $0["type"] == "text" }) {
                wire["content"] = J(blocks.map { $0["text"].s }.joined())
            }
            if message.role == .tool {
                guard let id = message.toolCallId else { throw SwilError.value("Missing tool result ID") }
                if anthropic {
                    var result: JSON = ["type": "tool_result", "tool_use_id": J(id), "content": .array(blocks)]
                    if message.isError, !blocks.isEmpty { result["is_error"] = true }
                    // All results of one reply stand in one message: a model that sees them in several stops calling tools side by side.
                    if i > 0, r.messages[i - 1].role == .tool, let last = messages.indices.last {
                        messages[last]["content"] = .array(messages[last]["content"].arr + [result])
                        continue
                    }
                    wire = ["role": "user", "content": [result]]
                } else { wire["tool_call_id"] = J(id) }
            }
            if !message.toolCalls.isEmpty {
                if anthropic {
                    wire["content"] = .array(blocks + message.toolCalls.map {
                        ["type": "tool_use", "id": J($0.id), "name": J($0.name), "input": $0.arguments]
                    })
                } else {
                    wire["tool_calls"] = .array(message.toolCalls.map {
                        ["type": "function", "id": J($0.id), "function": ["name": J($0.name), "arguments": J($0.arguments.dump())]]
                    })
                }
            }
            messages.append(wire)
        }
        // Anthropic refuses a conversation that opens with an answer, such as a greeting or what a history limit left of an exchange.
        if anthropic, let first = messages.first, first["role"] != "user" {
            messages.insert(["role": "user", "content": [["type": "text", "text": "…"]]], at: 0)
        }
        let order = order(r)
        if let order, messages.last?["role"] == "user" { messages.append(["role": "system", "content": J(order)]) }
        // The next step of an agent, and the next question in a conversation, send all of this once more. A single question does not, and pays nothing for it.
        if claude != nil, !r.tools.isEmpty || r.messages.contains(where: { $0.role == .assistant }) {
            let mark: JSON = ["type": "ephemeral"]
            body["cache_control"] = mark
            if let last = system.indices.last { system[last]["cache_control"] = mark }      // tools and rules are found again also when the messages differ
        }
        body["messages"] = .array(messages)
        if !system.isEmpty { body["system"] = .array(system) }
        if anthropic { body["max_tokens"] = J(r.maxTokens ?? claude?.usualLimit ?? Self.anthropicMaxTokens) }
        else {
            body["stream_options"] = ["include_usage": true]
            if let max = r.maxTokens {
                // Local chat servers commonly implement the original max_tokens field.
                body[endpoint.host == "api.openai.com" ? "max_completion_tokens" : "max_tokens"] = J(max)
            }
        }
        if let effort = r.effort {
            if anthropic { body["output_config"]["effort"] = J(effort) }
            else { body["reasoning_effort"] = J(effort) }
        }
        if let temperature = r.temperature, claude?.takesTemperature != false { body["temperature"] = J(temperature) }
        if !r.stop.isEmpty { body[anthropic ? "stop_sequences" : "stop"] = J(r.stop) }
        if let answer = r.outputSchema {
            let schema = Self.strict(answer.json, everyKeyRequired: !anthropic)
            if anthropic { body["output_config"]["format"] = ["type": "json_schema", "schema": schema] }
            else { body["response_format"] = ["type": "json_schema", "json_schema": ["name": "response", "strict": true, "schema": schema]] }
        }
        if !r.tools.isEmpty {
            body["tools"] = .array(r.tools.map {
                let spec: JSON = ["name": J($0.name), "description": J($0.description), anthropic ? "input_schema" : "parameters": $0.inputSchema.json]
                return anthropic ? spec : ["type": "function", "function": spec]
            })
            let choice: JSON
            switch order == nil ? r.toolChoice : .auto {
            case .auto: choice = anthropic ? ["type": "auto"] : "auto"
            case .none: choice = anthropic ? ["type": "none"] : "none"
            case .required: choice = anthropic ? ["type": "any"] : "required"
            case .tool(let name):
                choice = anthropic ? ["type": "tool", "name": J(name)] : ["type": "function", "function": ["name": J(name)]]
            }
            body["tool_choice"] = choice
        }
        return body
    }

    /// The schema of an answer in the form that providers enforce: an object allows no other keys than its properties. OpenAI also
    /// wants every property to be required, so there an optional one is required and may be null. An object that lists no
    /// properties, and whatever the schema already says about other keys, stays as it is.
    static func strict(_ schema: JSON, everyKeyRequired: Bool) -> JSON {
        func strict(_ s: JSON) -> JSON { Self.strict(s, everyKeyRequired: everyKeyRequired) }
        func mayBeNull(_ s: JSON) -> Bool {
            s["type"] == "null" || s["type"].arr.contains("null") || (s["anyOf"].arr + s["oneOf"].arr).contains(where: mayBeNull)
        }
        var s = schema
        for key in ["properties", "$defs", "definitions"] {
            if case .object(let schemas) = s[key] { s[key] = .object(schemas.mapValues(strict)) }
        }
        for key in ["anyOf", "oneOf"] {
            if case .array(let schemas) = s[key] { s[key] = .array(schemas.map(strict)) }
        }
        if case .object = s["items"] { s["items"] = strict(s["items"]) }
        guard case .object(let properties) = s["properties"], !properties.isEmpty else { return s }
        if s["additionalProperties"].isNull { s["additionalProperties"] = false }
        guard everyKeyRequired else { return s }
        let required = s["required"].strings, optional = properties.keys.filter { !required.contains($0) }.sorted()
        for key in optional where !mayBeNull(properties[key] ?? .null) { s["properties"][key] = ["anyOf": [properties[key] ?? .null, ["type": "null"]]] }
        s["required"] = J(required + optional)
        return s
    }
}
