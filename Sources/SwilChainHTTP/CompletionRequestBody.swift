import Foundation
@_spi(Internal) import SwilChainCore

extension HTTPLLM {
    func body(_ r: CompletionRequest) throws -> JSON {
        let anthropic = api == .anthropic
        var body: JSON = ["model": J(r.model ?? model), "stream": true]
        var system = [JSON]()
        var messages = [JSON]()
        for (i, message) in r.messages.enumerated() {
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
                    wire = ["role": "user", "content": [["type": "tool_result", "tool_use_id": J(id), "content": .array(blocks)]]]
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
        body["messages"] = .array(messages)
        if !system.isEmpty { body["system"] = .array(system) }
        if anthropic { body["max_tokens"] = J(r.maxTokens ?? Self.anthropicMaxTokens) }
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
        if let temperature = r.temperature { body["temperature"] = J(temperature) }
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
            switch r.toolChoice {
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
