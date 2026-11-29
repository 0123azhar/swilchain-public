// ToolAgent built from @AgentBuilder components, and agents as tools (AgentTool, SubAgent): threads, nesting bound, names.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainAgents
import XCTest

private struct Recording: LLM {
    let id = "test:recording"
    let requests = Locked<[CompletionRequest]>([])
    func complete(_ request: CompletionRequest) async throws -> Completion {
        requests.withValue { $0.append(request) }
        return Completion(message: Message(role: .assistant, content: [.text("done")]), stopReason: .endTurn, usage: Usage(), model: id)
    }
}

private actor Echo: Agent {
    nonisolated let name: String
    var inputs: [AgentInput] = []
    init(_ name: String) { self.name = name }
    func respond(_ input: AgentInput) async throws -> AgentOutput {
        inputs.append(input)
        if input.text == "fail" { throw SwilError.runtime("refused") }
        return AgentOutput(text: "\(name) heard \(input.text) in \(input.thread) at depth \(AgentContext.current.get()?.depth ?? 0)", engine: "echo")
    }
}

final class DeclarativeAgentTests: XCTestCase {
    func testComponentsBecomeTheAgentsSettingsToolsAndHistory() async throws {
        let llm = Recording(), history = DictConversation()
        let agent = try await ToolAgent(name: "writer", llm: llm) {
            Instructions("Be brief.")
            Instructions("Use British spelling.")
            ModelSettings(model: "m", effort: "low", maxTokens: 300, temperature: 0.1)
            History(history)
            SubAgent(Echo("editor"), description: "Edits text.")
        }
        _ = try await agent.respond(AgentInput(text: "hello", thread: "t"))
        _ = try await agent.respond(AgentInput(text: "again", thread: "t"))
        let last = try XCTUnwrap(llm.requests.v.last)
        XCTAssertEqual(ToolAgent.text(last.messages[0]), "Be brief.\n\nUse British spelling.")
        XCTAssertEqual(last.messages.map { ToolAgent.text($0) }.suffix(3), ["hello", "done", "again"])
        XCTAssertEqual([last.model, last.effort], ["m", "low"])
        XCTAssertEqual(last.maxTokens, 300)
        XCTAssertEqual(last.temperature, 0.1)
        XCTAssertEqual(last.tools.map(\.name), ["editor"])
        XCTAssertEqual(try history.history("t").count, 4)
    }

    func testAgentToolThreadsNestingAndFailures() async throws {
        let echo = Echo("Copy Editor!")
        let tool = AgentTool(echo, description: "Edits", maxDepth: 2)
        XCTAssertEqual(tool.name, "Copy_Editor_")
        let alone = try await tool.call(["message": "a"])
        XCTAssertEqual(alone, "OK: Copy_Editor_\nCopy Editor! heard a in Copy Editor! at depth 0")
        let nested = try await AgentContext.current.withValue(AgentContext(agent: "lead", thread: "t1", depth: 1)) {
            try await tool.call(["message": "b"])
        }
        XCTAssertEqual(nested, "OK: Copy_Editor_\nCopy Editor! heard b in t1/Copy Editor! at depth 1")
        let deep = try await AgentContext.current.withValue(AgentContext(agent: "lead", thread: "t1", depth: 2)) {
            try await tool.call(["message": "c"])
        }
        XCTAssertEqual(deep, "FAIL: Copy_Editor_: agents are already nested 2 deep (at most 2)")
        let failed = try await tool.call(["message": "fail"])
        XCTAssertEqual(failed, "FAIL: Copy_Editor_: refused")
        let missing = try await tool.call([:])
        XCTAssertEqual(missing, "FAIL: Copy_Editor_: missing argument 'message'")
        let heard = await echo.inputs.map(\.text)
        XCTAssertEqual(heard, ["a", "b", "fail"])
    }

    func testToolAgentTurnSetsAndNestsTheContext() async throws {
        let echo = Echo("inner")
        let llm = ScriptedTool(call: "inner")
        let outer = try await ToolAgent(name: "outer", llm: llm) { SubAgent(echo, description: "Inner agent.") }
        let reply = try await outer.respond(AgentInput(text: "go", thread: "main"))
        XCTAssertEqual(reply.text, "OK: inner\ninner heard go in main/inner at depth 1")
        XCTAssertNil(AgentContext.current.get())
    }
}

/// Calls `call` once with the input text, then answers with the tool's result.
private struct ScriptedTool: LLM {
    let id = "test:scripted"
    let call: String
    func complete(_ request: CompletionRequest) async throws -> Completion {
        if let result = request.messages.last, result.role == .tool {
            return Completion(message: Message(role: .assistant, content: result.content), stopReason: .endTurn, usage: Usage(), model: id)
        }
        let text = ToolAgent.text(request.messages.last!)
        return Completion(message: Message(role: .assistant, content: [], toolCalls: [ToolCall(id: "1", name: call, arguments: ["message": J(text)])]),
                          stopReason: .toolUse, usage: Usage(), model: id)
    }
}
