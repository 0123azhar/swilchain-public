@_spi(Internal) import SwilChainTools
@_spi(Internal) import SwilChainHTTP
@_spi(Internal) import SwilChainAgents
@_spi(Internal) import SwilChainA2A
import XCTest

/// fw/10-a2a: SwilChainA2A serves any Agent (card, JSON-RPC, a task store with retention), and A2AClient wraps a remote agent as
/// both an Agent and a Tool. The studio's A2A is a configuration of the same server (GuardA2ATests and the a2a goldens).
final class A2AFrameworkTests: Base {
    actor Echo: Agent {
        nonisolated let name = "echo"
        var seen: [AgentInput] = []
        func respond(_ input: AgentInput) async throws -> AgentOutput {
            seen.append(input)
            if input.text == "boom" { throw SwilError.runtime("engine down") }
            return AgentOutput(text: "echo: \(input.text)", engine: "test")
        }
        func inputs() -> [AgentInput] { seen }
    }

    let card = A2ACard(name: "Echo Agent", description: "Repeats what it is told.",
                       skills: [["id": "echo", "name": "Echo", "description": "Echo text", "tags": ["test"]]])

    /// A client transport straight into the async `server.route`, which awaits a waiting SendMessage; "Bearer t" is client c1.
    func transport(_ server: A2AServer) -> A2AClient.Transport {
        { url, method, headers, body, _ in
            let u = URL(string: url)!
            let h = Dictionary(uniqueKeysWithValues: headers.map { ($0.key.lowercased(), $0.value) })
            let r = await server.route(HTTPRequest(method: method, path: u.path, headers: h, body: body ?? Data()), issuer: "http://echo.test",
                                       authenticate: { $0.headers["authorization"] == "Bearer t" ? "c1" : nil }) ?? .json(["error": "not found"], 404)
            return (r.status, r.body)
        }
    }

    func testTwoAgentsOverA2A() throws {
        let echo = Echo()
        let server = A2AServer(card: card, agent: echo, waitCap: { 5 })
        let c = try A2AClient.card(base: "http://echo.test", transport: transport(server))
        XCTAssertEqual(c["supportedInterfaces"][0]["url"].s, "http://echo.test/a2a")
        XCTAssertNil(c["securitySchemes"].obj.first)                                   // no OAuth configured
        let client = try A2AClient(card: c, headers: { ["Authorization": "Bearer t"] }, transport: transport(server))
        let remote = A2ARemoteAgent(name: "echo", client: client)
        let one = try Blocking.wait { try await remote.respond(AgentInput(text: "one", thread: "t")) }
        let two = try Blocking.wait { try await remote.respond(AgentInput(text: "two", thread: "t")) }
        let three = try Blocking.wait { try await remote.respond(AgentInput(text: "three", thread: "t", fresh: true)) }
        XCTAssertEqual([one.text, two.text, three.text], ["echo: one", "echo: two", "echo: three"])
        XCTAssertEqual(one.sessionId, two.sessionId)                                   // a thread keeps its contextId
        XCTAssertNotEqual(two.sessionId, three.sessionId)                              // fresh starts a new one
        let seen = try Blocking.wait { await echo.inputs() }
        XCTAssertEqual(seen.map(\.fresh), [true, false, true])
        XCTAssertEqual(seen[0].thread, one.sessionId)
        XCTAssertThrowsError(try Blocking.wait { try await remote.respond(AgentInput(text: "boom", thread: "t")) }) {
            XCTAssertEqual("\($0)", "echo: failed: The agent could not answer: engine down")
        }
        XCTAssertEqual(try client.list()["totalSize"].int, 4)
        let anon = A2AClient(url: client.url, transport: transport(server))
        XCTAssertThrowsError(try anon.list())                                          // unauthenticated: 401
    }

    // Beside a text, the server left out every other part, and the agent answered as if it had not been sent.
    func testAMessageReachesTheAgentWithItsDataOrNotAtAll() async throws {
        let echo = Echo(), server = A2AServer(card: card, agent: echo, waitCap: { 5 })
        let client = A2AClient(url: "http://echo.test/a2a", headers: { ["Authorization": "Bearer t"] }, transport: transport(server))
        let out = try await A2ARemoteAgent(name: "echo", client: client).respond(AgentInput(text: "Which is late?", thread: "t", data: ["ships": 2]))
        XCTAssertEqual(out.text, "echo: Which is late?")
        XCTAssertEqual(out.data?["history"][0]["parts"], [["text": "Which is late?"], ["data": ["ships": 2]]])
        func send(_ parts: JSON) async throws -> JSON {
            try await client.call("SendMessage", ["message": ["messageId": "m", "role": "ROLE_USER", "parts": parts]])
        }
        _ = try await send([["text": "a"], ["data": 1], ["data": [2]]])
        let got = await echo.inputs()
        XCTAssertEqual(got.map(\.data), [["ships": 2], [1, [2]]])
        do {
            _ = try await send([["text": "Read this"], ["raw": "bG9n", "filename": "log.txt"]])
            XCTFail("answered without the file")
        } catch { XCTAssertTrue("\(error)".contains("only text and data parts"), "\(error)") }
        let asked = await echo.inputs()
        XCTAssertEqual(asked.count, 2)
    }

    // A time with fractions of a second, as many clients write it, or one that is none was dropped, and the list held every task.
    func testTasksAreListedFromTheTimeAsked() async throws {
        let server = A2AServer(card: card, agent: Echo(), waitCap: { 5 })
        let client = A2AClient(url: "http://echo.test/a2a", headers: { ["Authorization": "Bearer t"] }, transport: transport(server))
        _ = try await client.send("one")
        for (time, count) in [("2020-01-01T00:00:00Z", 1), ("2020-01-01T00:00:00.123Z", 1), ("2999-01-01T00:00:00Z", 0), ("2999-01-01T00:00:00.123Z", 0),
                              ("2999-01-01T00:00:00.123456+02:00", 0)] {
            let listed = try await client.list(["statusTimestampAfter": J(time)])
            XCTAssertEqual(listed["totalSize"].int, count, time)
        }
        do { _ = try await client.list(["statusTimestampAfter": "yesterday"]); XCTFail("listed") } catch { XCTAssertTrue("\(error)".contains("statusTimestampAfter"), "\(error)") }
    }

    func testRemoteAgentAsTool() throws {
        let server = A2AServer(card: card, agent: Echo(), waitCap: { 5 })
        let c = try A2AClient.card(base: "http://echo.test", transport: transport(server))
        let tool = A2ARemoteTool(client: try A2AClient(card: c, headers: { ["Authorization": "Bearer t"] }, transport: transport(server)), card: c)
        XCTAssertEqual(tool.name, "a2a_echo_agent")
        XCTAssertEqual(tool.inputSchema.required, ["message"])
        let reg = ToolRegistry([tool])
        let out = try reg.invoke("a2a_echo_agent", ["message": "hi"])
        XCTAssertTrue(out.hasPrefix("OK: a2a_echo_agent context "), out)
        XCTAssertTrue(out.contains("echo: hi"), out)
        XCTAssertTrue(try reg.invoke("a2a_echo_agent", ["message": "boom"]).hasPrefix("FAIL: a2a_echo_agent: failed: The agent could not answer"))
        XCTAssertThrowsError(try tool.call(["message": J(String(repeating: "x", count: 20_001))]))      // bounded at dispatch
    }

    func testServerWithoutToolsAndTheInMemoryStoreRetention() throws {
        let store = InMemoryTaskStore(retention: A2ARetention(maxTasks: 2, keepFor: 60))
        let server = A2AServer(card: card, agent: Echo(), store: store)
        func rpc(_ m: String, _ p: JSON) -> JSON {
            let r = server.rpc(HTTPRequest(method: "POST", path: "/a2a", body: Data((["jsonrpc": "2.0", "id": 1, "method": J(m), "params": p] as JSON).dump().utf8)), client: "c")
            return JSON.parse(String(decoding: r.body, as: UTF8.self)) ?? .null
        }
        let data = rpc("SendMessage", ["message": ["messageId": "m", "parts": [["data": ["tool": "x"]]]]])
        XCTAssertEqual(data["error"]["message"].s, "send a text part")                 // no tool handler: data parts are not tools
        let t = now()
        try Blocking.wait { await store.mutate { s in
            for i in 0..<4 { s["tasks"]["t\(i)"] = ["id": J("t\(i)"), "state": "completed", "client": "c", "at": .double(t - Double(i))] }
            s["tasks"]["old"] = ["id": "old", "state": "failed", "client": "c", "at": .double(t - 120)]
            s["tasks"]["run"] = ["id": "run", "state": "working", "client": "c", "at": .double(t - 120)]
        } }
        try Blocking.wait { await store.mutate { _ in } }
        XCTAssertEqual(Set(try Blocking.wait { await store.load() }["tasks"].obj.keys), ["t0", "run"])                     // unfinished tasks count toward the cap, never pruned
        server.recover()
        XCTAssertEqual(try Blocking.wait { await store.load() }["tasks"]["run"]["reply"].s, "The server restarted before this finished; send the message again.")
        XCTAssertEqual(rpc("CancelTask", ["id": "t0"])["error"]["message"].s, "task is already completed")
    }
}
