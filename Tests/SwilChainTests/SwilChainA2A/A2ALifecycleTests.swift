// A2A task ownership, lifecycle and recovery, driven through A2AClient over a loopback listener on port 0.
//
// Stored state transitions (v1.0 answers TASK_STATE_<STATE>, v0.3 the lowercase state):
//   SendMessage, queue has room          → submitted   (returnImmediately answers SUBMITTED; a blocking send answers at the end)
//   SendMessage, maxWaiting unfinished   → rejected    status message: Texts.busy; the limit is shared by every client
//   turn starts        submitted         → working
//   agent answers      working           → completed   artifact "reply"; history [user, agent]
//   agent throws       working           → failed      status message: Texts.failed + error
//   CancelTask         submitted         → canceled    history [user]; the agent is never called
//   CancelTask         working           → working     -32002 Texts.cannotStop
//   CancelTask         finished          → unchanged   -32002 "task is already <state>"
//   SendMessage taskId unfinished / finished           -32004 "that task is still running…" / "that task is finished…"
//   any call naming another client's task              -32001 "task not found"
//   recover()          submitted|working → failed      Texts.restarted; a turn that ends later cannot overwrite it
// KVTaskStore on a backing-store failure: see testBackingStoreFailuresAreAcknowledgedButNotSaved.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainHTTP
@_spi(Internal) import SwilChainStore
@_spi(Internal) import SwilChainAgents
@_spi(Internal) import SwilChainA2A
import XCTest

final class A2ALifecycleTests: Base {
    /// One conversation, like Studio's agent: `fresh` starts it over. A reply lists what the conversation already held.
    /// "hold" signals `entered` and waits for `release`; "boom" throws.
    actor Desk: Agent {
        nonisolated let name = "desk"
        private var held: [String] = [], seen: [String] = []
        let entered = Event(), release = Event()
        func respond(_ input: AgentInput) async throws -> AgentOutput {
            seen.append("\(input.text)|\(input.thread)|\(input.fresh)")
            if input.fresh { held = [] }
            let before = held
            held.append(input.text)
            if input.text == "hold" { await entered.fire(); _ = await release.wait(seconds: 10) }
            if input.text == "boom" { throw SwilError.runtime("engine down") }
            return AgentOutput(text: "\(input.text) after \(before)", engine: name)
        }
        func log() -> [String] { seen }
    }

    /// A key-value store whose next updates fail as planned: `.before` throws before the edit runs, `.after` runs the edit
    /// and then fails to write it. `readFails` makes every read throw.
    final class Flaky: SyncKeyValueStore, @unchecked Sendable {   // unchecked: state is in Locked values
        enum Step: Sendable { case ok, before, after }
        let base = DictStore(), plan = Locked<[Step]>([]), readFails = Locked(false)
        func get(_ key: String) throws -> JSON {
            if readFails.v { throw SwilError.runtime("read failed") }
            return try base.get(key)
        }
        func set(_ key: String, _ value: JSON) throws { try base.set(key, value) }
        func update(_ key: String, _ edit: (inout JSON) -> Void) throws {
            var step = Step.ok
            plan.withValue { if !$0.isEmpty { step = $0.removeFirst() } }
            switch step {
            case .ok: try base.update(key, edit)
            case .before: throw SwilError.runtime("open failed")
            case .after:
                var lost = try base.get(key)
                edit(&lost)
                throw SwilError.runtime("write failed")
            }
        }
    }

    /// The server on a free loopback port; "Authorization: Bearer <name>" is client <name>.
    func serve(_ agent: any Agent, store: any A2ATaskStore = InMemoryTaskStore(), maxWaiting: Int = 5) async throws -> (A2AServer, HTTPListener) {
        let server = A2AServer(card: A2ACard(name: "Desk", description: "Answers.", skills: []), agent: agent, store: store,
                               limits: .init(maxWaiting: maxWaiting), waitCap: { 5 })
        let listener = try await server.listen(port: 0, queue: DispatchQueue(label: "a2a.lifecycle"), authenticate: { r in
            r.headers["authorization"].map { String($0.dropFirst("Bearer ".count)) }
        })
        return (server, listener)
    }

    func client(_ l: HTTPListener, _ name: String, v03: Bool = false) -> A2AClient {
        A2AClient(url: "http://127.0.0.1:\(l.port ?? 0)/a2a", headers: { ["Authorization": "Bearer \(name)", "A2A-Version": v03 ? "0.3" : "1.0"] },
                  timeout: 10, pollEvery: 0.02)
    }

    func failure(_ work: () async throws -> JSON) async -> String {
        do { return "answered \(try await work())" } catch { return "\(error)" }
    }

    func until(_ condition: () async throws -> Bool) async rethrows -> Bool {
        for _ in 0..<500 {
            if try await condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    func testTaskLifecycleTwoClientsAndBothWireShapes() async throws {
        let desk = Desk()
        let (_, l) = try await serve(desk, maxWaiting: 2)
        defer { l.cancel() }
        let port = try XCTUnwrap(l.port), base = "http://127.0.0.1:\(port)"
        let c1 = client(l, "c1"), c2 = client(l, "c2"), old = client(l, "c1", v03: true)

        // Cards name the port the listener got.
        let card = try await A2AClient.card(base: base)
        XCTAssertEqual(card["supportedInterfaces"].arr.map { $0["url"].s }, ["\(base)/a2a", "\(base)/a2a"])
        let v03Cards: [(String, [String: String])] = [("\(base)/.well-known/agent-card.json?A2A-Version=0.3", [:]),
                                                      ("\(base)/.well-known/agent.json", ["A2A-Version": "0.3"])]
        for (url, headers) in v03Cards {
            let (status, data) = try await A2AClient.http(url, "GET", headers, nil, 5)
            let v03 = JSON.parse(String(decoding: data, as: UTF8.self))
            XCTAssertEqual([J(status), v03?["url"] ?? .null, v03?["protocolVersion"] ?? .null], [200, J("\(base)/a2a"), "0.3.0"], url)
        }

        // submitted → working → completed, polled; and a blocking v0.3 send.
        let a1 = try await c1.send("a1", contextId: "A", wait: false)
        XCTAssertEqual(A2AClient.state(a1), "submitted")
        let r1 = try await until { A2AClient.finished(try await c1.get(a1["id"].s)) }
        XCTAssertTrue(r1)
        let done = try await c1.get(a1["id"].s)
        XCTAssertEqual([A2AClient.state(done), A2AClient.reply(done)], ["completed", "a1 after []"])
        XCTAssertEqual(done["history"].arr.map { $0["role"].s }, ["ROLE_USER", "ROLE_AGENT"])
        let r2 = try await c1.get(a1["id"].s, historyLength: 1)
        XCTAssertEqual(r2["history"].arr.map { $0["role"].s }, ["ROLE_AGENT"])
        let v = try await old.call("message/send", ["message": ["kind": "message", "messageId": "v", "role": "user", "contextId": "A",
                                                             "parts": [["kind": "text", "text": "a2"]]], "configuration": ["blocking": true]])
        XCTAssertEqual([v["kind"], v["status"]["state"], v["artifacts"][0]["parts"][0]], ["task", "completed", ["kind": "text", "text": "a2 after [\"a1\"]"]])
        XCTAssertEqual(v["history"].arr.map { $0["role"].s }, ["user", "agent"])
        let failed = try await c2.send("boom", contextId: "B")
        XCTAssertEqual([A2AClient.state(failed), A2AClient.reply(failed)], ["failed", "The agent could not answer: engine down"])
        XCTAssertNil(failed["artifacts"].arr.first)

        // One turn working, one queued: the queue is full for every client.
        let hold = try await c1.send("hold", contextId: "A", wait: false)
        let r3 = await desk.entered.wait()
        XCTAssertTrue(r3)
        let queued = try await c1.send("queued", contextId: "A", wait: false)
        XCTAssertEqual(A2AClient.state(queued), "submitted")
        let over = try await c2.send("over", contextId: "B", wait: false)
        XCTAssertEqual([A2AClient.state(over), A2AClient.reply(over)],
                       ["rejected", "The agent already has 2 messages waiting; send this again when they finish."])

        // Another client cannot see, cancel or continue c1's tasks.
        let foreign: [() async throws -> JSON] = [{ try await c2.get(queued["id"].s) }, { try await c2.cancel(queued["id"].s) },
                                                  { try await c2.call("SendMessage", ["message": ["messageId": "x", "taskId": queued["id"], "parts": [["text": "more"]]]]) }]
        for work in foreign {
            let text = await failure(work)
            XCTAssertEqual(text, "A2A -32001: task not found")
        }
        let cannotStop = await failure { try await old.call("tasks/cancel", ["id": hold["id"]]) }
        XCTAssertEqual(cannotStop, "A2A -32002: a running agent turn cannot be stopped; poll GetTask")
        let running = await failure { try await c1.call("SendMessage", ["message": ["messageId": "x", "taskId": hold["id"], "parts": [["text": "more"]]]]) }
        XCTAssertEqual(running, "A2A -32004: that task is still running; poll GetTask")

        // Queued cancellation: the turn never reaches the agent.
        let canceled = try await old.call("tasks/cancel", ["id": queued["id"]])
        XCTAssertEqual([canceled["status"]["state"], J(canceled["history"].arr.count)], ["canceled", 1])
        let again = await failure { try await c1.cancel(queued["id"].s) }
        XCTAssertEqual(again, "A2A -32002: task is already canceled")
        await desk.release.fire()
        let r4 = try await until { A2AClient.finished(try await c1.get(hold["id"].s)) }
        XCTAssertTrue(r4)
        let finished = await failure { try await c1.call("SendMessage", ["message": ["messageId": "x", "taskId": hold["id"], "parts": [["text": "more"]]]]) }
        XCTAssertEqual(finished, "A2A -32004: that task is finished; send a new message (same contextId continues the conversation)")
        let r5 = try await old.call("tasks/get", ["id": queued["id"]])
        XCTAssertEqual(r5["status"]["state"].s, "canceled")
        let seen = await desk.log()
        XCTAssertEqual(seen, ["a1|A|true", "a2|A|false", "boom|B|true", "hold|A|true"])

        // ListTasks: each client's own tasks, newest first; page tokens walk them once.
        let all = try await c1.list(["pageSize": 100])["tasks"].arr.map { $0["id"].s }
        XCTAssertEqual(Set(all), Set([a1, v, hold, queued].map { $0["id"].s }))
        var walked: [String] = [], token = "", tokens: [String] = []
        repeat {
            let page = try await c1.list(["pageSize": 3, "pageToken": J(token)])
            walked += page["tasks"].arr.map { $0["id"].s }
            token = page["nextPageToken"].s
            tokens.append(token)
        } while !token.isEmpty
        XCTAssertEqual([J(walked), J(tokens)], [J(all), ["3", ""]])
        let theirs = try await c2.list()
        XCTAssertEqual(Set(theirs["tasks"].arr.map { $0["id"].s }), Set([failed, over].map { $0["id"].s }))
    }

    /// Regression: c2 naming c1's contextId continued c1's conversation, and c1's next turn then held c2's message.
    func testAnotherClientNamingTheSameContextStartsAFreshConversation() async throws {
        let desk = Desk()
        let (server, l) = try await serve(desk)
        defer { l.cancel() }
        let c1 = client(l, "c1"), c2 = client(l, "c2")
        var replies: [String] = []
        for (c, text, ctx) in [(c1, "a1", "A"), (c1, "a2", "A"), (c2, "x", "A"), (c1, "a3", "A"), (c1, "b1", "B"), (c1, "a4", "A")] {
            let id = try await c.send(text, contextId: ctx, wait: false)["id"].s
            var task: JSON = [:]
            for _ in 0..<500 where !A2AClient.finished(task) { task = try await c.get(id); try await Task.sleep(for: .milliseconds(10)) }
            replies.append(A2AClient.reply(task))
        }
        XCTAssertEqual(replies, ["a1 after []", "a2 after [\"a1\"]", "x after []", "a3 after []", "b1 after []", "a4 after []"])
        let threads = await desk.log()
        XCTAssertEqual(threads, ["a1|A|true", "a2|A|false", "x|A|true", "a3|A|true", "b1|B|true", "a4|A|true"])
        _ = server

        // A store written before the conversation's client was kept continues its context.
        let legacy = InMemoryTaskStore(), resumed = Desk()
        await legacy.mutate { $0["context"] = "L" }
        let (_, l2) = try await serve(resumed, store: legacy)
        defer { l2.cancel() }
        _ = try await client(l2, "c1").send("l1", contextId: "L", wait: false)
        let started = await until { await resumed.log().count == 1 }
        let continued = await resumed.log()
        XCTAssertEqual([J(started), J(continued)], [true, ["l1|L|false"]])
    }

    /// A restart: the new process's `recover()` fails every unfinished task, and the old process's turn cannot overwrite that.
    func testRecoveryAfterARestartFailsUnfinishedTasks() async throws {
        let file = Files.join(tmp, "a2a.db")
        func kv() -> KVTaskStore {
            KVTaskStore(store: SQLiteDatabase(path: { file }) { c in
                guard c.exec("CREATE TABLE IF NOT EXISTS kv(key TEXT PRIMARY KEY, value TEXT)") else { throw SwilError.runtime(c.errorMessage) }
            })
        }
        let before = Desk(), after = Desk()
        let (first, l1) = try await serve(before, store: kv())
        defer { l1.cancel() }
        let hold = try await client(l1, "c1").send("hold", contextId: "A", wait: false)
        let r6 = await before.entered.wait()
        XCTAssertTrue(r6)
        let queued = try await client(l1, "c1").send("queued", contextId: "A", wait: false)

        let (second, l2) = try await serve(after, store: kv())
        defer { l2.cancel() }
        await second.recover()
        let c1 = client(l2, "c1")
        for t in [hold, queued] {
            let got = try await c1.get(t["id"].s)
            XCTAssertEqual([J(A2AClient.state(got)), J(A2AClient.reply(got)), got["status"]["message"]["role"]],
                           ["failed", "The server restarted before this finished; send the message again.", "ROLE_AGENT"])
        }
        await before.release.fire()                                   // the old turn ends after recovery
        let r7 = try await client(l1, "c9").send("probe", contextId: "P")
        XCTAssertEqual(A2AClient.state(r7), "completed")   // the old queue has drained
        let r8 = try await c1.get(hold["id"].s)
        XCTAssertEqual(A2AClient.state(r8), "failed")
        let old = await before.log()
        XCTAssertEqual(old, ["hold|A|true", "probe|P|true"])            // the queued task never started
        let r9 = try await c1.send("a2", contextId: "A")
        XCTAssertEqual(A2AClient.reply(r9), "a2 after []")
        let resumed = await after.log()
        XCTAssertEqual(resumed, ["a2|A|true"])                         // probe's conversation came last
        _ = first
    }

    /// KVTaskStore is best effort: a failed read answers an empty store and a failed write is not reported, so the server
    /// acknowledges what it never saved and a task whose turn was not saved waits for `recover()`.
    func testBackingStoreFailuresAreAcknowledgedButNotSaved() async throws {
        let flaky = Flaky(), store = KVTaskStore(store: flaky), desk = Desk()
        let (server, l) = try await serve(desk, store: store)
        defer { l.cancel() }
        let c1 = client(l, "c1")

        // Submission: failure before the mutation, then during persistence. Both are acknowledged; neither is saved or run.
        var lost: [JSON] = []
        for step in [Flaky.Step.before, .after] {
            flaky.plan.v = [step, .ok]                               // the send, then the turn that finds no task
            let t = try await c1.send("lost", contextId: "A", wait: false)
            XCTAssertEqual(A2AClient.state(t), "submitted", "\(step)")
            let r10 = await until { flaky.plan.v.isEmpty }
            XCTAssertTrue(r10)
            lost.append(t)
        }
        // Turn writes. Updates in order: hold ends, v1 starts (before), v2 starts (after), v2 ends, v3 starts, v3 ends (after).
        let hold = try await c1.send("hold", contextId: "A", wait: false)
        let r11 = await desk.entered.wait()
        XCTAssertTrue(r11)
        let v1 = try await c1.send("v1", contextId: "A", wait: false)
        let v2 = try await c1.send("v2", contextId: "A", wait: false)
        let v3 = try await c1.send("v3", contextId: "A", wait: false)
        flaky.plan.v = [.ok, .before, .after, .ok, .ok, .after]
        await desk.release.fire()
        let r12 = await until { flaky.plan.v.isEmpty }
        XCTAssertTrue(r12)
        let r13 = try await c1.send("end", contextId: "A")
        XCTAssertEqual(A2AClient.state(r13), "completed")    // the queue has drained

        for t in lost {
            let text = await failure { try await c1.get(t["id"].s) }
            XCTAssertEqual(text, "A2A -32001: task not found")
        }
        var states: [String] = []
        for t in [hold, v1, v2, v3] { states.append(A2AClient.state(try await c1.get(t["id"].s))) }
        XCTAssertEqual(states, ["completed", "submitted", "submitted", "working"])
        let ran = await desk.log()
        XCTAssertEqual(ran.map { $0.split(separator: "|")[0] }, ["hold", "v2", "v3", "end"])     // v2 ran though its start was not saved
        let r14 = try await c1.cancel(v2["id"].s)
        XCTAssertEqual(A2AClient.state(r14), "canceled")

        // Reads that fail answer an empty store.
        flaky.readFails.v = true
        let unread = await failure { try await c1.get(hold["id"].s) }
        XCTAssertEqual(unread, "A2A -32001: task not found")
        let r15 = try await c1.list()
        XCTAssertEqual(r15["totalSize"].int, 0)
        flaky.readFails.v = false

        // The unsaved turns hold queue places until recover().
        func unfinished() async -> [String] {
            await store.load()["tasks"].obj.values.filter { !A2AServer.terminal.contains($0["state"].s) }.map { $0["user"]["text"].s }.sorted()
        }
        let waiting = await unfinished()
        XCTAssertEqual(waiting, ["v1", "v3"])
        await server.recover()
        let left = await unfinished()
        XCTAssertEqual(left, [])
    }
}
