// Interruption: what a cancelled or failing StateGraph run saves and replays (sync and async runs compared), what a
// FairScheduler round claims, starts and waits for when `starting` throws, and how a routed turn keeps each agent's context
// and its tool results in call order while sub-agents run at the same time.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainAgents
import XCTest

/// A SyncCheckpointer in memory whose `save` throws once for each position named in `failOnce`.
private final class MemoryCheckpointer: SyncCheckpointer {
    struct SaveFailed: Error {}
    let saved = Locked<[Int: Checkpoint]>([:]), failOnce: Locked<Set<String>>
    init(failOnce: Set<String> = []) { self.failOnce = Locked(failOnce) }
    func load(_ thread: Int) throws -> Checkpoint? { saved.v[thread] }
    func save(_ thread: Int, _ checkpoint: Checkpoint) throws {
        var fail = false
        failOnce.withValue { fail = $0.remove(checkpoint.next) != nil }
        if fail { throw SaveFailed() }
        saved.withValue { $0[thread] = checkpoint }
    }
}

/// Records the agent, thread and depth of each model call its agent makes.
private struct RecordContext: AgentMiddleware {
    let seen: Locked<[String]>
    func beforeLLM(_ request: CompletionRequest, context: AgentContext) async throws -> CompletionRequest {
        seen.withValue { $0.append("\(context.agent) \(context.thread) \(context.depth)") }
        return request
    }
}

final class InterruptionTests: XCTestCase {
    struct Crash: Error {}

    // A cycle of sync nodes: they run on a queue, outside the run's task, so they cannot see its cancellation. The node in
    // progress finishes and is saved; the run then throws instead of starting the next step.
    func testACancelledRunSavesTheStepInProgressAndStartsNoOther() async throws {
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        var def = StateGraph.Definition()
        def.node("loop") { s in
            s["n"] = .int(s["n"].int + 1)
            if s["n"].int == 1 { entered.signal(); _ = release.wait(timeout: .now() + 5) }   // the test cancels here
            return s["n"].int < 50 ? "loop" : nil                                          // bounded, so a run that ignores cancellation ends
        }
        let cp = InMemoryCheckpointer(), g = StateGraph(def, checkpointer: cp)
        let run = Task { try await g.run(thread: 1, from: Checkpoint(next: "loop", state: ["n": 0]), attrs: SpanAttributes()) }
        _ = try await Blocking.run { entered.wait(timeout: .now() + 5) }
        run.cancel()
        release.signal()
        do { let end = try await run.value; XCTFail("finished after cancellation at n=\(end["n"].int)") } catch {
            XCTAssert(error is CancellationError, "\(error)")
        }
        let saved = await cp.load(1)
        XCTAssertEqual(saved?.next, "loop")                                                // resume starts the next step
        XCTAssertEqual(saved?.state, ["n": 1])                                             // the step that was running is saved
    }

    // Cancelled before an agent node starts: the node is not entered, so its model is never called. Resume runs it once.
    func testCancelledBeforeAnAgentNodeTheNodeDoesNotStart() async throws {
        let model = MockLLM([.text("draft 1")]), agent = ToolAgent(name: "writer", llm: model)
        let entered = Locked(0), prep = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        var def = StateGraph.Definition()
        def.node("prep") { s in s["prep"] = true; prep.signal(); _ = release.wait(timeout: .now() + 5); return "write" }
        def.asyncNode("write") { s in
            entered.withValue { $0 += 1 }
            s["draft"] = .string(try await agent.respond(AgentInput(text: "draft", thread: "t")).text)
            return nil
        }
        let cp = InMemoryCheckpointer(), g = StateGraph(def, checkpointer: cp)
        let run = Task { try await g.run(thread: 1, from: Checkpoint(next: "prep", state: [:]), attrs: SpanAttributes()) }
        _ = try await Blocking.run { prep.wait(timeout: .now() + 5) }
        run.cancel()
        release.signal()
        do { _ = try await run.value; XCTFail("finished") } catch { XCTAssert(error is CancellationError, "\(error)") }
        XCTAssertEqual(entered.v, 0)                                                       // the next node did not start
        var calls = await model.requests.count
        XCTAssertEqual(calls, 0)
        let loaded = await cp.load(1), saved = try XCTUnwrap(loaded)
        XCTAssertEqual(saved.next, "write")
        XCTAssertEqual(saved.state, ["prep": true])
        let end = try await g.run(thread: 1, from: saved, attrs: SpanAttributes())
        XCTAssertEqual(end, ["prep": true, "draft": "draft 1"])
        calls = await model.requests.count
        XCTAssertEqual([entered.v, calls], [1, 1])
    }

    // Cancelled while the node's model call runs: the node throws CancellationError, nothing of it is saved, and resume runs
    // the whole node again, including the work it did before the model call.
    func testCancelledDuringAModelCallTheNodeRunsAgainOnResume() async throws {
        let modelEntered = Event(), notified = Locked(0)
        let model = MockLLM([.respond { _ in await modelEntered.fire(); _ = await untilCancelled(); throw CancellationError() }, .text("draft 2")])
        let agent = ToolAgent(name: "writer", llm: model)
        var def = StateGraph.Definition()
        def.asyncNode("write") { s in
            notified.withValue { $0 += 1 }                                                 // an outside effect before the model call
            s["draft"] = .string(try await agent.respond(AgentInput(text: "draft", thread: "t")).text)
            return nil
        }
        let cp = InMemoryCheckpointer(), g = StateGraph(def, checkpointer: cp), first = Checkpoint(next: "write", state: [:])
        let run = Task { try await g.resume(thread: 1, initial: { first }, attrs: SpanAttributes()) }
        let started = await modelEntered.wait()
        XCTAssertTrue(started)
        run.cancel()
        do { _ = try await run.value; XCTFail("finished") } catch { XCTAssert(error is CancellationError, "\(error)") }
        let saved = await cp.load(1)
        XCTAssertEqual(saved?.next, "write")
        XCTAssertEqual(saved?.state, [:])                                                  // only the initial checkpoint
        let end = try await g.resume(thread: 1, initial: { first }, attrs: SpanAttributes())
        XCTAssertEqual(end, ["draft": "draft 2"])
        let calls = await model.requests.count
        XCTAssertEqual([notified.v, calls], [2, 2])                                        // the effect repeated: it must be idempotent
    }

    struct Outcome: Equatable {
        var result: String, next: String?, state: JSON?, runs: [String]
    }

    /// Runs a → b → finish for thread 1 through the sync or the async `resume`, `b` doing `work` first.
    private func outcome(sync: Bool, failSave: Set<String> = [], twice: Bool = false,
                         _ work: @escaping @Sendable (inout JSON) throws -> Void) async -> Outcome {
        let runs = Locked<[String]>([]), cp = MemoryCheckpointer(failOnce: failSave)
        var def = StateGraph.Definition()
        def.node("a") { s in runs.withValue { $0.append("a") }; s["a"] = 1; return "b" }
        def.node("b") { s in runs.withValue { $0.append("b") }; try work(&s); s["b"] = 2; return nil }
        def.edge("a", "b")
        def.edge("b", "")
        let g = StateGraph(def, checkpointer: cp)
        var result = ""
        for _ in 0..<(twice ? 2 : 1) {
            do {
                if sync {
                    _ = try await Blocking.run { try g.resume(thread: 1, initial: { Checkpoint(next: "a", state: [:]) }, attrs: SpanAttributes()) }
                } else {
                    _ = try await g.resume(thread: 1, initial: { Checkpoint(next: "a", state: [:]) }, attrs: SpanAttributes())
                }
                result = "finished"
            } catch { result = "\(error)" }
        }
        let saved = cp.saved.v[1]
        return Outcome(result: result, next: saved?.next, state: saved?.state, runs: runs.v)
    }

    // Both runs save the same checkpoints. A failed step or a failed save keeps the previous checkpoint, so the step runs again.
    func testSyncAndAsyncRunsSaveTheSameCheckpoints() async {
        let approval = "\(SwilError.awaitingApproval("7"))"
        let cases: [(String, Outcome, Set<String>, Bool, @Sendable (inout JSON) throws -> Void)] = [
            ("success", Outcome(result: "finished", next: "", state: ["a": 1, "b": 2], runs: ["a", "b"]), [], false, { _ in }),
            ("failure", Outcome(result: "Crash()", next: "b", state: ["a": 1], runs: ["a", "b"]), [], false,
             { s in s["partial"] = true; throw Crash() }),                                 // the failed step's edit is not saved
            ("approval", Outcome(result: approval, next: "b", state: ["a": 1, "asked": true], runs: ["a", "b"]), [], false,
             { s in s["asked"] = true; throw SwilError.awaitingApproval("7") }),           // saved with the request, b asks again on resume
            ("save fails", Outcome(result: "SaveFailed()", next: "a", state: [:], runs: ["a"]), ["b"], false, { _ in }),
            ("save fails, resumed", Outcome(result: "finished", next: "", state: ["a": 1, "b": 2], runs: ["a", "a", "b"]), ["b"], true,
             { _ in }),                                                                    // a ran, its save failed: a runs again
        ]
        for (name, expected, failSave, twice, work) in cases {
            let viaSync = await outcome(sync: true, failSave: failSave, twice: twice, work)
            let viaAsync = await outcome(sync: false, failSave: failSave, twice: twice, work)
            XCTAssertEqual(viaSync, expected, "sync \(name)")
            XCTAssertEqual(viaAsync, expected, "async \(name)")
        }
    }

    // pick claims every job of the round before the first `starting`; a throw stops the round. Later claims stand, those jobs do
    // not start, and waitAll waits only for the jobs that did.
    func testAThrowingStartStopsTheRoundAndLeavesLaterClaimsUnstarted() throws {
        struct Refused: Error {}
        let s = FairScheduler(maxParallel: 3, threadPrefix: "test-job-")
        let jobs = [Job(id: 1, group: "p"), Job(id: 2, group: "p"), Job(id: 3, group: "q"), Job(id: 4, group: "r")]
        let log = Locked<[String]>([]), gate = DispatchSemaphore(value: 0)
        XCTAssertThrowsError(try Blocking.wait {
            try await s.tick({ _ in jobs }, claim: { j in log.withValue { $0.append("claim \(j.id)") }; return true },
                             starting: { j in log.withValue { $0.append("starting \(j.id)") }; if j.id == 3 { throw Refused() } }) { j in
                _ = gate.wait(timeout: .now() + 5)
                log.withValue { $0.append("ran \(j.id)") }
            }
        }) { XCTAssert($0 is Refused, "\($0)") }
        XCTAssertEqual(log.v, ["claim 1", "claim 3", "claim 4", "starting 1", "starting 3"])   // 2 shares 1's group; 4 is claimed only
        XCTAssertEqual(try Blocking.wait { await s.busy }, [1: "p"])
        gate.signal()
        try Blocking.wait { await s.waitAll() }
        XCTAssertEqual(log.v.last, "ran 1")
        XCTAssertEqual(try Blocking.wait { await s.busy }, [:])
    }

    // front routes to lead, whose one reply calls slow and fast at the same time. slow answers only after fast's result
    // was reported, so the results finish out of call order; the model still gets them in call order.
    func testARoutedTurnKeepsEachContextAndTheToolResultsInCallOrder() async throws {
        let seen = Locked<[String]>([]), fastReported = Event()
        let slow = ToolAgent(name: "slow", llm: MockLLM([.respond { _ in
            _ = await fastReported.wait()
            return Message(role: .assistant, content: [.text("slow answer")])
        }]), middleware: [RecordContext(seen: seen)])
        let fast = ToolAgent(name: "fast", llm: MockLLM([.text("fast answer")]), middleware: [RecordContext(seen: seen)])
        let leadModel = MockLLM([.toolCalls([ToolCall(id: "c1", name: "slow", arguments: ["message": "a"]),
                                             ToolCall(id: "c2", name: "fast", arguments: ["message": "b"])]), .text("both done")])
        let lead = ToolAgent(name: "lead", llm: leadModel, tools: [AgentTool(slow, description: "slow"), AgentTool(fast, description: "fast")],
                             middleware: [RecordContext(seen: seen)])
        let front = RouterAgent(name: "front", agents: [lead]) { _, _ in .score(1) }
        var events: [String] = []
        for try await e in front.stream(AgentInput(text: "go", thread: "t")) {
            switch e {
            case .toolResult(let call, let result):
                events.append("\(call.id) \(result.split(separator: "\n").joined(separator: " "))")
                if call.name == "fast" { await fastReported.fire() }
            case .done(let out): events.append("done \(out.text) \(out.data?["routed_to"].s ?? "") \(out.data?["tools"].dump() ?? "")")
            default: continue
            }
        }
        XCTAssertEqual(events, ["c2 OK: fast fast answer", "c1 OK: slow slow answer", "done both done lead [\"slow\",\"fast\"]"])
        let second = await leadModel.requests.last
        let answers = second?.messages.filter { $0.role == .tool }.map { "\($0.toolCallId ?? "") \(ToolAgent.text($0).split(separator: "\n").joined(separator: " "))" }
        XCTAssertEqual(answers, ["c1 OK: slow slow answer", "c2 OK: fast fast answer"])
        let contexts = seen.v                                                              // the router adds no level
        XCTAssertEqual(contexts.count, 4)
        XCTAssertEqual([contexts.first, contexts.last], ["lead t 1", "lead t 1"])
        XCTAssertEqual(Set(contexts.dropFirst().dropLast()), ["slow t/slow 2", "fast t/fast 2"])
    }

    // Cancelled while a sub-agent's model call runs: the sub-agent's answer is the FAIL of a cancelled call, and the lead
    // throws CancellationError instead of calling its model again.
    func testCancellingARoutedTurnDuringASubAgentCallEndsTheTurn() async throws {
        let entered = Event()
        let sub = ToolAgent(name: "sub", llm: MockLLM([.respond { _ in await entered.fire(); _ = await untilCancelled(); throw CancellationError() }]))
        let leadModel = MockLLM([.toolCall("sub", ["message": "a"]), .text("unreachable")])
        let lead = ToolAgent(name: "lead", llm: leadModel, tools: [AgentTool(sub, description: "sub")])
        let front = RouterAgent(name: "front", agents: [lead]) { _, _ in .score(1) }
        let turn = Task { try await front.respond(AgentInput(text: "go", thread: "t")) }
        let started = await entered.wait()
        XCTAssertTrue(started)
        turn.cancel()
        do { _ = try await turn.value; XCTFail("answered") } catch { XCTAssert(error is CancellationError, "\(error)") }
        let calls = await leadModel.requests.count
        XCTAssertEqual(calls, 1)
    }
}
