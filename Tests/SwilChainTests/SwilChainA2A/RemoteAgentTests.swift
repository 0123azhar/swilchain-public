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
private func task(_ state: String, _ message: String? = nil, made: [String] = [], context: String? = "ctx") -> JSON {
    var task: JSON = ["id": "1", "status": ["state": J("TASK_STATE_" + state)]]
    if let context { task["contextId"] = J(context) }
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

    /// A client of an agent that answers its `n`th call with a status and a body, and the calls it got.
    private func client(timeout: Double = 1, _ answer: @escaping @Sendable (_ n: Int, _ call: JSON) async throws -> (Int, JSON)) -> (A2AClient, Locked<[JSON]>) {
        let calls = Locked<[JSON]>([])
        let client = A2AClient(url: "http://agent.test/a2a", timeout: timeout, pollEvery: 0.01) { _, _, _, body, _ in
            let call = JSON.parse(String(decoding: body ?? Data(), as: UTF8.self)) ?? .null
            var n = 0
            calls.withValue { n = $0.count; $0.append(call) }
            let (status, reply) = try await answer(n, call)
            return (status, Data(reply.dump().utf8))
        }
        return (client, calls)
    }

    /// The same for an agent with these results in order (the last one repeats).
    private func client(_ results: [JSON], timeout: Double = 1) -> (A2AClient, Locked<[JSON]>) {
        client(timeout: timeout) { n, call in (200, ["jsonrpc": "2.0", "id": call["id"], "result": results[min(n, results.count - 1)]]) }
    }

    /// The context and the task that each call names.
    private func named(_ calls: Locked<[JSON]>) -> [[String?]] {
        calls.v.map { [$0.at("params.message.contextId").str, $0.at("params.message.taskId").str] }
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
    // starts another one. A model can send several messages at once, so only it can say which one is the answer.
    func testAnAgentThatAsksBackGetsTheAnswerInItsTask() async throws {
        let question = task("INPUT_REQUIRED", "Which harbor?"), done = task("COMPLETED", made: ["two ships"])
        let (client, calls) = client([["task": question], ["task": done]]), tool = A2ARemoteTool(client: client, name: "r", description: "")
        let asked = try await tool.call(["message": "ships?"])
        XCTAssertEqual(asked, "FAIL: r: input-required: Which harbor?\nTo answer, send a message with context_id ctx and task_id 1")
        for message in [["message": "weather?", "context_id": "ctx", "task_id": ""], ["message": "Oslo", "context_id": "ctx", "task_id": "1"]] as [JSON] {
            let answer = try await tool.call(message)
            XCTAssertEqual(answer, "OK: r context ctx\ntwo ships")
        }
        XCTAssertEqual(calls.v.map { $0["method"].s }, ["SendMessage", "SendMessage", "SendMessage"])     // none waited until the time was up
        XCTAssertEqual(named(calls), [[nil, nil], ["ctx", nil], ["ctx", "1"]])
    }

    // A client remembers which task asked, also one that a later poll finds or that names no context, until that has its answer.
    func testTheNextMessageOfAContextGoesToTheTaskThatAsked() async throws {
        let question = task("INPUT_REQUIRED", "Which harbor?"), done = task("COMPLETED", made: ["two ships"])
        let (polling, calls) = client([["task": task("WORKING")], question, ["task": question], task("CANCELED"), ["task": done]])
        _ = try await polling.send("ships?", contextId: "ctx", wait: false)
        _ = try await polling.get("1")
        _ = try await polling.send("Oslo?", contextId: "ctx")
        _ = try await polling.cancel("1")
        _ = try await polling.send("ships?", contextId: "ctx")
        XCTAssertEqual(named(calls), [["ctx", nil], [nil, nil], ["ctx", "1"], [nil, nil], ["ctx", nil]])

        for results in [[["task": task("INPUT_REQUIRED", context: nil)], ["task": done]],
                        [["task": task("WORKING", context: nil)], task("INPUT_REQUIRED", context: nil), ["task": done]]] as [[JSON]] {
            let (bare, sent) = client(results)
            for text in ["ships?", "Oslo", "And later?"] { _ = try await bare.send(text, contextId: "ctx") }
            XCTAssertEqual(named(sent).filter { $0[0] != nil }, [["ctx", nil], ["ctx", "1"], ["ctx", nil]])
        }
        let (nameless, _) = client([["task": task("INPUT_REQUIRED", "Which harbor?", context: nil)]])
        let hint = try await A2ARemoteTool(client: nameless, name: "r", description: "").call(["message": "ships?"])
        XCTAssertEqual(hint, "FAIL: r: input-required: Which harbor?\nTo answer, send a message with task_id 1")
    }

    // Two messages can be on their way in one context. The reply to the other one leaves the question open.
    func testAReplyToAnotherMessageLeavesTheQuestionOpen() async throws {
        let out = Event(), asked = Event()
        let (client, calls) = client { _, call in
            switch call.at("params.message.parts")[0]["text"].s {
            case "ships?": return (200, ["result": ["task": task("INPUT_REQUIRED", "Which harbor?")]])
            case "weather?":
                await out.fire()
                _ = await asked.wait()
            default: break
            }
            return (200, ["result": ["task": ["id": "2", "contextId": "ctx", "status": ["state": "TASK_STATE_COMPLETED"]]]])
        }
        let weather = Task { try await client.send("weather?", contextId: "ctx") }
        _ = await out.wait()
        _ = try await client.send("ships?", contextId: "ctx")
        await asked.fire()
        _ = try await weather.value
        _ = try await client.send("Oslo", contextId: "ctx")
        XCTAssertEqual(named(calls), [["ctx", nil], ["ctx", nil], ["ctx", "1"]])
    }

    // An answer that failed on its way is still the answer when it is sent again. A server that fails on its task each time must not
    // hold the conversation up.
    func testAnAnswerThatFailedOnItsWayGoesToTheSameTaskAgain() async throws {
        typealias Reply = (status: Int, body: JSON)?                                       // nil: the connection breaks
        func error(_ code: Int, _ text: String) -> JSON { ["error": ["code": .int(code), "message": J(text)]] }
        let ask: Reply = (200, ["result": ["task": task("INPUT_REQUIRED", "Which harbor?")]]), done: Reply = (200, ["result": ["task": task("COMPLETED", made: ["two ships"])]])
        let broken: Reply = (200, error(-32603, "Internal error"))
        for (replies, tasks, said) in [([ask, nil, (503, ["message": "busy"]), done, done], [nil, "1", "1", "1", nil], "A2A HTTP 503 from http://agent.test/a2a"),
                                       ([ask, broken, (429, error(429, "slow down")), done, done], [nil, "1", "1", "1", nil], "A2A 429: slow down"),
                                       ([ask, broken, broken, broken, done], [nil, "1", "1", "1", nil], "A2A -32603: Internal error")] as [([Reply], [String?], String)] {
            let (client, calls) = client { n, _ in
                guard let reply = replies[min(n, replies.count - 1)] else { throw URLError(.networkConnectionLost) }
                return reply
            }
            var errors: [String] = []
            for _ in replies { do { _ = try await client.send("Oslo", contextId: "ctx") } catch { errors.append("\(error)") } }
            XCTAssertEqual(named(calls).map { $0[1] }, tasks, said)
            XCTAssertEqual(errors.last, said)
        }
    }

    // The task that asked can have ended since, and a server that started again does not know it. The next message then starts another
    // one, as it does when no question is open. An answer to a task that a model names is not passed on to another.
    func testAMessageForATaskThatIsGoneStartsAnother() async throws {
        for (status, code) in [(200, -32001), (200, -32004), (200, -32600), (400, -32602), (404, nil)] as [(Int, Int?)] {
            let (client, calls) = client { _, call in
                let message = call.at("params.message"), here = message["contextId"].s
                if !message["taskId"].isNull { return (status, code.map { ["error": ["code": .int($0), "message": "Task not found"]] } ?? [:]) }
                return (200, ["result": ["task": message["parts"][0]["text"].s == "ships?" ? task("INPUT_REQUIRED", "Which harbor?", context: here)
                                                                                           : task("COMPLETED", made: ["sunny"], context: here)]])
            }
            let agent = A2ARemoteAgent(name: "r", client: client), label = "\(status) \(code ?? 0)"
            do { let out = try await agent.respond(AgentInput(text: "ships?", thread: "t")); XCTFail("answered: \(out.text)") } catch {
                XCTAssertEqual("\(error)", "r: input-required: Which harbor?", label)
            }
            for _ in 1...2 {
                let out = try await agent.respond(AgentInput(text: "weather?", thread: "t"))
                XCTAssertEqual(out.text, "sunny", label)
            }
            XCTAssertEqual(named(calls).map { $0[1] }, [nil, "1", nil, nil], label)
            XCTAssertEqual(Set(calls.v.map { $0.at("params.message.messageId").s }).count, 4, label)          // another message, for a server that drops repeated ones
            let answer = try await A2ARemoteTool(client: client, name: "r", description: "").call(["message": "Oslo", "context_id": "ctx", "task_id": "1"])
            XCTAssertEqual(answer, "FAIL: r: A2A " + (code.map { "\($0): Task not found" } ?? "HTTP 404 from http://agent.test/a2a"), label)
            XCTAssertEqual(calls.v.count, 5, label)
        }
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

    // The agent forgot every conversation when the 101st one began, and each of them went on without what had been said in it.
    func testEveryThreadKeepsItsConversationHoweverManyThereAre() async throws {
        let (client, calls) = client([["message": ["parts": [["text": "ok"]]]]]), agent = A2ARemoteAgent(name: "r", client: client)
        for thread in 0...150 { _ = try await agent.respond(AgentInput(text: "hi", thread: "\(thread)")) }
        for thread in 0...150 { _ = try await agent.respond(AgentInput(text: "and?", thread: "\(thread)")) }
        let contexts = named(calls).map { $0[0] }
        XCTAssertEqual(Array(contexts.prefix(151)), Array(contexts.suffix(151)))
        XCTAssertEqual(Set(contexts).count, 151)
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
