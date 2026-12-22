// What a ToolAgent turn makes of a reply that is not a plain answer (refused, cut off, empty, JSON), of a tool result over the
// limit, and of a stored conversation that a provider would not accept.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainAgents
@_spi(Internal) import SwilChainMemory
import XCTest

final class ToolAgentAnswerTests: XCTestCase {
    /// Runs a turn that must throw, and returns the error's text.
    private func failure(_ agent: ToolAgent, _ text: String, line: UInt = #line) async -> String {
        do {
            let out = try await agent.respond(AgentInput(text: text, thread: "t"))
            XCTFail("answered: \(out.text)", line: line)
            return ""
        } catch { return "\(error)" }
    }

    private func texts(_ request: CompletionRequest) -> [String] { request.messages.map { ToolAgent.text($0) } }

    // A refusal used to be an empty answer. It was stored, and since providers refuse a message without text, every later turn of the
    // thread failed.
    func testARefusalThrowsAndTheConversationGoesOn() async throws {
        let llm = ScriptedLLM([ScriptedLLM.say(""), ScriptedLLM.say("Not with this."), ScriptedLLM.say("hello")], stops: [.refusal, .refusal])
        let history = DictConversation()
        let agent = ToolAgent(name: "a", llm: llm, conversation: history)
        let silent = await failure(agent, "one"), spoken = await failure(agent, "two")
        XCTAssertEqual([silent, spoken], ["a: the model refused to answer", "a: the model refused to answer: Not with this."])
        XCTAssertEqual(try history.history("t").count, 0)
        let out = try await agent.respond(AgentInput(text: "three", thread: "t"))
        XCTAssertEqual(out.text, "hello")
        XCTAssertEqual(texts(llm.requests.v[2]), ["three"])
    }

    func testAnAnswerThatWasCutOffSaysSo() async throws {
        let llm = ScriptedLLM([ScriptedLLM.say("The first half"), ScriptedLLM.say(""), ScriptedLLM.say("all of it")], stops: [.maxTokens, .maxTokens])
        let history = DictConversation()
        let agent = ToolAgent(name: "a", llm: llm, conversation: history)
        let half = try await agent.respond(AgentInput(text: "one", thread: "t"))
        XCTAssertEqual([half.text, half.data?["stopped"].str], ["The first half", "max_tokens"])
        let nothing = await failure(agent, "two")
        XCTAssertEqual(nothing, "a: the reply was cut off (max_tokens) before it said anything; raise maxTokens")
        XCTAssertEqual(try history.history("t").map(\.text), ["one", "The first half"])
        let whole = try await agent.respond(AgentInput(text: "three", thread: "t"))
        XCTAssertEqual(whole.text, "all of it")
        XCTAssertEqual(whole.data?["stopped"], .null)

        // An agent that asked another one reads that the answer is a part.
        let inner = ToolAgent(name: "inner", llm: ScriptedLLM([ScriptedLLM.say("The first half")], stops: [.other("pause")]))
        let passedOn = try await AgentTool(inner, description: "i").call(["message": "x"])
        XCTAssertEqual(passedOn, "OK: inner\nThe first half\n... cut off here (pause): the answer is not complete")
    }

    // The last call of a reply that hit the token limit can miss half of its arguments.
    func testToolCallsThatWereCutOffDoNotRun() async throws {
        for (stop, hint) in [(StopReason.maxTokens, "(max_tokens) before it finished its tool calls; raise maxTokens"),
                             (.other("model_context_window_exceeded"), "(model_context_window_exceeded) before it finished its tool calls")] {
            let written = Locked<[String]>([])
            let write = FunctionTool(name: "write", desc: "writes", params: [.s("text")]) { a in written.withValue { $0.append(a["text"].s) }; return "OK: written" }
            let llm = ScriptedLLM([ScriptedLLM.call(("write", ["text": "half a fi"])), ScriptedLLM.say("done")], stops: [stop])
            let error = await failure(ToolAgent(name: "a", llm: llm, tools: [write]), "go")
            XCTAssertEqual(error, "a: the reply was cut off \(hint)")
            XCTAssertEqual(written.v, [])
        }
    }

    // The history limit cuts between a question and its answer, and Anthropic refuses a conversation that starts with an answer.
    func testALongConversationStillStartsWithTheUser() async throws {
        let llm = ScriptedLLM([ScriptedLLM.say("a1"), ScriptedLLM.say("a2"), ScriptedLLM.say("a3")])
        let agent = ToolAgent(name: "a", llm: llm, conversation: KVConversationMemory(store: KVConversationMemoryTests.Dict(), limit: 3))
        for i in 1...3 { _ = try await agent.respond(AgentInput(text: "q\(i)", thread: "t")) }
        XCTAssertEqual(llm.requests.v.map(texts), [["q1"], ["q1", "a1", "q2"], ["q2", "a2", "q3"]])
    }

    func testAStoredEmptyAnswerIsNotSentAgain() async throws {
        let llm = ScriptedLLM([ScriptedLLM.say("a2")]), history = DictConversation()
        try history.append("t", [ChatTurn(role: "user", text: "q1", at: 1), ChatTurn(role: "assistant", text: " \n", at: 2)])   // as 0.4.1 stored a refusal
        _ = try await ToolAgent(name: "a", llm: llm, conversation: history).respond(AgentInput(text: "q2", thread: "t"))
        XCTAssertEqual(texts(llm.requests.v[0]), ["q1", "q2"])
    }

    func testAFreshTurnStartsTheConversationOver() async throws {
        let llm = ScriptedLLM([ScriptedLLM.say("a1"), ScriptedLLM.say("a2"), ScriptedLLM.say("a3")])
        let memory = KVConversationMemory(store: KVConversationMemoryTests.Dict())
        let agent = ToolAgent(name: "a", llm: llm, conversation: memory)
        for i in 1...3 { _ = try await agent.respond(AgentInput(text: "q\(i)", thread: "t", fresh: i == 2)) }
        XCTAssertEqual(llm.requests.v.map(texts), [["q1"], ["q2"], ["q2", "a2", "q3"]])
        let kept = try await memory.history("t")
        XCTAssertEqual(kept.map(\.text), ["q1", "a1", "q2", "a2", "q3", "a3"])          // nothing is deleted
    }

    func testInputGuardrailsCheckTheDataToo() async throws {
        let policy = FunctionGuardrail("policy") { check, _ in
            guard case .input(let t) = check else { return .allow }
            if t.contains("Zündschnur") { return .block("unsafe request") }
            if t.contains("drop") { return .rewrite("(left out)") }
            return .rewrite(t.replacingOccurrences(of: "me@example.com", with: "<email>"))
        }
        let llm = ScriptedLLM([ScriptedLLM.say("ok")])
        let agent = ToolAgent(name: "a", llm: llm, guardrails: [policy])
        let safe: [JSON] = [["from": "me@example.com", "n": 1], ["note": "drop this"]]
        for data in safe { _ = try await agent.respond(AgentInput(text: "read it", thread: "t", data: data)) }
        XCTAssertEqual(texts(llm.requests.v[0]), [#"read it"# + "\n" + #"{"from":"<email>","n":1}"#])
        XCTAssertEqual(texts(llm.requests.v[1]), [#"read it"# + "\n" + #""(left out)""#])
        do { _ = try await agent.respond(AgentInput(text: "read it", thread: "t", data: ["plan": "eine Zündschnur"])); XCTFail("the data passed") } catch let e as GuardrailBlocked {
            XCTAssertEqual(e, GuardrailBlocked(guardrail: "policy", stage: .input, reason: "unsafe request"))
        }
        XCTAssertEqual(llm.requests.v.count, 2)
    }

    func testAnAnswerInJSONIsTheAgentsText() async throws {
        let history = DictConversation()
        let agent = ToolAgent(name: "a", llm: ScriptedLLM([Message(role: .assistant, content: [.json(["name": "Übung", "sum": 3])])]), conversation: history)
        let out = try await agent.respond(AgentInput(text: "add", thread: "t"))
        XCTAssertEqual(out.text, #"{"name":"Übung","sum":3}"#)
        XCTAssertEqual(try history.history("t").map(\.text), ["add", #"{"name":"Übung","sum":3}"#])
    }

    func testAToolResultOverTheLimitSaysThatItIsAPart() async throws {
        let read = FunctionTool(name: "read", desc: "reads", params: [.s("n")]) { a in "OK: " + String(repeating: "x", count: Int(a["n"].s) ?? 0) }
        let llm = ScriptedLLM([ScriptedLLM.call(("read", ["n": "196"]), ("read", ["n": "197"])), ScriptedLLM.say("done")])
        _ = try await ToolAgent(name: "a", llm: llm, tools: [read], settings: .init(toolResultChars: 200)).respond(AgentInput(text: "go", thread: "t"))
        let seen = toolResults(llm.requests.v[1]), note = "\n... cut here: the whole result has 201 characters"
        XCTAssertEqual(seen, ["OK: " + String(repeating: "x", count: 196), "OK: " + String(repeating: "x", count: 196 - note.count) + note])
        XCTAssertEqual(seen.map(\.count), [200, 200])
    }

    // An event keeps 128 links. The retry that explains a model call used to be the last of them and went missing first.
    func testAModelRetryAfterManyToolResultsStillNamesItsCause() async throws {
        let read = FunctionTool(name: "read", desc: "reads", params: []) { _ in "OK: read" }
        let calls = (0..<130).map { ToolCall(id: "c\($0)", name: "read", arguments: [:]) }
        let model = MockLLM([.message(Message(role: .assistant, content: [], toolCalls: calls)), .failure(SwilError.transport("busy")), .text("done")])
        let agent = ToolAgent(name: "a", llm: model, tools: [read], middleware: [RetryPolicy(maxAttempts: 2, initialDelay: .zero)])
        let capture = CaptureSession()
        _ = try await capture.run { try await agent.respond(AgentInput(text: "go", thread: "t")) }
        let a = capture.finalize(), again = try XCTUnwrap(a.events(.modelRequested).last)
        XCTAssertEqual(again.attempt, 2)
        XCTAssertEqual(again.link(.enabledBy)?.target, a.events(.modelRetry).first?.id)
        XCTAssertNotNil(again.link(.enabledBy)?.target)
    }
}
