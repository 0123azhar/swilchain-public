// A2AServer: one agent turn at a time; the second message waits in the queue.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainStore
@_spi(Internal) import SwilChainBackends
@_spi(Internal) import SwilChainTools
@_spi(Internal) import SwilChainHTTP
@_spi(Internal) import SwilChainMCP
@_spi(Internal) import SwilChainRAG
@_spi(Internal) import SwilChainMemory
@_spi(Internal) import SwilChainAgents
@_spi(Internal) import SwilChainA2A
import XCTest

final class A2AServerTurnTests: Base {
    /// Records whether two turns ever overlap; each turn suspends so an actor alone would interleave them.
    actor Slow: Agent {
        nonisolated let name = "slow"
        let started = XCTestExpectation(description: "first turn started")
        let secondQueued = XCTestExpectation(description: "second turn queued")
        let (gate, release) = AsyncStream<Void>.makeStream()
        var active = 0, most = 0
        func respond(_ input: AgentInput) async throws -> AgentOutput {
            active += 1
            most = max(most, active)
            if input.text == "one" {
                started.fulfill()
                for await _ in gate { break }
            }
            active -= 1
            return AgentOutput(text: "slow: \(input.text)", engine: "slow")
        }
    }

    struct QueueAudit: Auditor {
        let queued: XCTestExpectation
        func record(_ event: String, actor: String, scope: String?, run: Int?, ref: String?, _ data: JSON) async throws {
            if event == "a2a.message", data["queued"].truthy { queued.fulfill() }
        }
    }

    func testA2AServerRunsOneTurnAtATime() async throws {
        let agent = Slow()
        agent.secondQueued.expectedFulfillmentCount = 2
        let server = A2AServer(card: A2ACard(name: "Slow", description: "Slow.", skills: []), agent: agent, auditor: QueueAudit(queued: agent.secondQueued), waitCap: { 10 })
        @Sendable func send(_ text: String) async -> String {
            let body: JSON = ["jsonrpc": "2.0", "id": 1, "method": "SendMessage", "params": ["message": ["messageId": J(text), "parts": [["text": J(text)]]]]]
            let r = await server.rpc(HTTPRequest(method: "POST", path: "/a2a", body: Data(body.dump().utf8)), client: "c")
            return String(decoding: r.body, as: UTF8.self)
        }
        async let one = send("one")
        await fulfillment(of: [agent.started], timeout: 5)
        async let two = send("two")
        await fulfillment(of: [agent.secondQueued], timeout: 5)
        agent.release.finish()
        let (a, b) = await (one, two)
        XCTAssertTrue(a.contains("slow: one"), a)
        XCTAssertTrue(b.contains("slow: two"), b)
        let most = await agent.most
        XCTAssertEqual(most, 1)
    }

    // The turn after somebody else's starts without the conversation, and the next one sees all of it again.
    func testAnotherClientsTurnInBetweenDoesNotEndAConversation() async throws {
        let llm = ScriptedLLM((1...4).map { ScriptedLLM.say("a\($0)") })
        let agent = ToolAgent(name: "a", llm: llm, conversation: KVConversationMemory(store: KVConversationMemoryTests.Dict()))
        let server = A2AServer(card: A2ACard(name: "A", description: "A.", skills: []), agent: agent, waitCap: { 10 })
        for (client, text) in [("ada", "q1"), ("bob", "q2"), ("ada", "q3"), ("ada", "q4")] {
            let body: JSON = ["jsonrpc": "2.0", "id": 1, "method": "SendMessage", "params": ["message": ["messageId": J(text), "contextId": J(client), "parts": [["text": J(text)]]]]]
            let r = await server.rpc(HTTPRequest(method: "POST", path: "/a2a", body: Data(body.dump().utf8)), client: client)
            XCTAssertTrue(String(decoding: r.body, as: UTF8.self).contains("TASK_STATE_COMPLETED"), text)
        }
        XCTAssertEqual(llm.requests.v.map { $0.messages.map { ToolAgent.text($0) } }, [["q1"], ["q2"], ["q3"], ["q1", "a1", "q3", "a3", "q4"]])
    }
}
