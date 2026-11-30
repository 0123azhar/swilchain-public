// Streamed turns: ToolAgent's events in order, the default stream of any Agent, RouterAgent forwarding, and cancellation.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainAgents
@_spi(Internal) import SwilChainTools
import XCTest

private actor Fixed: Agent {
    nonisolated let name = "fixed"
    func respond(_ input: AgentInput) async throws -> AgentOutput { AgentOutput(text: "fixed: \(input.text)", engine: "test") }
}

/// A tracer whose tool spans stay opening until `release` ends. It records each span it closes as "<id> <ok> <error>".
private actor HeldToolSpan: Tracer {
    let entered: Event, release: AsyncStream<Void>
    private(set) var closed: [String] = []
    init(entered: Event, release: AsyncStream<Void>) {
        self.entered = entered
        self.release = release
    }
    func openSpan(_ kind: String, _ name: String, _ attrs: SpanAttributes, parent: Int?, started: Double?) async -> Int {
        guard kind == "tool" else { return 0 }
        await entered.fire()
        for await _ in release {}
        return 7
    }
    func closeSpan(_ id: Int, _ end: SpanEnd) { if id == 7 { closed.append("\(id) \(end.ok) \(end.error)") } }
}

/// The synchronous form: a tool span stays opening, on the tool's dispatch queue, until `release` is signalled.
private struct HeldSyncToolSpan: SyncTracer {
    let entered: Event, release: DispatchSemaphore, closed: Locked<[String]>
    var current: Int? { nil }
    func open(_ kind: String, _ name: String, _ attrs: SpanAttributes, parent: Int?, started: Double?) -> Int {
        guard kind == "tool" else { return 0 }
        Task { await entered.fire() }
        _ = release.wait(timeout: .now() + 5)
        return 7
    }
    func close(_ id: Int, _ end: SpanEnd) { if id == 7 { closed.withValue { $0.append("\(id) \(end.ok) \(end.error)") } } }
    func push(_ id: Int) {}
    func pop() {}
}

/// Records how each span ends ("llm ok", "agent CancellationError()") and fires `turnEnded` when the `agent` span closes:
/// the turn's observable termination, even after its stream was dropped.
private actor Spans: Tracer {
    private(set) var ends: [String] = []
    private var kinds: [String] = []
    let turnEnded = Event()
    func openSpan(_ kind: String, _ name: String, _ attrs: SpanAttributes, parent: Int?, started: Double?) async -> Int {
        kinds.append(kind)
        return kinds.count
    }
    func closeSpan(_ id: Int, _ end: SpanEnd) async {
        ends.append("\(kinds[id - 1]) \(end.ok ? "ok" : end.error)")
        if kinds[id - 1] == "agent" { await turnEnded.fire() }
    }
}

/// Holds each model call before it starts until the turn is cancelled.
private struct HoldBeforeModel: AgentMiddleware {
    func beforeLLM(_ request: CompletionRequest, context: AgentContext) async throws -> CompletionRequest {
        _ = await untilCancelled()
        return request
    }
}

/// Retries every failed model call after `delay`, firing `retrying` first.
private struct RetryLater: AgentMiddleware {
    let retrying = Event()
    let delay: Duration
    func onError(_ error: any Error, attempt: Int, context: AgentContext) async -> ErrorRecovery {
        await retrying.fire()
        return .retry(after: delay)
    }
}

/// A model reply that fires `entered`, waits for cancellation and records whether it saw it, then answers `late` anyway (a
/// provider whose response had already arrived) or, when `late` is nil, throws `CancellationError`.
private func waitingReply(entered: Event, sawCancel: Event, late: Message? = nil) -> MockLLM.Reply {
    .respond { _ in
        await entered.fire()
        if await untilCancelled() { await sawCancel.fire() }
        if let late { return late }
        throw CancellationError()
    }
}

/// `base` behind only `complete`, so a streamed turn calls it through the default `LLM.stream`, as 0.2.0's hanging fake did.
private struct CompleteOnly: LLM {
    let base: MockLLM
    var id: String { base.id }
    func complete(_ request: CompletionRequest) async throws -> Completion { try await base.complete(request) }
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

    // A retried model call reports its step again, so a display can drop the text that the failed attempt sent.
    func testARetriedModelCallReportsItsStepAgain() async throws {
        let agent = ToolAgent(name: "a", llm: PrefixThenFailLLM(prefix: "Hel", reply: "Hello there"), middleware: [RetryLater(delay: .zero)])
        let events = try await Self.log(agent.stream(AgentInput(text: "x", thread: "t")))
        XCTAssertEqual(events, ["step 1", "text Hel", "step 1", "text Hello", "text  there", "done Hello there []"])
    }

    // Whatever the deltas showed, a streamed turn ends as `respond` does (the same answer or error) and records the same history:
    // a done-only model, a streamed reply, text before a tool call, a rewritten answer, a blocked answer and a retried call.
    func testAStreamedTurnEndsWithTheAnswerAndHistoryOfRespond() async throws {
        let upper = FunctionGuardrail("upper") { check, _ in if case .output(let s) = check { return .rewrite(s.uppercased()) }; return .allow }
        let block = FunctionGuardrail("final") { check, _ in if case .output = check { return .block("not final") }; return .allow }
        let lookup = FunctionTool(name: "lookup", desc: "look up", params: [.s("q")]) { a in "OK: \(a["q"].s)" }
        let preamble = Message(role: .assistant, content: [.text("Checking.")], toolCalls: [ToolCall(id: "c1", name: "lookup", arguments: ["q": "x"])])
        let cases: [(String, @Sendable () -> any LLM, [any Guardrail])] = [
            ("done-only", { DoneOnlyLLM(reply: "draft") }, []),
            ("streamed", { ScriptedLLM([ScriptedLLM.say("a draft")]) }, []),
            ("tool step", { ScriptedLLM([preamble, ScriptedLLM.say("draft")]) }, []),
            ("rewritten", { ScriptedLLM([ScriptedLLM.say("draft")]) }, [upper]),
            ("blocked", { ScriptedLLM([ScriptedLLM.say("draft")]) }, [block]),
            ("retried", { PrefixThenFailLLM(prefix: "dr", reply: "draft") }, []),
        ]
        for (name, model, guardrails) in cases {
            func agent(_ history: DictConversation) -> ToolAgent {
                ToolAgent(name: "a", llm: model(), tools: [lookup], conversation: history, guardrails: guardrails, middleware: [RetryLater(delay: .zero)])
            }
            let streamedHistory = DictConversation(), answeredHistory = DictConversation()
            var streamed = "", answered = ""
            do {
                for try await e in agent(streamedHistory).stream(AgentInput(text: "x", thread: "t")) { if case .done(let o) = e { streamed = o.text } }
            } catch { streamed = "\(error)" }
            do { answered = try await agent(answeredHistory).respond(AgentInput(text: "x", thread: "t")).text } catch { answered = "\(error)" }
            XCTAssertEqual(streamed, answered, name)
            XCTAssertEqual(try streamedHistory.history("t").map(\.text), try answeredHistory.history("t").map(\.text), name)
        }
    }

    // Cancellation before the model starts. `.step` is emitted before the model is entered, so a consumer that stops at a
    // step may cancel the turn before the model runs; the agent then never calls it. (The former test assumed the model had
    // started and failed whenever it had not.)
    func testStoppingAtAStepBeforeTheModelStartsEndsTheTurnWithoutCallingIt() async throws {
        let model = MockLLM([.text("never")]), spans = Spans(), history = DictConversation()
        let agent = ToolAgent(name: "a", llm: model, conversation: history, tracer: spans, middleware: [HoldBeforeModel()])
        var seen: [String] = []
        for try await e in agent.stream(AgentInput(text: "x", thread: "t")) { if case .step(let n) = e { seen.append("step \(n)"); break } }
        let ended = await spans.turnEnded.wait()
        XCTAssertTrue(ended)
        XCTAssertEqual(seen, ["step 1"])
        let requests = await model.requests.count, ends = await spans.ends
        XCTAssertEqual(requests, 0)                                                        // the model was never entered
        XCTAssertEqual(ends, ["llm CancellationError()", "agent CancellationError()"])
        XCTAssertEqual(try history.history("t").count, 0)
    }

    // Cancellation during a running model call, by stopping iteration (with the model's own stream and with the default
    // `LLM.stream`), by cancelling the consuming task and by cancelling a `respond` task. Each time the model sees the
    // cancellation and the turn ends with CancellationError and no history.
    func testCancellingDuringAModelCallCancelsTheCall() async throws {
        for way in ["break", "break, default stream", "cancel stream task", "cancel respond task"] {
            let entered = Event(), sawCancel = Event(), spans = Spans(), history = DictConversation()
            let model = MockLLM([waitingReply(entered: entered, sawCancel: sawCancel)])
            let llm: any LLM = way == "break, default stream" ? CompleteOnly(base: model) : model
            let agent = ToolAgent(name: "a", llm: llm, conversation: history, tracer: spans)
            let input = AgentInput(text: "x", thread: "t")
            switch way {
            case "break", "break, default stream":
                for try await e in agent.stream(input) { if case .step = e { _ = await entered.wait(); break } }
            case "cancel stream task":
                let consumer = Task { try await Self.log(agent.stream(input)) }
                _ = await entered.wait()
                consumer.cancel()
                let events = try await consumer.value
                XCTAssertEqual(events, ["step 1"], way)        // the consumer's stream ends, without `done` and without throwing
            default:
                let turn = Task { try await agent.respond(input) }
                _ = await entered.wait()
                turn.cancel()
                do { _ = try await turn.value; XCTFail("answered") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
            }
            let saw = await sawCancel.wait(), ended = await spans.turnEnded.wait()
            XCTAssertTrue(saw, way)
            XCTAssertTrue(ended, way)
            let ends = await spans.ends
            XCTAssertEqual(ends, ["llm CancellationError()", "agent CancellationError()"], way)
            XCTAssertEqual(try history.history("t").count, 0, way)
        }
    }

    // Cancellation during a retry wait ends the wait at once and makes no further attempt.
    func testCancellingDuringARetryWaitEndsTheTurnWithoutAnotherAttempt() async throws {
        let model = MockLLM([.failure(SwilError.transport("flaky")), .text("second")]), retry = RetryLater(delay: .seconds(30))
        let agent = ToolAgent(name: "a", llm: model, middleware: [retry])
        let turn = Task { try await agent.respond(AgentInput(text: "x", thread: "t")) }
        let retrying = await retry.retrying.wait()
        XCTAssertTrue(retrying)
        let start = Date()
        turn.cancel()
        do { _ = try await turn.value; XCTFail("answered") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        let requests = await model.requests.count
        XCTAssertEqual(requests, 1)
    }

    // A model that answers although the turn was cancelled (its response had already arrived) cannot complete the turn: the
    // answer is not recorded and the tools it asks for do not start.
    func testACancelledTurnNeitherRecordsALateAnswerNorStartsItsTools() async throws {
        let ran = Locked(0)
        let tool = FunctionTool(name: "lookup", desc: "look up", params: []) { _ in ran.withValue { $0 += 1 }; return "OK" }
        let lateText = Message(role: .assistant, content: [.text("late answer")])
        let lateCall = Message(role: .assistant, content: [], toolCalls: [ToolCall(id: "c1", name: "lookup", arguments: [:])])
        for late in [lateText, lateCall] {
            let entered = Event(), sawCancel = Event(), history = DictConversation()
            let model = MockLLM([waitingReply(entered: entered, sawCancel: sawCancel, late: late), .text("after the tool")])
            let agent = ToolAgent(name: "a", llm: model, tools: [tool], conversation: history)
            let turn = Task { try await agent.respond(AgentInput(text: "x", thread: "t")) }
            _ = await entered.wait()
            turn.cancel()
            do { let out = try await turn.value; XCTFail("answered \(out.text)") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
            XCTAssertEqual(try history.history("t").count, 0)
            let requests = await model.requests.count
            XCTAssertEqual(requests, 1)
        }
        XCTAssertEqual(ran.v, 0)
    }

    // A synchronous tool that has started runs to the end (it runs on a dispatch queue outside the task); the turn then
    // starts neither the reply's next tool nor another model call.
    func testASynchronousToolThatHasStartedRunsToTheEndAndNothingElseStarts() async throws {
        let started = Event(), release = DispatchSemaphore(value: 0), log = Locked<[String]>([])
        let slow = FunctionTool(name: "slow", desc: "slow", params: []) { _ in
            log.withValue { $0.append("slow started") }
            Task { await started.fire() }
            release.wait()
            log.withValue { $0.append("slow finished") }
            return "OK"
        }
        let next = FunctionTool(name: "next", desc: "next", params: []) { _ in log.withValue { $0.append("next started") }; return "OK" }
        let model = MockLLM([.toolCalls([ToolCall(id: "", name: "slow", arguments: [:]), ToolCall(id: "", name: "next", arguments: [:])]),
                             .text("done")])
        let agent = ToolAgent(name: "a", llm: model, tools: [slow, next], settings: .init(parallelToolCalls: 1))
        let turn = Task { try await agent.respond(AgentInput(text: "x", thread: "t")) }
        _ = await started.wait()
        turn.cancel()
        release.signal()
        do { _ = try await turn.value; XCTFail("answered") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertEqual(log.v, ["slow started", "slow finished"])
        let requests = await model.requests.count
        XCTAssertEqual(requests, 1)
    }

    // A turn cancelled while a beforeTool middleware is suspended does not run the tool the middleware then returns.
    func testATurnCancelledDuringBeforeToolDoesNotRunTheTool() async throws {
        let ran = Locked(0), entered = Event(), release = AsyncStream<Void>.makeStream()
        let tool = FunctionTool(name: "count", desc: "count", params: []) { _ in ran.withValue { $0 += 1 }; return "OK" }
        let hook = Hooks(beforeTool: { call, _ in
            await entered.fire()
            for await _ in release.stream {}
            return call
        })
        let model = MockLLM([.toolCall("count"), .text("done")])
        let agent = ToolAgent(name: "a", llm: model, tools: [tool], middleware: [hook])
        let turn = Task { try await agent.respond(AgentInput(text: "x", thread: "t")) }
        _ = await entered.wait()
        turn.cancel()
        release.continuation.finish()
        do { _ = try await turn.value; XCTFail("answered") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertEqual(ran.v, 0, "the tool ran after the cancellation")
        let requests = await model.requests.count
        XCTAssertEqual(requests, 1)
    }

    // A turn cancelled while the tool of its last allowed step runs ends cancelled, not over the step limit.
    func testATurnCancelledDuringItsLastStepsToolThrowsCancellationError() async throws {
        let started = Event(), release = DispatchSemaphore(value: 0)
        let tool = FunctionTool(name: "wait", desc: "wait", params: []) { _ in
            Task { await started.fire() }
            _ = release.wait(timeout: .now() + 5)
            return "OK"
        }
        let agent = ToolAgent(name: "a", llm: MockLLM([.toolCall("wait")]), tools: [tool], settings: .init(maxSteps: 1))
        let turn = Task { try await agent.respond(AgentInput(text: "x", thread: "t")) }
        _ = await started.wait()
        turn.cancel()
        release.signal()
        do { _ = try await turn.value; XCTFail("answered") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
    }

    // A turn cancelled while its tracer opens a tool's span does not start the tool, and the span is closed as cancelled. Once
    // with an async tracer, once with a synchronous one, which opens the span on the tool's dispatch queue.
    func testATurnCancelledWhileATracerOpensTheToolSpanDoesNotRunTheTool() async throws {
        let ran = Locked(0)
        let tool = FunctionTool(name: "count", desc: "count", params: []) { _ in ran.withValue { $0 += 1 }; return "OK" }
        let entered = Event(), release = AsyncStream<Void>.makeStream()
        let tracer = HeldToolSpan(entered: entered, release: release.stream)
        let agent = ToolAgent(name: "a", llm: MockLLM([.toolCall("count"), .text("done")]), tools: [tool], tracer: tracer)
        let turn = Task { try await agent.respond(AgentInput(text: "x", thread: "t")) }
        _ = await entered.wait()
        turn.cancel()
        release.continuation.finish()
        do { _ = try await turn.value; XCTFail("answered") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertEqual(ran.v, 0, "the tool ran after the cancellation")
        let closed = await tracer.closed
        XCTAssertEqual(closed, ["7 false CancellationError()"])
    }

    func testATurnCancelledWhileASynchronousTracerOpensTheToolSpanDoesNotRunTheTool() async throws {
        let ran = Locked(0), closed = Locked<[String]>([])
        let tool = FunctionTool(name: "count", desc: "count", params: []) { _ in ran.withValue { $0 += 1 }; return "OK" }
        let entered = Event(), release = DispatchSemaphore(value: 0)
        let agent = ToolAgent(name: "a", llm: MockLLM([.toolCall("count"), .text("done")]), tools: [tool],
                              tracer: HeldSyncToolSpan(entered: entered, release: release, closed: closed))
        let turn = Task { try await agent.respond(AgentInput(text: "x", thread: "t")) }
        _ = await entered.wait()
        turn.cancel()
        release.signal()
        do { _ = try await turn.value; XCTFail("answered") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertEqual(ran.v, 0, "the tool ran on its queue after the cancellation")
        XCTAssertEqual(closed.v, ["7 false CancellationError()"])
    }

    // A stream that is dropped without being iterated cancels its turn.
    func testDroppingAStreamCancelsItsTurn() async throws {
        let entered = Event(), sawCancel = Event(), spans = Spans(), history = DictConversation()
        let agent = ToolAgent(name: "a", llm: MockLLM([waitingReply(entered: entered, sawCancel: sawCancel)]), conversation: history, tracer: spans)
        _ = agent.stream(AgentInput(text: "x", thread: "t"))
        let ended = await spans.turnEnded.wait()
        XCTAssertTrue(ended)
        let ends = await spans.ends
        XCTAssertEqual(ends.last, "agent CancellationError()")
        XCTAssertEqual(try history.history("t").count, 0)
    }
}
