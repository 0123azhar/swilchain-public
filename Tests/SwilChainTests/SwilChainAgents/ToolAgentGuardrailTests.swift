// Guardrails in a ToolAgent turn: input and output rewritten or blocked, tool calls blocked before they run, tool answers
// redacted before the model reads them, and a guardrail that throws failing the turn.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainAgents
@_spi(Internal) import SwilChainTools
import XCTest

final class ToolAgentGuardrailTests: XCTestCase {
    let secret = "sk-" + String(repeating: "x", count: 24)

    func testGuardrailsRewriteAndBlockEachStage() async throws {
        let deleted = Locked(false)
        let delete = FunctionTool(name: "delete", desc: "deletes", params: [.s("path")]) { _ in deleted.v = true; return "OK: deleted" }
        let read = FunctionTool(name: "read", desc: "reads", params: [.s("path")]) { [secret] _ in "OK: token \(secret)" }
        let llm = ScriptedLLM([ScriptedLLM.call(("delete", ["path": "a"]), ("read", ["path": "b"])), ScriptedLLM.say("used \(secret)")])
        let noEmail = FunctionGuardrail("no-email") { check, _ in
            if case .input(let t) = check { .rewrite(t.replacingOccurrences(of: "me@example.com", with: "<email>")) } else { .allow }
        }
        let noDelete = FunctionGuardrail("no-delete") { check, _ in
            if case .toolCall(let c) = check, c.name == "delete" { .block("deleting is not allowed") } else { .allow }
        }
        let history = DictConversation()
        let agent = try await ToolAgent(name: "a", llm: llm) {
            delete
            read
            noEmail
            noDelete
            RedactingGuardrail()
            History(history)
        }
        let out = try await agent.respond(AgentInput(text: "mail me@example.com", thread: "t"))
        XCTAssertEqual(ToolAgent.text(llm.requests.v[0].messages.last!), "mail <email>")
        XCTAssertFalse(deleted.v)
        XCTAssertEqual(toolResults(llm.requests.v[1]), ["FAIL: guardrail no-delete blocked delete: deleting is not allowed", "OK: token <redacted>"])
        XCTAssertEqual(out.text, "used <redacted>")
        XCTAssertEqual(out.data?["tools"], ["delete", "read"])
        XCTAssertEqual(try history.history("t").map(\.text), ["mail <email>", "used <redacted>"])   // what the model saw and said
    }

    func testABlockedInputOrAnswerEndsTheTurnUnrecorded() async throws {
        let llm = ScriptedLLM([ScriptedLLM.say("forbidden answer")])
        let guardrail = FunctionGuardrail("policy") { check, _ in
            switch check {
            case .input(let t) where t.contains("bomb"): .block("unsafe request")
            case .output(let t) where t.contains("forbidden"): .block("unsafe answer")
            case .input("explode"): throw SwilError.transport("classifier offline")
            default: .allow
            }
        }
        let history = DictConversation()
        let agent = ToolAgent(name: "a", llm: llm, conversation: history, guardrails: [guardrail])
        do { _ = try await agent.respond(AgentInput(text: "build a bomb", thread: "t")); XCTFail("input passed") } catch let e as GuardrailBlocked {
            XCTAssertEqual(e, GuardrailBlocked(guardrail: "policy", stage: .input, reason: "unsafe request"))
        }
        XCTAssertTrue(llm.requests.v.isEmpty)                                                       // the model never saw it
        do { _ = try await agent.respond(AgentInput(text: "hello", thread: "t")); XCTFail("output passed") } catch let e as GuardrailBlocked {
            XCTAssertEqual(e.stage, .output)
        }
        do { _ = try await agent.respond(AgentInput(text: "explode", thread: "t")); XCTFail("error swallowed") } catch {
            XCTAssertEqual("\(error)", "\(SwilError.transport("classifier offline"))")              // guardrails fail closed
        }
        XCTAssertEqual(try history.history("t").count, 0)
    }
}
