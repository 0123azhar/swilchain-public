import Foundation
@_spi(Internal) import SwilChainCore

extension HTTPLLM {
    func body(_ r: CompletionRequest) throws -> JSON {
        let anthropic = api == .anthropic
        var body: JSON = ["model": J(r.model ?? model), "stream": true]
        var system = [JSON]()
        var messages = [JSON]()
        for message in r.messages {
            let blocks: [JSON] = message.content.map {
                switch $0 {
                case let .image(data, mime):
                    let encoded = data.base64EncodedString()
                    return anthropic
                        ? ["type": "image", "source": ["type": "base64", "media_type": J(mime), "data": J(encoded)]]
                        : ["type": "image_url", "image_url": ["url": J("data:" + mime + ";base64," + encoded)]]
                case .text(let text): return ["type": "text", "text": J(text)]
                case .json(let json): return ["type": "text", "text": J(json.dump())]
                }
            }
            if anthropic && message.role == .system { system += blocks; continue }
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
        body["messages"] = .array(messages)
        if !system.isEmpty { body["system"] = .array(system) }
        if anthropic { body["max_tokens"] = J(r.maxTokens ?? 4096) }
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
        if let schema = r.outputSchema {
            if anthropic { body["output_config"]["format"] = ["type": "json_schema", "schema": schema.json] }
            else { body["response_format"] = ["type": "json_schema", "json_schema": ["name": "response", "strict": true, "schema": schema.json]] }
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
}
