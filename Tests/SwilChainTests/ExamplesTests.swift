import Foundation
import XCTest
@testable import Examples
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainMCP
@_spi(Internal) import SwilChainAgents

private struct ExampleModel: LLM {
    let id = "local:fixture"
    let reply: @Sendable (CompletionRequest) throws -> Message

    func complete(_ request: CompletionRequest) async throws -> Completion {
        let message = try reply(request)
        return Completion(message: message, stopReason: message.toolCalls.isEmpty ? .endTurn : .toolUse,
                          usage: Usage(), model: id)
    }
}

/// Sends `text`, then waits (up to 5 seconds) until its stream is cancelled.
private struct HangsAfterText: LLM {
    let id = "local:hangs"
    let text: String
    func complete(_ request: CompletionRequest) async throws -> Completion { throw SwilError.value("\(id): stream only") }
    func stream(_ request: CompletionRequest) -> AsyncThrowingStream<CompletionEvent, Error> {
        AsyncThrowingStream { [text] c in
            let task = Task {
                c.yield(.textDelta(text))
                do { try await Task.sleep(for: .seconds(5)); c.finish() } catch { c.finish(throwing: error) }
            }
            c.onTermination = { _ in task.cancel() }
        }
    }
}

/// Signals `held` before each model call, then waits (up to 5 seconds) until the turn is cancelled.
private struct HoldBeforeModelCall: AgentMiddleware {
    let held: AsyncStream<Void>.Continuation
    func beforeLLM(_ request: CompletionRequest, context: AgentContext) async throws -> CompletionRequest {
        held.yield()
        try await Task.sleep(for: .seconds(5))
        return request
    }
}

final class ExamplesTests: XCTestCase {
    func testToolAgentExecutesRequestedConversion() async throws {
        let model = ExampleModel { request in
            if let result = request.messages.last, result.role == .tool {
                XCTAssertEqual(result.toolCallId, "conversion")
                return Message(role: .assistant, content: result.content)
            }
            let tool = try XCTUnwrap(request.tools.first)
            return Message(role: .assistant, content: [], toolCalls: [
                ToolCall(id: "conversion", name: tool.name, arguments: ["celsius": 20])
            ])
        }
        let reply = try await convertTemperature(using: model)
        XCTAssertEqual(reply.text, "OK: 68.0 °F")
        XCTAssertEqual(reply.data?["tools"].strings, ["fahrenheit"])
    }

    func testRAGPresentsCitableSourceToModel() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = ExampleModel { request in
            let context = request.messages.flatMap(\.content).compactMap { part -> String? in
                if case .text(let text) = part { return text }
                return nil
            }.joined(separator: "\n")
            XCTAssertTrue(context.contains("[1] Harbor lights"))
            let passage = try XCTUnwrap(context.components(separatedBy: "\n").first { $0.contains("flashes amber") })
            return Message(role: .assistant, content: [.text("\(passage) [1]")])
        }
        let answer = try await askFieldGuide("lighthouse", databasePath: dir.appendingPathComponent("index.db").path, using: model)
        XCTAssertTrue(answer.contains("flashes amber. [1]"))
    }

    func testMCPRunsRegisteredTool() async throws {
        let reply = await makeGreetingServer().handle(["jsonrpc": "2.0", "id": 1, "method": "tools/call",
                                                       "params": ["name": "greet", "arguments": ["name": "Ada"]]])
        XCTAssertEqual(reply?["result"]["content"][0]["text"].str, "OK: Hello, Ada!")
    }

    func testDeclarativeResearcherDelegatesToItsCalculator() async throws {
        let seen = Locked<[String]>([])
        let model = ExampleModel { request in
            let tools = request.tools.map(\.name), context = AgentContext.current.get()
            seen.withValue { $0.append("\(context?.agent ?? "-")@\(context?.thread ?? "-")#\(context?.depth ?? 0): \(tools.joined(separator: ","))") }
            if let result = request.messages.last, result.role == .tool { return Message(role: .assistant, content: result.content) }
            return tools.contains("add")
                ? Message(role: .assistant, content: [], toolCalls: [ToolCall(id: "sum", name: "add", arguments: ["a": 2, "b": 3])])
                : Message(role: .assistant, content: [], toolCalls: [ToolCall(id: "ask", name: "calculator", arguments: ["message": "2 + 3"])])
        }
        let server = makeGreetingServer(), notes = MCPClient("notes", client: "test") { throw SwilError.value("in-process") }
        await notes.setTransport { server.handle($0) ?? [:] }
        let researcher = try await makeResearcher(using: model, notes: notes)
        let reply = try await researcher.respond(AgentInput(text: "What is 2 + 3?", thread: "lab"))
        XCTAssertEqual(reply.text, "OK: calculator\nOK: 5.0")
        XCTAssertEqual(seen.v, ["researcher@lab#1: notes_greet,calculator", "calculator@lab/calculator#2: add",
                                "calculator@lab/calculator#2: add", "researcher@lab#1: notes_greet,calculator"])
    }

    func testChatStreamsAnswersUsesItsTypedToolAndRemembersTheThread() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = MockLLM([
            .toolCall("tip", ["bill": 40, "percent": 20, "people": 2]),
            .respond { r in Message(role: .assistant, content: [.text("Each of you pays " + (toolResults(r).last?.components(separatedBy: "each pays ").last ?? "?"))]) },
            .failure(SwilError.transport("Completion HTTP 529")),                       // retried by the example's RetryPolicy
            .text("You asked me to split a bill."),
        ])
        let out = Locked("")
        try await chat(["Split a 40 bill between two of us with a 20% tip", " ", "What did I ask?"], databasePath: dir.appendingPathComponent("chat.db").path,
                       using: model) { s in out.withValue { $0 += s } }
        XCTAssertEqual(out.v, "Each of you pays 24.00\nYou asked me to split a bill.\n")
        let requests = await model.requests
        XCTAssertEqual(requests.count, 4)
        let schema = try XCTUnwrap(requests[0].tools.first { $0.name == "tip" }).inputSchema.json
        XCTAssertEqual(schema["required"], ["bill"])
        XCTAssertEqual(schema["properties"]["percent"]["description"], "Tip percentage; 15 when not given")
        let replayed = requests[3].messages.filter { $0.role == .user || $0.role == .assistant }.map { m in
            m.content.compactMap { if case .text(let t) = $0 { t } else { nil } }.joined()
        }
        XCTAssertEqual(replayed, ["Split a 40 bill between two of us with a 20% tip", "Each of you pays 24.00", "What did I ask?"])
    }

    // The chat prints each turn's answer once, as `respond` gives it: for a model that only implements complete() (the
    // default stream sends no text), a streamed reply, a reply that says something before it calls a tool, and a retried call
    // whose failed attempt had already sent text.
    func testChatPrintsEachAnswerOnceWhateverTheModelStreamed() async throws {
        func printed(_ model: any LLM) async throws -> String {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: dir) }
            let out = Locked("")
            try await chat(["Hi"], databasePath: dir.appendingPathComponent("chat.db").path, using: model) { s in out.withValue { $0 += s } }
            return out.v
        }
        let doneOnly = try await printed(ExampleModel { _ in Message(role: .assistant, content: [.text("Hello there")]) })
        XCTAssertEqual(doneOnly, "Hello there\n")
        let incremental = try await printed(MockLLM([.text("Hello there")]))
        XCTAssertEqual(incremental, "Hello there\n")
        let tip = ToolCall(id: "t1", name: "tip", arguments: ["bill": 40])
        let preamble = try await printed(MockLLM([.message(Message(role: .assistant, content: [.text("Let me work that out.")], toolCalls: [tip])),
                                                  .text("The tip is 6.00")]))
        XCTAssertEqual(preamble, "The tip is 6.00\n")
        let retried = try await printed(PrefixThenFailLLM(prefix: "Hel", reply: "Hello there"))
        XCTAssertEqual(retried, "Hello there\n")
    }

    // What a display sees for each kind of turn: `write` is the visible answer, `progress` the provisional text in order ("" when
    // it is void). The answer is the one `respond` gives; provisional text is never left showing a step that is over.
    func testShowWritesTheAnswerOnceAndReconcilesProvisionalText() async throws {
        let upper = FunctionGuardrail("upper") { check, _ in if case .output(let s) = check { return .rewrite(s.uppercased()) }; return .allow }
        let block = FunctionGuardrail("final") { check, _ in if case .output = check { return .block("not final") }; return .allow }
        let lookup = FunctionTool(name: "lookup", desc: "look up", params: [.s("q")]) { a in "OK: \(a["q"].s)" }
        let preamble = Message(role: .assistant, content: [.text("Checking.")], toolCalls: [ToolCall(id: "c1", name: "lookup", arguments: ["q": "x"])])
        let cases: [(String, any LLM, [any Guardrail], String, [String])] = [
            ("done-only", DoneOnlyLLM(reply: "draft"), [], "draft\n", []),
            ("incremental", MockLLM([.text("a draft")]), [], "a draft\n", ["a", "a draft", ""]),
            ("tool step", MockLLM([.message(preamble), .text("draft")]), [], "draft\n", ["Checking.", "", "draft", ""]),
            ("rewritten", MockLLM([.text("draft")]), [upper], "DRAFT\n", ["draft", ""]),
            ("blocked", MockLLM([.text("draft")]), [block], "guardrail final blocked the output: not final", ["draft", ""]),
            ("retried", PrefixThenFailLLM(prefix: "dr", reply: "draft"), [], "draft\n", ["dr", "", "draft", ""]),
        ]
        for (name, model, guardrails, answer, provisional) in cases {
            let agent = ToolAgent(name: "a", llm: model, tools: [lookup], guardrails: guardrails, middleware: [RetryPolicy(initialDelay: .zero)])
            var written = "", shown: [String] = []
            do { _ = try await show(agent.stream(AgentInput(text: "x", thread: "t")), write: { written += $0 }, progress: { shown.append($0) }) } catch {
                written = "\(error)"
            }
            XCTAssertEqual(written, answer, name)
            XCTAssertEqual(shown, provisional, name)
        }
    }

    // Cancelling the task that shows a turn, before the model is entered and during a call that has sent text: no answer is
    // written, no provisional text is left showing, nothing is recorded, and in the first case the model is never called.
    func testShowEndsACancelledTurnWithoutAnAnswerBeforeOrDuringTheModelCall() async throws {
        for way in ["before the model", "during the call"] {
            let (reached, signal) = AsyncStream<Void>.makeStream()
            let mock = MockLLM([.text("never")]), history = DictConversation()
            let before = way == "before the model"
            let agent = ToolAgent(name: "a", llm: before ? mock : HangsAfterText(text: "dr"), conversation: history,
                                  middleware: before ? [HoldBeforeModelCall(held: signal)] : [])
            let written = Locked(""), shown = Locked<[String]>([])
            let turn = Task {
                try await show(agent.stream(AgentInput(text: "x", thread: "t")), write: { s in written.withValue { $0 += s } }) { p in
                    shown.withValue { $0.append(p) }
                    if p == "dr" { signal.yield() }
                }
            }
            var it = reached.makeAsyncIterator()
            _ = await it.next()
            turn.cancel()
            do { _ = try await turn.value; XCTFail("\(way): answered") } catch { XCTAssertTrue(error is CancellationError, "\(way): \(error)") }
            XCTAssertEqual(written.v, "", way)
            XCTAssertEqual(shown.v, before ? [] : ["dr", ""], way)
            XCTAssertEqual(try history.history("t").count, 0, way)
            let calls = await mock.requests.count
            XCTAssertEqual(calls, 0, way)
        }
    }

    func testAgentsExchangeMessageOverA2A() async throws {
        let reply = try await harborReport()
        XCTAssertEqual(reply, "Captain's log — Lookout received: Report in.")
    }

    /// That it compiles is half of the test: `Examples` is built in the Swift 6 language mode, like a new app.
    @MainActor func testAnAgentIsBuiltOnTheMainActorAndItsToolsChangeWhatIsThere() async throws {
        let cart = Cart()
        let agent = try await cart.agent(using: MockLLM([.toolCall("add", ["name": "Milk"]), .text("Milk is in the cart.")]))
        let reply = try await agent.respond(AgentInput(text: "Milk, please", thread: "t"))
        XCTAssertEqual(reply.text, "Milk is in the cart.")
        XCTAssertEqual(cart.items, ["Milk"])
    }
}
