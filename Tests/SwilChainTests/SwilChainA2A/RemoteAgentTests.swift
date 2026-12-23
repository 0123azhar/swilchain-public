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

/// Task 1 of a context, in a state with a message, and with what it made.
private func task(_ state: String, _ message: String? = nil, made: [String] = [], context: String = "ctx") -> JSON {
    var task: JSON = ["id": "1", "contextId": J(context), "status": ["state": J("TASK_STATE_" + state)]]
    if let message { task["status"]["message"] = ["parts": [["text": J(message)]]] }
    if !made.isEmpty { task["artifacts"] = .array(made.map { ["parts": [["text": J($0)]]] }) }
    return task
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
    private func client(_ results: [JSON], timeout: Double = 1) -> (A2AClient, Locked<[JSON]>) {
        let calls = Locked<[JSON]>([])
        let client = A2AClient(url: "http://agent.test/a2a", timeout: timeout, pollEvery: 0.01) { _, _, _, body, _ in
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

        var unnamed = task("COMPLETED", made: ["pong"])                                    // a finished task needs no id to be asked for
        unnamed["id"] = nil
        let done = try await A2ARemoteTool(client: self.client([["task": unnamed]]).0, name: "r", description: "").call(["message": "ping"])
        XCTAssertEqual(done, "OK: r context ctx\npong")
    }

    // A task that asks the caller something does not end by waiting for it. The answer names the task: by the protocol the context alone
    // starts another one.
    func testAnAgentThatAsksBackGetsTheAnswerInItsTask() async throws {
        let question = task("INPUT_REQUIRED", "Which harbor?"), done = task("COMPLETED", made: ["two ships"])
        let (client, calls) = client([["task": question], ["task": done]]), tool = A2ARemoteTool(client: client, name: "r", description: "")
        let asked = try await tool.call(["message": "ships?"])
        XCTAssertEqual(asked, "FAIL: r: input-required: Which harbor?\nTo answer, send a message with context_id ctx")
        for text in ["Oslo", "And later?"] {
            let answer = try await tool.call(["message": J(text), "context_id": "ctx"])
            XCTAssertEqual(answer, "OK: r context ctx\ntwo ships")
        }
        XCTAssertEqual(calls.v.map { $0["method"].s }, ["SendMessage", "SendMessage", "SendMessage"])     // none waited until the time was up
        func named(_ calls: Locked<[JSON]>) -> [[String?]] { calls.v.map { [$0.at("params.message.contextId").str, $0.at("params.message.taskId").str] } }
        XCTAssertEqual(named(calls), [[nil, nil], ["ctx", "1"], ["ctx", nil]])

        // The same for a question that a later poll finds, unless its task was cancelled.
        let (polling, sent) = self.client([["task": task("WORKING")], question, ["task": question], task("CANCELED"), ["task": done]])
        _ = try await polling.send("ships?", contextId: "ctx", wait: false)
        _ = try await polling.get("1")
        _ = try await polling.send("Oslo?", contextId: "ctx")
        _ = try await polling.cancel("1")
        _ = try await polling.send("ships?", contextId: "ctx")
        XCTAssertEqual(named(sent), [["ctx", nil], [nil, nil], ["ctx", "1"], [nil, nil], ["ctx", nil]])

        // An answer that got no reply is still the answer when it is sent again. An error from the agent ends that, or it would come each time.
        let replies: [(status: Int, body: JSON)?] = [(200, ["result": ["task": question]]), nil, (503, ["message": "busy"]),
                                                     (200, ["error": ["code": -32001, "message": "Task not found"]]), (200, ["result": ["task": done]])]
        let said = Locked<[JSON]>([])
        let flaky = A2AClient(url: "http://agent.test/a2a", timeout: 1, pollEvery: 0.01) { _, _, _, body, _ in
            var n = 0
            said.withValue { n = $0.count; $0.append(JSON.parse(String(decoding: body ?? Data(), as: UTF8.self)) ?? .null) }
            guard let reply = replies[n] else { throw URLError(.networkConnectionLost) }
            return (reply.status, Data(reply.body.dump().utf8))
        }
        var errors: [String] = []
        for _ in replies { do { _ = try await flaky.send("Oslo", contextId: "ctx") } catch { errors.append("\(error)") } }
        XCTAssertEqual(errors.count, 3)
        XCTAssertEqual(errors.suffix(2), ["A2A HTTP 503 from http://agent.test/a2a", "A2A -32001: Task not found"])
        XCTAssertEqual(named(said), [["ctx", nil], ["ctx", "1"], ["ctx", "1"], ["ctx", "1"], ["ctx", nil]])
    }

    // Each thread of a remote agent has a context there, and answers the question that was asked in it.
    func testEachThreadOfARemoteAgentAnswersItsOwnQuestion() async throws {
        let sent = Locked<[JSON]>([])
        let client = A2AClient(url: "http://agent.test/a2a", timeout: 1, pollEvery: 0.01) { _, _, _, body, _ in
            let message = JSON.parse(String(decoding: body ?? Data(), as: UTF8.self))?.at("params.message") ?? .null
            sent.withValue { $0.append(message) }
            let here = message["contextId"].s
            let result = message["taskId"].isNull ? task("INPUT_REQUIRED", "Which harbor?", context: here) : task("COMPLETED", made: ["two ships"], context: here)
            return (200, Data((["jsonrpc": "2.0", "id": 1, "result": ["task": result]] as JSON).dump().utf8))
        }
        let agent = A2ARemoteAgent(name: "r", client: client)
        for thread in ["one", "two"] {
            do { let out = try await agent.respond(AgentInput(text: "ships?", thread: thread)); XCTFail("answered: \(out.text)") } catch {
                XCTAssertEqual("\(error)", "r: input-required: Which harbor?")
            }
        }
        for thread in ["one", "two"] {
            let out = try await agent.respond(AgentInput(text: "Oslo", thread: thread))
            XCTAssertEqual(out.text, "two ships")
        }
        let contexts = sent.v.map { $0["contextId"].s }
        XCTAssertEqual(Set(contexts).count, 2)
        XCTAssertEqual(Array(contexts[2...]), Array(contexts[..<2]))
    }

    // An authorization is given elsewhere, and the task goes on by itself.
    func testATaskThatWaitsForAnAuthorizationIsAskedForAgain() async throws {
        let locked = task("AUTH_REQUIRED", "Sign in at https://agent.test/login")
        let (client, calls) = client([["task": locked], locked, task("COMPLETED", made: ["two ships"])], timeout: 30)
        let answer = try await A2ARemoteTool(client: client, name: "r", description: "").call(["message": "ships?"])
        XCTAssertEqual(answer, "OK: r context ctx\ntwo ships")
        XCTAssertEqual(calls.v.map { $0["method"].s }, ["SendMessage", "GetTask", "GetTask"])
        let (never, _) = self.client([["task": locked], locked], timeout: 0.1)
        let waited = try await A2ARemoteTool(client: never, name: "r", description: "").call(["message": "ships?"])
        XCTAssertEqual(waited, "FAIL: r: auth-required: Sign in at https://agent.test/login")
    }

    func testAReplyKeepsItsDataItsFilesAndEveryLine() async throws {
        let long = (1...45).map { "line \($0)" }.joined(separator: "\n")
        let parts: [JSON] = [["text": J(long)], ["data": ["ships": 2]], ["filename": "map.png", "mediaType": "image/png", "url": "https://agent.test/map.png"],
                             ["file": ["name": "log.txt", "mimeType": "text/plain", "bytes": "bG9n"]], ["raw": "bG9n"]]
        let (client, _) = client([["task": ["id": "1", "contextId": "ctx", "status": ["state": "TASK_STATE_COMPLETED"], "artifacts": [["parts": .array(parts)]]]]])
        let answer = try await A2ARemoteTool(client: client, name: "r", description: "").call(["message": "ships?"])
        XCTAssertEqual(answer, "OK: r context ctx\n\(long)\n{\n \"ships\": 2\n}\n[file: map.png, https://agent.test/map.png, image/png]\n[file: log.txt, text/plain]\n[file]")
        // The question of a task that made something already stands beside it.
        XCTAssertEqual(A2AClient.reply(task("INPUT_REQUIRED", "Which harbor?", made: ["a draft"])), "a draft\nWhich harbor?")
        XCTAssertEqual(A2AClient.reply(task("COMPLETED", "All done.", made: ["the report"])), "the report")
    }

    // Model providers accept ASCII letters, digits, "_" and "-" in a tool name, at most 64 of them. Names that lose letters stay apart.
    func testAnyCardGivesAToolNameThatProvidersAccept() {
        let (client, _) = client([[:]])
        for (name, tool) in [("Look Out", "a2a_look_out"), ("R2-D2", "a2a_r2_d2"), ("日本", "a2a____cf2abf0c"), ("中国", "a2a____f0e95216"),
                             ("Übersetzer für 日本", "a2a__bersetzer_f_r____a3f0128a"), (String(repeating: "x", count: 60), "a2a_" + String(repeating: "x", count: 60)),
                             (String(repeating: "x", count: 90), "a2a_" + String(repeating: "x", count: 51) + "_efdfd9ee")] {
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
