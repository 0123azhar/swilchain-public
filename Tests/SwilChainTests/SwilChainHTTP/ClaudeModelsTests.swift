// What the Messages API of today asks of an agent: signed reasoning goes back unchanged, one message holds all results of a reply, and what a model refuses
// is not sent to it. A server that follows a script records what it is sent.
import Foundation
import XCTest
@testable @_spi(Internal) import SwilChainHTTP
@_spi(Internal) import SwilChainAgents
@_spi(Internal) import SwilChainCore

private struct Reply: Sendable {
    var status = 200, headers: [String: String] = [:], frames: [String] = [], body = ""

    static func says(_ text: String) -> Reply {
        Reply(frames: [#"{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}"#,
                       #"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"\#(text)"}}"#,
                       #"{"type":"content_block_stop","index":0}"#, #"{"type":"message_delta","delta":{"stop_reason":"end_turn"}}"#, #"{"type":"message_stop"}"#])
    }

    /// Reasoning, a word to the user, more reasoning that the provider keeps to itself, and two calls.
    static let thinks = Reply(frames: [
        #"{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":"","signature":""}}"#,
        #"{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"First the "}}"#,
        #"{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"harbour."}}"#,
        #"{"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"c2lnbmVk"}}"#,
        #"{"type":"content_block_stop","index":0}"#,
        #"{"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}"#,
        #"{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"I look."}}"#,
        #"{"type":"content_block_start","index":2,"content_block":{"type":"redacted_thinking","data":"b3BhcXVl"}}"#,
        #"{"type":"content_block_start","index":3,"content_block":{"type":"tool_use","id":"a","name":"look","input":{}}}"#,
        #"{"type":"content_block_delta","index":3,"delta":{"type":"input_json_delta","partial_json":"{\"at\":\"Oban\"}"}}"#,
        #"{"type":"content_block_start","index":4,"content_block":{"type":"tool_use","id":"b","name":"look","input":{}}}"#,
        #"{"type":"content_block_delta","index":4,"delta":{"type":"input_json_delta","partial_json":"{\"at\":\"nowhere\"}"}}"#,
        #"{"type":"message_delta","delta":{"stop_reason":"tool_use"}}"#, #"{"type":"message_stop"}"#])
    static let blocks: JSON = [
        ["type": "thinking", "thinking": "First the harbour.", "signature": "c2lnbmVk"], ["type": "text", "text": "I look."], ["type": "redacted_thinking", "data": "b3BhcXVl"],
        ["type": "tool_use", "id": "a", "name": "look", "input": ["at": "Oban"]], ["type": "tool_use", "id": "b", "name": "look", "input": ["at": "nowhere"]]]

    static func refuses(_ status: Int, _ type: String, _ message: String, _ headers: [String: String] = [:]) -> Reply {
        Reply(status: status, headers: headers, body: (["type": "error", "error": ["type": J(type), "message": J(message)], "request_id": "req_1"] as JSON).dump())
    }
}

private final class ScriptedServer: URLProtocol {
    /// Per path: the answers that are left, and the requests so far.
    static let scripts = Locked<[String: (left: [Reply], sent: [JSON])]>([:])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var data = Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let n = stream.read(&buffer, maxLength: buffer.count), n > 0 { data.append(contentsOf: buffer[..<n]) }
            stream.close()
        }
        let path = request.url!.lastPathComponent, body = JSON.parse(String(decoding: data, as: UTF8.self)) ?? .null
        var next: Reply?
        Self.scripts.withValue { all in
            all[path]?.sent.append(body)
            if all[path]?.left.isEmpty == false { next = all[path]?.left.removeFirst() }
        }
        guard let reply = next else { client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse)); return }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: nil, headerFields: reply.headers)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((reply.body + reply.frames.map { "data: " + $0 + "\n\n" }.joined()).utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class ClaudeModelsTests: XCTestCase {
    private static let opus = "claude-opus-5-6"

    private func model(_ replies: Reply..., name: String = ClaudeModelsTests.opus) -> (llm: HTTPLLM, sent: () -> [JSON]) {
        let path = UUID().uuidString, config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ScriptedServer.self]
        ScriptedServer.scripts.withValue { $0[path] = (replies, []) }
        addTeardownBlock { ScriptedServer.scripts.withValue { $0[path] = nil } }
        return (HTTPLLM(api: .anthropic, model: name, endpoint: URL(string: "https://offline.invalid/" + path)!, configuration: config, rates: { _ in nil }, credential: { "stub-secret" }),
                { ScriptedServer.scripts.v[path]?.sent ?? [] })
    }

    private let look = FunctionTool(name: "look", desc: "Looks at a harbour", params: [.s("at")]) { args in
        guard args["at"].s != "nowhere" else { throw SwilError.value("no such harbour") }
        return "OK: calm at \(args["at"].s)"
    }

    private func ask(_ llm: HTTPLLM, _ middleware: [any AgentMiddleware] = []) async throws -> AgentOutput {
        try await ToolAgent(name: "a", llm: llm, tools: [look], middleware: middleware).respond(AgentInput(text: "How is the sea?", thread: "t"))
    }

    private func body(_ r: CompletionRequest, _ name: String = ClaudeModelsTests.opus) throws -> JSON { try model(name: name).llm.body(r) }

    // Without its reasoning the model starts to think anew after every tool call, and a part of it is a 400.
    func testReasoningGoesBackUnchangedAndInItsOrder() async throws {
        let (llm, sent) = model(.thinks, .says("Calm."))
        let out = try await ask(llm)
        XCTAssertEqual(out.text, "Calm.")
        XCTAssertEqual(sent().count, 2)
        XCTAssertEqual(sent()[1]["messages"][1], ["role": "assistant", "content": Reply.blocks])
        XCTAssertEqual(sent()[1]["messages"][0], sent()[0]["messages"][0])
    }

    // Two messages for two results teach the model to call one tool at a time.
    func testTheResultsOfOneReplyGoBackInOneMessage() async throws {
        let (llm, sent) = model(.thinks, .says("Calm."))
        _ = try await ask(llm)
        let messages = sent()[1]["messages"].arr
        XCTAssertEqual(messages.map { $0["role"].s }, ["user", "assistant", "user"])
        XCTAssertEqual(messages.last?["content"].arr.map { $0["tool_use_id"].s }, ["a", "b"])
        XCTAssertEqual(messages.last?["content"].arr.map { $0["is_error"] }, [.null, true])
    }

    // What a hook made of the answer is what goes on record. The provider's own version, with reasoning about the old one, does not come back.
    func testAChangedAnswerGoesBackWithoutTheReasoning() async throws {
        let (llm, sent) = model(.thinks, .says("Calm."))
        _ = try await ask(llm, [Hooks(afterLLM: { completion, _ in
            var c = completion
            if !c.message.toolCalls.isEmpty { c.message.content = [.text("I look it up.")] }
            return c
        })])
        XCTAssertEqual(sent()[1]["messages"][1]["content"].arr.map { $0["type"].s }, ["text", "tool_use", "tool_use"])
        XCTAssertEqual(sent()[1]["messages"][1]["content"][0]["text"], "I look it up.")
    }

    // Reasoning is signed for what stood before it. When a hook shortens the conversation, the provider refuses it, and the turn was lost.
    func testReasoningThatNoLongerFitsIsLeftOutOnce() async throws {
        let (llm, sent) = model(.thinks, .refuses(400, "invalid_request_error", "messages.1.content.0: Invalid `signature` in `thinking` block."), .says("Calm."))
        let out = try await ask(llm)
        XCTAssertEqual(out.text, "Calm.")
        XCTAssertEqual(sent().map { $0["messages"][1]["content"].arr.map { $0["type"].s } }, [
            [], ["thinking", "text", "redacted_thinking", "tool_use", "tool_use"], ["text", "tool_use", "tool_use"]])
    }

    func testABadRequestIsNotSentTwice() async throws {
        let (llm, sent) = model(.refuses(400, "invalid_request_error", "max_tokens: 1 is too small"))
        do { _ = try await ask(llm); XCTFail("Expected an error") } catch { XCTAssertEqual("\(error)", "Completion HTTP 400: invalid_request_error: max_tokens: 1 is too small") }
        XCTAssertEqual(sent().count, 1)
        let (again, asked) = model(.thinks, .refuses(400, "invalid_request_error", "one"), .refuses(400, "invalid_request_error", "two"), .says("no"))
        do { _ = try await ask(again); XCTFail("Expected an error") } catch { XCTAssertEqual("\(error)", "Completion HTTP 400: invalid_request_error: two") }
        XCTAssertEqual(asked().count, 3)
    }

    // A call that a refusal cut off must not run, and is no reason to ask again.
    func testARefusalEndsTheTurnAlsoInTheMiddleOfACall() async throws {
        let cut = Reply(frames: [#"{"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"a","name":"look","input":{}}}"#,
                                 #"{"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"{\"at\":\"Ob"}}"#,
                                 #"{"type":"message_delta","delta":{"stop_reason":"refusal"}}"#, #"{"type":"message_stop"}"#])
        let c = try await model(cut).llm.complete(CompletionRequest(messages: [Message(role: .user, content: [.text("go")])]))
        XCTAssertEqual(c.message.toolCalls.count, 0)
        guard case .refusal = c.stopReason else { return XCTFail("\(c.stopReason)") }
    }

    private let user = Message(role: .user, content: [.text("go")])
    private var spec: ToolSpec { ToolSpec(name: "look", description: "d", inputSchema: JSONSchema(raw: ["type": "object"])) }

    // From 5.5 on a model chooses its tools itself and answers a forced choice with a 400. It is told instead, and what it was told stays in the conversation:
    // the reasoning that follows is signed for it.
    func testAForcedToolIsAnInstructionForModelsThatTakeNoOrder() async throws {
        let forced = CompletionRequest(messages: [user], tools: [spec], toolChoice: .tool("look"))
        for name in ["claude-opus-5-6", "claude-sonnet-5-5", "claude-fable-5-2", "us.anthropic.claude-mythos-5-1-v1:0"] {
            let b = try body(forced, name)
            XCTAssertEqual(b["tool_choice"], ["type": "auto"], name)
            XCTAssertEqual(b["messages"].arr.map { $0["role"].s }, ["user", "system"], name)
            XCTAssertTrue(b["messages"][1]["content"].s.contains("`look`"), name)
        }
        for name in ["claude-opus-5", "claude-sonnet-4-5-20250929", "claude-haiku-5-5", "claude-opus-4-20250514", "claude-3-5-sonnet-20241022", "local"] {
            let b = try body(forced, name)
            XCTAssertEqual(b["tool_choice"], ["type": "tool", "name": "look"], name)
            XCTAssertEqual(b["messages"].arr.count, 1, name)
        }
        let asked = Locked(0), (llm, sent) = model(.thinks, .says("Calm."))
        _ = try await ask(llm, [Hooks(beforeLLM: { request, _ in
            var r = request
            asked.withValue { $0 += 1 }
            if asked.v == 1 { r.toolChoice = .required }
            return r
        })])
        XCTAssertEqual(sent()[1]["messages"].arr.map { $0["role"].s }, ["user", "system", "assistant", "user"])
        XCTAssertEqual(sent()[1]["messages"][1], sent()[0]["messages"][1])
        XCTAssertEqual(sent()[1]["messages"][2]["content"], Reply.blocks)
    }

    func testATemperatureGoesOnlyToModelsThatTakeOne() throws {
        let r = CompletionRequest(messages: [user], temperature: 0.2)
        for name in ["claude-opus-5-6", "claude-opus-4-7", "claude-sonnet-5", "claude-haiku-5-5", "claude-fable-5"] { XCTAssertEqual(try body(r, name)["temperature"], .null, name) }
        for name in ["claude-opus-4-6", "claude-sonnet-4-6", "claude-haiku-4-5", "claude-opus-4-20250514", "claude-3-5-haiku-latest", "local"] { XCTAssertEqual(try body(r, name)["temperature"], 0.2, name) }
    }

    // Reasoning counts as output. 16,000 tokens ended long answers of the present models, and the older ones take no more than 32,000.
    func testTheLimitFitsTheModel() throws {
        for (name, limit) in [("claude-opus-5-6", 64_000), ("claude-haiku-4-5", 64_000), ("claude-opus-4-1-20250805", 16_000), ("local", 16_000)] {
            XCTAssertEqual(try body(CompletionRequest(messages: [user]), name)["max_tokens"].int, limit, name)
        }
        XCTAssertEqual(try body(CompletionRequest(messages: [user], maxTokens: 300))["max_tokens"], 300)
    }

    // Each step of an agent sends everything before it once more: at a twentieth of the price when it is marked. A single question would only pay for the mark.
    func testWhatIsSentAgainIsCached() throws {
        let rules = Message(role: .system, content: [.text("rules")]), mark: JSON = ["type": "ephemeral"]
        let agent = try body(CompletionRequest(messages: [rules, user], tools: [spec]))
        XCTAssertEqual(agent["cache_control"], mark)
        XCTAssertEqual(agent["system"], [["type": "text", "text": "rules", "cache_control": mark]])
        let talk = try body(CompletionRequest(messages: [user, Message(role: .assistant, content: [.text("yes")]), user]))
        XCTAssertEqual(talk["cache_control"], mark)
        let question = try body(CompletionRequest(messages: [rules, user]))
        XCTAssertEqual(question["cache_control"], .null)
        XCTAssertEqual(question["system"], [["type": "text", "text": "rules"]])
        XCTAssertEqual(try body(CompletionRequest(messages: [rules, user], tools: [spec]), "local")["cache_control"], .null, "another server may not know the field")
    }

    // "Completion HTTP 400" was all there was to go on. The text of the provider can repeat the key, so then it stays out.
    func testAFailureSaysWhy() async throws {
        let question = CompletionRequest(messages: [user])
        for (reply, text) in [
            (Reply.refuses(429, "rate_limit_error", "This request would exceed\nyour rate limit", ["Retry-After": "20"]), "Completion HTTP 429: rate_limit_error: This request would exceed your rate limit (retry after 20 s)"),
            (.refuses(401, "authentication_error", "invalid x-api-key sk-ant-1234"), "Completion HTTP 401: authentication_error"),
            (.refuses(400, "invalid_request_error", "do not send stub-secret here"), "Completion HTTP 400: invalid_request_error"),
            (Reply(status: 502, body: "<html>Bad gateway</html>"), "Completion HTTP 502"),
            (Reply(frames: [#"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#]), "Provider stream error: overloaded_error: Overloaded"),
        ] {
            do { _ = try await model(reply).llm.complete(question); XCTFail(text) } catch { XCTAssertEqual("\(error)", text) }
        }
    }

    func testAProviderThatNamesATimeIsGivenIt() async throws {
        let p = RetryPolicy(maxAttempts: 3, initialDelay: .seconds(1), maxDelay: .seconds(8)), context = AgentContext(agent: "a", thread: "t", depth: 0)
        func delay(_ text: String) async -> Duration? { if case .retry(let after) = await p.onError(SwilError.transport(text), attempt: 1, context: context) { after } else { nil } }
        let asked = [await delay("Completion HTTP 429: rate_limit_error: slow down (retry after 20 s)"), await delay("Completion HTTP 529: overloaded_error: busy"),
                     await delay("Completion HTTP 429: rate_limit_error: slow down (retry after 3600 s)"),
                     await delay("Completion HTTP 429: rate_limit_error (enforced_spend_limit_reached): the monthly limit is reached")]
        XCTAssertEqual(asked, [.seconds(20), .seconds(1), nil, nil])
    }

    func testAHostedOrALocalModelIsOneLine() {
        let claude = HTTPLLM.claude("claude-opus-5-6"), local = HTTPLLM.local("llama3.2"), other = HTTPLLM.local("m", server: URL(string: "http://mini.local:1234/")!)
        XCTAssertEqual(claude.id, "anthropic:claude-opus-5-6")
        XCTAssertEqual(claude.endpoint.absoluteString, "https://api.anthropic.com/v1/messages")
        XCTAssertEqual(local.endpoint.absoluteString, "http://localhost:11434/v1/chat/completions")
        XCTAssertEqual(other.endpoint.absoluteString, "http://mini.local:1234/v1/chat/completions")
    }
}
