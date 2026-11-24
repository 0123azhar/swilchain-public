import Foundation
import XCTest
@testable @_spi(Internal) import SwilChainHTTP
@_spi(Internal) import SwilChainCore

private final class CompletionStub: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let path = request.url!.lastPathComponent
        var frames = [String]()
        var status = 200
        switch path {
        case "messages":
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "stub-secret")
            XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")
            frames = [
                #"{"type":"message_start","message":{"model":"returned","usage":{"input_tokens":10,"cache_read_input_tokens":5,"cache_creation_input_tokens":2}}}"#,
                #"{"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"t","name":"lookup","input":{}}}"#,
                #"{"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"{\"a\":"}}"#,
                #"{"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"1}"}}"#,
                #"{"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":4}}"#,
                #"{"type":"message_stop"}"#
            ]
        case "chat":
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            frames = [
                #"{"choices":[{"delta":{"content":"{\"city\":\"" }}]}"#,
                #"{"choices":[{"delta":{"content":"東京\"}"},"finish_reason":"stop"}]}"#,
                #"{"choices":[],"usage":{"prompt_tokens":10,"prompt_tokens_details":{"cached_tokens":2},"completion_tokens":5}}"#,
                "[DONE]"
            ]
        case "tools":
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer stub-secret")
            frames = [
                #"{"choices":[{"delta":{"tool_calls":[{"index":1,"id":"two","function":{"name":"b","arguments":"{"}},{"index":0,"id":"one","function":{"name":"a","arguments":"{}"}}]}}]}"#,
                #"{"choices":[{"delta":{"tool_calls":[{"index":1,"function":{"arguments":"}"}}]},"finish_reason":"tool_calls"}]}"#,
                "[DONE]"
            ]
        case "structured":
            frames = [
                #"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"{\"ok\":true}"}}"#,
                #"{"type":"message_delta","delta":{"stop_reason":"end_turn"}}"#,
                #"{"type":"message_stop"}"#
            ]
        case "truncated": frames = [#"{"choices":[{"delta":{"content":"partial"}}]}"#]
        case "failed": frames = [#"{"error":{"message":"stub-secret"}}"#]
        case "unauthorized": status = 401; frames = ["stub-secret"]
        default: XCTFail("Unexpected stub request")
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                       headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for frame in frames {
            let data = Data(("data: " + frame + "\r\n\r\n").utf8)
            client?.urlProtocol(self, didLoad: data.prefix(7))
            client?.urlProtocol(self, didLoad: data.dropFirst(7))
        }
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class HTTPLLMTests: XCTestCase {
    private let schema = JSONSchema(raw: ["type": "object"])
    private func client(_ path: String, api: HTTPLLM.API = .openAI, keyed: Bool = false) -> HTTPLLM {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CompletionStub.self]
        let secret: @Sendable () throws -> String = { "stub-secret" }
        return HTTPLLM(api: api, model: "model", endpoint: URL(string: "https://offline.invalid/" + path)!,
                       configuration: config, rates: { _ in .init(input: 2, output: 4, cached: 1, cacheWrite: 3) },
                       credential: keyed ? secret : nil)
    }

    func testAnthropicToolAndCumulativeUsage() async throws {
        var events = [String]()
        for try await event in client("messages", api: .anthropic, keyed: true).stream(.init(messages: [])) {
            switch event {
            case .toolCallDelta(let id, _, let fragment): XCTAssertEqual(id, "t"); events.append(fragment)
            case .done(let c):
                XCTAssertEqual(c.message.toolCalls.first?.arguments, ["a": 1])
                XCTAssertEqual(c.model, "returned")
                XCTAssertEqual(c.usage.input, 17)
                XCTAssertEqual(c.usage.costUsd, 47e-6)
                guard case .toolUse = c.stopReason else { return XCTFail("Expected tool use") }
            default: break
            }
        }
        XCTAssertEqual(events, ["", "{\"a\":", "1}"])
    }

    func testOpenAIStructuredAndUsageTrailer() async throws {
        let c = try await client("chat").complete(.init(messages: [], outputSchema: schema))
        guard case .json(let json)? = c.message.content.first else { return XCTFail("Expected structured output") }
        XCTAssertEqual(json, ["city": "東京"])
        XCTAssertEqual(c.usage.cached, 2)
        XCTAssertEqual(c.usage.costUsd, 38e-6)
    }

    func testInterleavedChatTools() async throws {
        let c = try await client("tools", keyed: true).complete(.init(messages: []))
        XCTAssertEqual(c.message.toolCalls.map(\.id), ["one", "two"])
        XCTAssertEqual(c.message.toolCalls.map(\.arguments), [[:], [:]])
        XCTAssertNil(c.usage.costUsd)
    }

    func testAnthropicStructured() async throws {
        let c = try await client("structured", api: .anthropic).complete(.init(messages: [], outputSchema: schema))
        guard case .json(let value)? = c.message.content.first else { return XCTFail("Expected JSON") }
        XCTAssertEqual(value, ["ok": true])
    }

    func testRequestFormats() throws {
        let tool = ToolSpec(name: "lookup", description: "Look up a place", inputSchema: schema)
        let request = CompletionRequest(messages: [
            Message(role: .system, content: [.text("rules")]),
            Message(role: .user, content: [.image(data: Data([1]), mimeType: "image/png")]),
            Message(role: .assistant, content: [], toolCalls: [.init(id: "t", name: "lookup", arguments: [:])]),
            Message(role: .tool, content: [.json(["ok": true])], toolCallId: "t")
        ], tools: [tool], toolChoice: .tool("lookup"), model: "override", effort: "low",
           maxTokens: 200, temperature: 0.2, outputSchema: schema, stop: ["!"])
        for api in [HTTPLLM.API.anthropic, .openAI] {
            let body = try client("unused", api: api).body(request)
            XCTAssertEqual(body["stream"], true)
            XCTAssertEqual(body["model"], "override")
            XCTAssertEqual(body["max_tokens"], 200)
            let messages = body["messages"]
            if api == .anthropic {
                XCTAssertEqual(body["system"][0]["text"], "rules")
                XCTAssertEqual(messages[0]["content"][0]["source"]["data"], "AQ==")
                XCTAssertEqual(messages[1]["content"][0]["input"], [:])
                XCTAssertEqual(messages[2]["content"][0]["tool_use_id"], "t")
                XCTAssertEqual(body["tools"][0]["input_schema"], schema.json)
                XCTAssertEqual(body["tool_choice"], ["type": "tool", "name": "lookup"])
                XCTAssertEqual(body.at("output_config.format.schema"), schema.json)
                XCTAssertEqual(body.at("output_config.effort"), "low")
            } else {
                XCTAssertEqual(messages[0]["content"], "rules")
                XCTAssertEqual(messages[1]["content"][0].at("image_url.url"), "data:image/png;base64,AQ==")
                XCTAssertEqual(messages[2]["tool_calls"][0].at("function.arguments"), "{}")
                XCTAssertEqual(messages[3]["tool_call_id"], "t")
                XCTAssertEqual(body["tools"][0].at("function.parameters"), schema.json)
                XCTAssertEqual(body.at("tool_choice.function.name"), "lookup")
                XCTAssertEqual(body.at("response_format.json_schema.schema"), schema.json)
            }
        }
    }

    func testSafeFailures() async {
        for path in ["failed", "truncated", "unauthorized"] {
            do { _ = try await client(path, keyed: true).complete(.init(messages: [])); XCTFail(path) }
            catch {
                XCTAssertFalse(String(describing: error).contains("stub-secret"))
                if path == "unauthorized" { XCTAssertTrue(String(describing: error).contains("401")) }
            }
        }
    }
}
