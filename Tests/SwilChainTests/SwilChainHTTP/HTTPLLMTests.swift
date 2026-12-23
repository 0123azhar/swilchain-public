import Foundation
import XCTest
@testable @_spi(Internal) import SwilChainHTTP
@_spi(Internal) import SwilChainAgents
@_spi(Internal) import SwilChainCore

private final class CompletionStub: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {
        NotificationCenter.default.post(name: .init("stopped-" + request.url!.absoluteString), object: nil)
    }
    override func startLoading() {
        let path = request.url!.lastPathComponent
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "text/event-stream")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        var frames = [String]()
        var status = 200
        switch path {
        case "messages":
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "stub-secret")
            XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")
            frames = [
                #"{"type":"message_start","message":{"model":"returned","usage":{"input_tokens":10,"cache_read_input_tokens":5,"cache_creation_input_tokens":2}}}"#,
                #"{"type":"content_block_start","index":0,"content_block":{"type":"text","text":"東京"}}"#,
                #"{"type":"content_block_start","index":2,"content_block":{"type":"tool_use","id":"u","name":"next","input":{}}}"#,
                #"{"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"t","name":"lookup","input":{}}}"#,
                #"{"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"{\"a\":"}}"#,
                #"{"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"{}"}}"#,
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
                #"{"choices":[{"delta":{"tool_calls":[{"index":1,"id":"two","function":{"name":"b","arguments":"{\"x\":"}},{"index":0,"id":"one","function":{"name":"a","arguments":"{}"}}]}}]}"#,
                #"{"choices":[{"delta":{"tool_calls":[{"index":1,"function":{"arguments":"2}"}}]},"finish_reason":"tool_calls"}]}"#,
                "[DONE]"
            ]
        case "null-counts":
            frames = [
                #"{"type":"message_start","message":{"usage":{"input_tokens":10,"cache_read_input_tokens":5,"output_tokens":1}}}"#,
                #"{"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"input_tokens":null,"cache_read_input_tokens":null,"output_tokens":4}}"#,
                #"{"type":"message_stop"}"#
            ]
        case "blank-ids":
            frames = [
                #"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"one","function":{"name":"a","arguments":"{\"x\":"}}]}}]}"#,
                #"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"","function":{"name":"","arguments":"2}"}}]},"finish_reason":"tool_calls"}]}"#,
                "[DONE]"
            ]
        case "structured":
            frames = [
                #"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"{\"ok\":true}"}}"#,
                #"{"type":"message_delta","delta":{"stop_reason":"end_turn"}}"#,
                #"{"type":"message_stop"}"#
            ]
        case "cut-messages":
            frames = [
                #"{"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"t","name":"write","input":{}}}"#,
                #"{"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"{\"text\":\"half a fi"}}"#,
                #"{"type":"message_delta","delta":{"stop_reason":"max_tokens"}}"#,
                #"{"type":"message_stop"}"#
            ]
        case "cut-early":
            frames = [
                #"{"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"t","name":"write","input":{}}}"#,
                #"{"type":"message_delta","delta":{"stop_reason":"max_tokens"}}"#,
                #"{"type":"message_stop"}"#
            ]
        case "cut-chat":
            frames = [
                #"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"t","function":{"name":"write","arguments":"{\"text\":\"half a fi"}}]},"finish_reason":"length"}]}"#,
                "[DONE]"
            ]
        case "eos", "eos_token": frames = [#"{"choices":[{"delta":{"content":"done"},"finish_reason":""# + path + #""}]}"#, "[DONE]"]
        case "empty-refusal": frames = [#"{"choices":[{"delta":{"content":"done","refusal":""},"finish_reason":"stop"}]}"#, "[DONE]"]
        case "off-schema":
            frames = [
                #"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"{\"ship\":"}}"#,
                #"{"type":"message_delta","delta":{"stop_reason":"schema_enforcement_failed"}}"#,
                #"{"type":"message_stop"}"#
            ]
        case "idle", "truncated-messages":
            frames = [#"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"partial"}}"#]
        case "no-headers":
            NotificationCenter.default.post(name: .init("started-" + request.url!.absoluteString), object: nil)
            return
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
            // Split the field name, the first multibyte character, and the final CRLF.
            var cuts = [3]
            if let first = data.firstIndex(where: { $0 >= 0x80 }) { cuts.append(first + 1) }
            cuts += [data.count - 1, data.count]
            var start = 0
            for end in cuts {
                client?.urlProtocol(self, didLoad: data[start..<end])
                start = end
            }
        }
        if path == "idle" { return }
        if path.hasPrefix("truncated") {
            client?.urlProtocol(self, didLoad: Data(#"data: {"unfinished":"#.utf8))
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
        let adapter = client("messages", api: .anthropic, keyed: true)
        let request = CompletionRequest(messages: [])
        var fragments = [String](), usage = [Usage](), text = ""
        var finals = [try await adapter.complete(request)]
        for try await event in adapter.stream(request) {
            switch event {
            case .toolCallDelta(let id, _, let fragment): fragments.append(id + ":" + fragment)
            case .textDelta(let delta): text += delta
            case .usage(let reading): usage.append(reading)
            case .done(let c): finals.append(c)
            }
        }
        XCTAssertEqual(text, "東京")
        XCTAssertEqual(fragments, ["u:", "t:", "t:{\"a\":", "u:{}", "t:1}"])
        XCTAssertEqual(usage.map(\.input), [17, 17])
        XCTAssertEqual(usage.map(\.cached), [5, 5])
        XCTAssertEqual(usage.map(\.output), [0, 4])
        XCTAssertEqual(usage.map(\.costUsd), [31e-6, 47e-6])
        XCTAssertEqual(usage.map(\.reported), [[.input, .cached], .all])        // output arrives with the last frame
        XCTAssertEqual(usage.map(\.costSource), [.estimate, .estimate])
        XCTAssertEqual(finals.count, 2)
        for c in finals {
            guard case .text(let value)? = c.message.content.first else { return XCTFail("Expected text") }
            XCTAssertEqual(value, text)
            XCTAssertEqual(c.message.toolCalls.map(\.id), ["t", "u"])
            XCTAssertEqual(c.message.toolCalls.map(\.name), ["lookup", "next"])
            XCTAssertEqual(c.message.toolCalls.map(\.arguments), [["a": 1], [:]])
            XCTAssertEqual(c.model, "returned")
            XCTAssertEqual(c.usage.input, 17)
            XCTAssertEqual(c.usage.cached, 5)
            XCTAssertEqual(c.usage.output, 4)
            XCTAssertEqual(c.usage.costUsd, 47e-6)
            guard case .toolUse = c.stopReason else { return XCTFail("Expected tool use") }
        }
    }

    func testOpenAIStructuredAndUsageTrailer() async throws {
        let adapter = client("chat")
        let request = CompletionRequest(messages: [], outputSchema: schema)
        var finals = [try await adapter.complete(request)]
        var text = "", usage = [Usage]()
        for try await event in adapter.stream(request) {
            switch event {
            case .textDelta(let delta): text += delta
            case .usage(let reading): usage.append(reading)
            case .done(let c): finals.append(c)
            case .toolCallDelta: XCTFail("Unexpected tool call")
            }
        }
        XCTAssertEqual(text, #"{"city":"東京"}"#)
        XCTAssertEqual(usage.map(\.costUsd), [38e-6])
        XCTAssertEqual(usage.map(\.reported), [.all])
        XCTAssertEqual(finals.count, 2)
        for c in finals {
            guard case .json(let json)? = c.message.content.first else { return XCTFail("Expected structured output") }
            XCTAssertEqual(json, ["city": "東京"])
            XCTAssertEqual(c.usage.input, 10)
            XCTAssertEqual(c.usage.cached, 2)
            XCTAssertEqual(c.usage.output, 5)
            XCTAssertEqual(c.usage.costUsd, 38e-6)
            guard case .endTurn = c.stopReason else { return XCTFail("Expected end of turn") }
        }
    }

    func testInterleavedChatTools() async throws {
        let adapter = client("tools", keyed: true)
        let request = CompletionRequest(messages: [])
        var finals = [try await adapter.complete(request)]
        var ids = [String](), fragments = [String]()
        for try await event in adapter.stream(request) {
            switch event {
            case .toolCallDelta(let id, _, let fragment):
                ids.append(id)
                fragments.append(fragment)
            case .done(let c): finals.append(c)
            default: break
            }
        }
        XCTAssertEqual(ids, ["two", "one", "two"])
        XCTAssertEqual(fragments, [#"{"x":"#, "{}", "2}"])
        XCTAssertEqual(finals.count, 2)
        for c in finals {
            XCTAssertEqual(c.message.toolCalls.map(\.id), ["one", "two"])
            XCTAssertEqual(c.message.toolCalls.map(\.name), ["a", "b"])
            XCTAssertEqual(c.message.toolCalls.map(\.arguments), [[:], ["x": 2]])
            XCTAssertNil(c.usage.costUsd)
            guard case .toolUse = c.stopReason else { return XCTFail("Expected tool use") }
        }
    }

    // Anthropic may say null for a count in the last frame that it gave in the first. The turn then cost no input at all.
    func testANullCountLeavesTheOneBeforeIt() async throws {
        let c = try await client("null-counts", api: .anthropic).complete(.init(messages: []))
        XCTAssertEqual([c.usage.input, c.usage.cached, c.usage.output], [15, 5, 4])
        XCTAssertEqual(c.usage.reported, .all)
    }

    // Some OpenAI-compatible servers send an empty id with the later pieces of a tool call. The call lost its id, and the turn failed.
    func testABlankIdLeavesAToolCallItsOwn() async throws {
        let c = try await client("blank-ids", keyed: true).complete(.init(messages: []))
        XCTAssertEqual(c.message.toolCalls.map(\.id), ["one"])
        XCTAssertEqual(c.message.toolCalls.map(\.arguments), [["x": 2]])
    }

    func testLargeCompletionOverLoopback() async throws {
        let text = String(repeating: "A paragraph from the report.\n", count: 40_000)
        let frame: JSON = ["choices": [["delta": ["content": J(text)], "finish_reason": "stop"]]]
        let body = Data(("data: " + frame.dump() + "\n\ndata: [DONE]\n\n").utf8)
        let listener = try HTTPServer.listen(port: 0, queue: DispatchQueue(label: "http.large.reply")) { req in
            XCTAssertEqual(req.method, "POST")
            XCTAssertEqual(req.path, "/chat/completions")
            let request = JSON.parse(String(decoding: req.body, as: UTF8.self))
            XCTAssertEqual(request?["messages"][0]["content"], "Summarize")
            XCTAssertEqual(request?.at("stream_options.include_usage"), true)
            return HTTPResponse(status: 200, headers: ["Content-Type": "text/event-stream"], body: body)
        }
        defer { listener.cancel() }
        let port = try XCTUnwrap(listener.port)
        let endpoint = URL(string: "http://127.0.0.1:\(port)/chat/completions")!
        let adapter = HTTPLLM(api: .openAI, model: "local", endpoint: endpoint)
        let c = try await adapter.complete(.init(messages: [Message(role: .user, content: [.text("Summarize")])]))
        guard case .text(let received)? = c.message.content.first else { return XCTFail("Expected text") }
        XCTAssertEqual(received.utf8.count, 1_160_000)
        XCTAssertTrue(received == text)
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

    struct Verdict: Decodable {
        enum Level: String, Decodable, CaseIterable { case low, high }
        struct Note: Decodable { var text: String, line: Int? }
        var ship: Bool, level: Level?, notes: [Note]
    }

    // Both providers refuse a schema whose objects leave other keys open, and OpenAI one that leaves a property out of `required`.
    func testASchemaDerivedFromATypeIsSentInTheFormThatProvidersEnforce() throws {
        let request = CompletionRequest(messages: [], outputSchema: JSONSchema(for: Verdict.self))
        let level: JSON = ["type": "string", "enum": ["low", "high"]], line: JSON = ["type": "integer"], null: JSON = ["type": "null"]
        func schema(_ level: JSON, _ line: JSON, _ required: JSON, _ noteRequired: JSON) -> JSON {
            let note: JSON = ["type": "object", "properties": ["text": ["type": "string"], "line": line], "required": noteRequired, "additionalProperties": false]
            return ["type": "object", "properties": ["ship": ["type": "boolean"], "level": level, "notes": ["type": "array", "items": note]],
                    "required": required, "additionalProperties": false]
        }
        let anthropic = try client("unused", api: .anthropic).body(request).at("output_config.format.schema")
        XCTAssertEqual(anthropic, schema(level, line, ["ship", "notes"], ["text"]))
        let openAI = try client("unused").body(request).at("response_format.json_schema.schema")
        XCTAssertEqual(openAI, schema(["anyOf": [level, null]], ["anyOf": [line, null]], ["ship", "notes", "level"], ["text", "line"]))

        let strict = OutputModel("Verdict", [OutputField("ship", .bool), OutputField("notes", .list(.model(OutputModel("Note", [OutputField("text", .str)]))))]).strictSchema()
        for schema in [strict, anthropic, openAI] {                                      // a schema in that form is sent as it is
            XCTAssertEqual(HTTPLLM.strict(schema, everyKeyRequired: schema == openAI), schema)
        }
    }

    func testAnAgentAnswersWithTheJSONThatItWasAskedFor() async throws {
        for (path, api, text) in [("structured", HTTPLLM.API.anthropic, #"{"ok":true}"#), ("chat", .openAI, #"{"city":"東京"}"#)] {
            let agent = ToolAgent(name: "a", llm: client(path, api: api), middleware: [Hooks(beforeLLM: { [schema] request, _ in
                var request = request
                request.outputSchema = schema
                return request
            })])
            let out = try await agent.respond(AgentInput(text: "go", thread: "t"))
            XCTAssertEqual(out.text, text)
        }
    }

    // Together and Hugging Face name the normal end of an answer in their own words, and a refusal without a word is none.
    func testACompleteAnswerIsNotTakenForACutOffOrRefusedOne() async throws {
        for path in ["eos", "eos_token", "empty-refusal"] {
            let out = try await ToolAgent(name: "a", llm: client(path)).respond(AgentInput(text: "q", thread: "t"))
            XCTAssertEqual([out.text, out.data?["stopped"].str], ["done", nil], path)
        }
    }

    // Anthropic refuses blank text and needs a limit, which has to leave room for the model's thinking.
    func testAnAnthropicRequestHoldsNoBlankTextAndLeavesRoomForAnAnswer() throws {
        let request = CompletionRequest(messages: [
            Message(role: .user, content: [.text("one")]), Message(role: .assistant, content: [.text(" \n")]), Message(role: .assistant, content: []),
            Message(role: .user, content: [.text(""), .text("two")]), Message(role: .assistant, content: [.text("")], toolCalls: [.init(id: "t", name: "look", arguments: [:])]),
            Message(role: .tool, content: [.text("")], toolCallId: "t")])
        let body = try client("unused", api: .anthropic).body(request)
        XCTAssertEqual(body["messages"], [
            ["role": "user", "content": [["type": "text", "text": "one"]]], ["role": "user", "content": [["type": "text", "text": "two"]]],
            ["role": "assistant", "content": [["type": "tool_use", "id": "t", "name": "look", "input": [:]]]],
            ["role": "user", "content": [["type": "tool_result", "tool_use_id": "t", "content": []]]]])
        XCTAssertEqual(body["max_tokens"], 16_000)
        XCTAssertEqual(try client("unused").body(request)["max_tokens"], .null)
    }

    // Anthropic refuses a conversation that opens with an answer, as a greeting or a history limit can leave it. The answer stays.
    func testAConversationThatOpensWithAnAnswerIsOneThatAnthropicTakes() throws {
        func text(_ role: String, _ text: String) -> JSON { ["role": J(role), "content": [["type": "text", "text": J(text)]]] }
        let rules = Message(role: .system, content: [.text("rules")]), greeting = Message(role: .assistant, content: [.text("Hi! Your name?")])
        let ada = Message(role: .user, content: [.text("Ada")])
        let opened = CompletionRequest(messages: [rules, greeting, ada]), usual = CompletionRequest(messages: [rules, ada, greeting, ada])
        XCTAssertEqual(try client("unused", api: .anthropic).body(opened)["messages"], [text("user", "…"), text("assistant", "Hi! Your name?"), text("user", "Ada")])
        XCTAssertEqual(try client("unused", api: .anthropic).body(usual)["messages"], [text("user", "Ada"), text("assistant", "Hi! Your name?"), text("user", "Ada")])
        XCTAssertEqual(try client("unused").body(opened)["messages"], [["role": "system", "content": "rules"], ["role": "assistant", "content": "Hi! Your name?"],
                                                                       ["role": "user", "content": "Ada"]])
    }

    // Without its last message a conversation ends in the answer before it, which the model would go on writing.
    func testABlankQuestionIsNotLeftOutOfAnAnthropicRequest() throws {
        let earlier = [Message(role: .user, content: [.text("one")]), Message(role: .assistant, content: [.text("1")])]
        for content in [[], [ContentPart.text("")], [.text(" \n"), .text("")]] {
            XCTAssertThrowsError(try client("unused", api: .anthropic).body(CompletionRequest(messages: earlier + [Message(role: .user, content: content)]))) {
                XCTAssertEqual("\($0)", "The last message has no text")
            }
        }
    }

    // The same request would be cut again, so a retry only costs time and tokens. An answer that missed its schema can match the next time.
    func testOnlyAFailureThatCanPassIsSentAgain() async {
        let llm: [(HTTPLLM, String, Int)] = [
            (client("cut-messages", api: .anthropic), "The reply reached its token limit inside a tool call; raise maxTokens", 1),
            (client("cut-early", api: .anthropic), "The reply reached its token limit inside a tool call; raise maxTokens", 1),
            (client("cut-chat"), "The reply reached its token limit inside a tool call; raise maxTokens", 1),
            (client("off-schema", api: .anthropic), "The answer did not match its schema", 3)]
        for (model, message, attempts) in llm {
            let failed = Locked(0)
            let count = Hooks(onError: { _, attempt, _ in failed.v = attempt; return .fail })
            let agent = ToolAgent(name: "a", llm: model, middleware: [count, RetryPolicy(maxAttempts: 3, initialDelay: .zero)])
            do { _ = try await agent.respond(AgentInput(text: "go", thread: "t")); XCTFail(message) } catch { XCTAssertEqual("\(error)", message) }
            XCTAssertEqual(failed.v, attempts, message)
        }
    }

    func testSafeFailures() async {
        for (path, message) in [("failed", "Provider stream error"), ("unauthorized", "Completion HTTP 401")] {
            do { _ = try await client(path, keyed: true).complete(.init(messages: [])); XCTFail(path) }
            catch { XCTAssertEqual(String(describing: error), message) }
        }
    }

    func testEOFInAnEventPreservesOnlyDeliveredDeltas() async {
        for (api, path) in [(HTTPLLM.API.openAI, "truncated"), (.anthropic, "truncated-messages")] {
            let adapter = client(path, api: api)
            let request = CompletionRequest(messages: [])
            var deltas = [String]()
            do {
                for try await event in adapter.stream(request) {
                    if case .textDelta(let text) = event { deltas.append(text) }
                    if case .done = event { XCTFail("Unexpected completion") }
                }
                XCTFail("Expected stream error")
            } catch { XCTAssertEqual(String(describing: error), "Incomplete completion stream") }
            XCTAssertEqual(deltas, ["partial"])
            do { _ = try await adapter.complete(request); XCTFail("Expected completion error") }
            catch { XCTAssertEqual(String(describing: error), "Incomplete completion stream") }
        }
    }

    func testCancellationStopsTheRequestBeforeHeaders() async {
        let adapter = client(UUID().uuidString + "/no-headers")
        let started = expectation(forNotification: .init("started-" + adapter.endpoint.absoluteString), object: nil)
        let stopped = expectation(forNotification: .init("stopped-" + adapter.endpoint.absoluteString), object: nil)
        let task = Task { try await adapter.complete(.init(messages: [])) }
        await fulfillment(of: [started], timeout: 5)
        task.cancel()
        do { _ = try await task.value; XCTFail("Expected cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
        await fulfillment(of: [stopped], timeout: 5)
    }

    func testCancellationStopsTheRequestAfterFirstDelta() async {
        let adapter = client(UUID().uuidString + "/idle", api: .anthropic)
        let delivered = expectation(description: "Received first delta")
        let stopped = expectation(forNotification: .init("stopped-" + adapter.endpoint.absoluteString), object: nil)
        let reader = Task {
            for try await event in adapter.stream(.init(messages: [])) {
                if case .textDelta("partial") = event { delivered.fulfill() }
                if case .done = event { XCTFail("Unexpected completion") }
            }
        }
        await fulfillment(of: [delivered], timeout: 5)
        reader.cancel()
        _ = await reader.result
        await fulfillment(of: [stopped], timeout: 5)
    }
}
