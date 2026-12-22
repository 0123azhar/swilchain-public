// RemoteAgent: discovering an A2A agent's card while an agent is built, and calling it as a tool. What other agents may answer: a
// message instead of a task, a question, data and files, a long text.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainAgents
@_spi(Internal) import SwilChainA2A
import XCTest

private actor Lookout: Agent {
    nonisolated let name = "lookout"
    func respond(_ input: AgentInput) async throws -> AgentOutput { AgentOutput(text: "seen: \(input.text)", engine: name) }
}

final class RemoteAgentTests: XCTestCase {
    func testRemoteAgentDiscoversTheCardAndAnswersAsATool() async throws {
        let server = A2AServer(card: A2ACard(name: "Look Out", description: "Watches the harbor.", skills: []), agent: Lookout())
        let listener = try await server.listen(port: 0, queue: DispatchQueue(label: "remote.agent.test"))
        defer { listener.cancel() }
        let c = try await AgentConfiguration.build { RemoteAgent(discover: "http://127.0.0.1:\(listener.port ?? 0)") }
        let tool = try XCTUnwrap(c.tools.first)
        XCTAssertEqual([tool.name, tool.description], ["a2a_look_out", "Watches the harbor."])
        let out = try await tool.call(["message": "ships?"])
        XCTAssertTrue(out.hasPrefix("OK: a2a_look_out context ") && out.hasSuffix("\nseen: ships?"), out)
        do {
            _ = try await AgentConfiguration.build { RemoteAgent(discover: "http://127.0.0.1:1") }
            XCTFail("built without an agent")
        } catch {}
    }

    /// A client of an agent that answers its calls with these results in order (the last one repeats), and the calls it got.
    private func client(_ results: [JSON]) -> (A2AClient, Locked<[JSON]>) {
        let calls = Locked<[JSON]>([])
        let client = A2AClient(url: "http://agent.test/a2a", timeout: 1, pollEvery: 0.01) { _, _, _, body, _ in
            let call = JSON.parse(String(decoding: body ?? Data(), as: UTF8.self)) ?? .null
            var n = 0
            calls.withValue { n = $0.count; $0.append(call) }
            return (200, Data((["jsonrpc": "2.0", "id": call["id"], "result": results[min(n, results.count - 1)]] as JSON).dump().utf8))
        }
        return (client, calls)
    }

    // A2A lets an agent answer SendMessage with a message. The client took that for an unfinished task and asked for it, without an
    // id, until its time was up.
    func testAnAgentMayAnswerWithAMessage() async throws {
        let (client, calls) = client([["message": ["messageId": "m", "role": "ROLE_AGENT", "contextId": "ctx", "parts": [["text": "pong"]]]]])
        let out = try await A2ARemoteAgent(name: "r", client: client).respond(AgentInput(text: "ping", thread: "t"))
        XCTAssertEqual([out.text, out.sessionId], ["pong", "ctx"])
        let answer = try await A2ARemoteTool(client: client, name: "r", description: "").call(["message": "ping"])
        XCTAssertEqual(answer, "OK: r context ctx\npong")
        XCTAssertEqual(calls.v.map { $0["method"].s }, ["SendMessage", "SendMessage"])

        let (broken, asked) = self.client([[:]])
        let error = try await A2ARemoteTool(client: broken, name: "r", description: "").call(["message": "ping"])
        XCTAssertTrue(error.hasPrefix("FAIL: r: ") && error.hasSuffix("neither a task nor a message from http://agent.test/a2a"), error)
        XCTAssertEqual(asked.v.count, 1)
    }

    // A task that waits for the caller does not end by waiting for it.
    func testAnAgentThatAsksBackIsAnsweredInItsContext() async throws {
        let question: JSON = ["id": "1", "contextId": "ctx", "status": ["state": "TASK_STATE_INPUT_REQUIRED", "message": ["parts": [["text": "Which harbor?"]]]]]
        let (client, calls) = client([["task": question]])
        let answer = try await A2ARemoteTool(client: client, name: "r", description: "").call(["message": "ships?"])
        XCTAssertEqual(answer, "FAIL: r: input-required: Which harbor?\nTo answer, send a message with context_id ctx")
        do {
            _ = try await A2ARemoteAgent(name: "r", client: client).respond(AgentInput(text: "ships?", thread: "t"))
            XCTFail("answered")
        } catch { XCTAssertEqual("\(error)", "r: input-required: Which harbor?") }
        let (locked, _) = self.client([["task": ["id": "1", "contextId": "ctx", "status": ["state": "TASK_STATE_AUTH_REQUIRED"]]]])
        let refused = try await A2ARemoteTool(client: locked, name: "r", description: "").call(["message": "ships?"])
        XCTAssertEqual(refused, "FAIL: r: auth-required")
        XCTAssertEqual(calls.v.map { $0["method"].s }, ["SendMessage", "SendMessage"])    // neither waited until the time was up
    }

    func testAReplyKeepsItsDataItsFilesAndEveryLine() async throws {
        let long = (1...45).map { "line \($0)" }.joined(separator: "\n")
        let parts: [JSON] = [["text": J(long)], ["data": ["ships": 2]], ["filename": "map.png", "mediaType": "image/png", "url": "https://agent.test/map.png"],
                             ["file": ["name": "log.txt", "mimeType": "text/plain", "bytes": "bG9n"]]]
        let (client, _) = client([["task": ["id": "1", "contextId": "ctx", "status": ["state": "TASK_STATE_COMPLETED"], "artifacts": [["parts": .array(parts)]]]]])
        let answer = try await A2ARemoteTool(client: client, name: "r", description: "").call(["message": "ships?"])
        XCTAssertEqual(answer, "OK: r context ctx\n\(long)\n{\n \"ships\": 2\n}\n[file: map.png, https://agent.test/map.png, image/png]\n[file: log.txt, text/plain]")
    }

    // Model providers accept ASCII letters, digits, "_" and "-" in a tool name, at most 64 of them.
    func testAnyCardGivesAToolNameThatProvidersAccept() {
        let (client, _) = client([[:]])
        for (name, tool) in [("Look Out", "a2a_look_out"), ("Übersetzer für 日本", "a2a__bersetzer_f_r___"), (String(repeating: "x", count: 90), "a2a_" + String(repeating: "x", count: 60))] {
            XCTAssertEqual(A2ARemoteTool(client: client, card: ["name": J(name)]).name, tool)
        }
    }

    // The remote agent's own work is not in the capture, and a report that says nothing about it looks complete.
    func testACaptureSaysThatARemoteAgentsWorkIsMissing() async throws {
        let (client, _) = client([["message": ["messageId": "m", "role": "ROLE_AGENT", "parts": [["text": "pong"]]]]])
        let agent = ToolAgent(name: "a", llm: ScriptedLLM([ScriptedLLM.call(("r", ["message": "ping"])), ScriptedLLM.say("done")]),
                              tools: [A2ARemoteTool(client: client, name: "r", description: "")])
        let capture = CaptureSession()
        _ = try await capture.run { try await agent.respond(AgentInput(text: "go", thread: "t")) }
        XCTAssertEqual(capture.finalize().findings.map(\.code), [.opaqueBoundary])
    }
}
