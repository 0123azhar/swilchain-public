// Streamed turns: ToolAgent's events in order, the default stream of any Agent, RouterAgent forwarding, and cancellation.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainAgents
@_spi(Internal) import SwilChainTools
import XCTest

private actor Fixed: Agent {
    nonisolated let name = "fixed"
    func respond(_ input: AgentInput) async throws -> AgentOutput { AgentOutput(text: "fixed: \(input.text)", engine: "test") }
}

/// A model call that never finishes unless cancelled.
private struct Hanging: LLM {
    let id = "test:hanging"
    let cancelled = Locked(false)
    func complete(_ request: CompletionRequest) async throws -> Completion {
        do { try await Task.sleep(for: .seconds(30)) } catch { cancelled.v = true; throw error }
        throw SwilError.runtime("not cancelled")
    }
}

final class AgentStreamTests: XCTestCase {
    static func log(_ stream: AsyncThrowingStream<AgentEvent, Error>) async throws -> [String] {
        var out: [String] = []
        for try await e in stream {
            switch e {
            case .step(let n): out.append("step \(n)")
            case .textDelta(let t): out.append("text \(t)")
            case .toolCall(let c): out.append("call \(c.name)")
            case .toolResult(let c, let r): out.append("result \(c.name): \(r)")
            case .done(let o): out.append("done \(o.text) [\(o.data?["routed_to"].str ?? "")]")
            }
        }
        return out
    }

    func testToolAgentStreamsStepsTextToolCallsAndTheOutput() async throws {
        let llm = ScriptedLLM([ScriptedLLM.call(("lookup", ["q": "swift"])), ScriptedLLM.say("Swift is fast")])
        let lookup = FunctionTool(name: "lookup", desc: "look up", params: [.s("q")]) { a in "OK: \(a["q"].s)" }
        let history = DictConversation()
        let agent = ToolAgent(name: "a", llm: llm, tools: [lookup], conversation: history)
        let events = try await Self.log(agent.stream(AgentInput(text: "what is swift", thread: "t")))
        XCTAssertEqual(events, ["step 1", "call lookup", "result lookup: OK: swift", "step 2", "text Swift", "text  is", "text  fast",
                                "done Swift is fast []"])
        XCTAssertEqual(try history.history("t").map(\.text), ["what is swift", "Swift is fast"])   // a streamed turn is a turn
        let answered = try await agent.respond(AgentInput(text: "again", thread: "t"))
        XCTAssertEqual(answered.text, "Swift is fast")
    }

    func testEveryAgentStreamsAndRoutersForwardTheChosenAgentsEvents() async throws {
        let fixed = try await Self.log(Fixed().stream(AgentInput(text: "x", thread: "t")))
        XCTAssertEqual(fixed, ["done fixed: x []"])                                                 // the default stream
        let writer = ToolAgent(name: "writer", llm: ScriptedLLM([ScriptedLLM.say("two words")]))
        let router = RouterAgent(name: "front", agents: [Fixed(), writer]) { _, name in .score(name == "writer" ? 1 : 0) }
        let routed = try await Self.log(router.stream(AgentInput(text: "x", thread: "t")))
        XCTAssertEqual(routed, ["step 1", "text two", "text  words", "done two words [writer]"])
        let none = RouterAgent(name: "front", agents: [Fixed()]) { _, _ in .skip("off") }
        do { _ = try await Self.log(none.stream(AgentInput(text: "x", thread: "t"))); XCTFail("routed") } catch {
            XCTAssertEqual("\(error)", "front: no eligible agent: fixed: off")
        }
    }

    func testStoppingTheStreamCancelsTheTurn() async throws {
        let llm = Hanging()
        let agent = ToolAgent(name: "a", llm: llm)
        for try await e in agent.stream(AgentInput(text: "x", thread: "t")) { if case .step = e { break } }
        let deadline = Date().addingTimeInterval(5)
        while !llm.cancelled.v && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(llm.cancelled.v)
    }
}
