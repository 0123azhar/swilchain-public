// OpenTelemetryTracer and OSLogTracer: an agent turn exported as one OTLP trace with GenAI attributes, batching, a bounded
// queue, failed exports, and the OSLog tracer's bounded open-span table.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainAgents
@testable @_spi(Internal) import SwilChainTrace
import XCTest

final class OpenTelemetryTracerTests: XCTestCase {
    /// The attributes of an OTLP span as key → value.
    func attributes(_ span: JSON) -> [String: JSON] {
        Dictionary(span["attributes"].arr.map { a in (a["key"].s, a["value"].obj.values.first ?? .null) }) { $1 }
    }

    func testAnAgentTurnIsOneTraceWithGenAIAttributes() async throws {
        let bodies = Locked<[JSON]>([])
        let tracer = OpenTelemetryTracer(serviceName: "tests", resource: ["deployment.environment": "ci"], export: { b in bodies.withValue { $0.append(b) } })
        let model = MockLLM([.toolCall("echo", ["text": "hi"]), .toolCall("nope"), .text("done")], id: "anthropic:claude-test",
                            usage: Usage(input: 7, cached: 2, output: 3, costUsd: 0.01))
        let echo = FunctionTool(name: "echo", desc: "echo", params: [.s("text")]) { a in "OK: \(a["text"].s)" }
        let agent = ToolAgent(name: "helper", llm: model, tools: [echo], tracer: tracer)
        _ = try await agent.respond(AgentInput(text: "go", thread: "t-1"))
        let waiting = await tracer.waiting
        XCTAssertEqual(waiting, 6)                                             // below the batch size: nothing sent yet
        try await tracer.flush()

        XCTAssertEqual(bodies.v.count, 1)
        let rs = bodies.v[0]["resourceSpans"][0]
        let resource = attributes(rs["resource"])
        XCTAssertEqual(resource["service.name"], "tests")
        XCTAssertEqual(resource["deployment.environment"], "ci")
        let spans = rs["scopeSpans"][0]["spans"].arr
        XCTAssertEqual(spans.map { $0["name"].s }, ["chat claude-test", "execute_tool echo", "chat claude-test", "execute_tool nope",
                                                    "chat claude-test", "invoke_agent helper"])
        XCTAssertEqual(Set(spans.map { $0["traceId"].s }).count, 1)
        XCTAssertEqual(spans[0]["traceId"].s.count, 32)
        let root = try XCTUnwrap(spans.last)
        XCTAssertTrue(root["parentSpanId"].isNull)
        XCTAssertEqual(Set(spans.dropLast().map { $0["parentSpanId"].s }), [root["spanId"].s])
        XCTAssertEqual(spans.map { $0["kind"].int }, [3, 1, 3, 1, 3, 1])
        let chat = attributes(spans[0])
        XCTAssertEqual(chat["gen_ai.operation.name"], "chat")
        XCTAssertEqual(chat["gen_ai.provider.name"], "anthropic")
        XCTAssertEqual(chat["gen_ai.request.model"], "claude-test")
        XCTAssertEqual(chat["gen_ai.usage.input_tokens"], "7")
        XCTAssertEqual(chat["gen_ai.usage.output_tokens"], "3")
        XCTAssertEqual(chat["swilchain.cost_usd"], 0.01)
        XCTAssertEqual(attributes(spans[1])["gen_ai.tool.name"], "echo")
        XCTAssertEqual(attributes(root)["gen_ai.agent.name"], "helper")
        XCTAssertEqual(attributes(root)["swilchain.scope"], "t-1")
        XCTAssertTrue(spans[1]["status"].isNull)
        XCTAssertEqual(spans[3]["status"], ["code": 2, "message": "unknown tool nope"])
        XCTAssertGreaterThanOrEqual(Int(root["endTimeUnixNano"].s) ?? 0, Int(root["startTimeUnixNano"].s) ?? .max)
    }

    func testBatchesAreBoundedAndFailedExportsAreCounted() async throws {
        let sent = Locked<[Int]>([]), fail = Locked(false)
        let tracer = OpenTelemetryTracer(serviceName: "tests", batchSize: 2, maxQueue: 3, flushInterval: .seconds(60), export: { b in
            if fail.v { throw SwilError.transport("collector down") }
            sent.withValue { $0.append(b["resourceSpans"][0]["scopeSpans"][0]["spans"].arr.count) }
        })
        for i in 0..<2 { await tracer.closeSpan(await tracer.openSpan("tool", "t\(i)", SpanAttributes(), parent: nil, started: nil), SpanEnd(ok: true)) }
        while sent.v.isEmpty { await Task.yield() }                            // a full batch goes out on its own
        XCTAssertEqual(sent.v, [2])

        fail.v = true
        let ids = await (0..<5).asyncMap { i in await tracer.openSpan("tool", "u\(i)", SpanAttributes(), parent: nil, started: nil) }
        for id in ids.prefix(1) { await tracer.closeSpan(id, SpanEnd(ok: true)) }
        do { try await tracer.flush(); XCTFail("sent") } catch { XCTAssertEqual("\(error)", "collector down") }
        let dropped = await tracer.dropped
        XCTAssertEqual(dropped, 1)
        await tracer.closeSpan(9_999, SpanEnd(ok: true))                       // unknown ids are ignored
        let waiting = await tracer.waiting
        XCTAssertEqual(waiting, 0)
    }

    func testOSLogTracerKeepsABoundedSetOfOpenSpans() async {
        let tracer = OSLogTracer(category: "tests", maxOpenSpans: 2)
        let a = await tracer.openSpan("agent", "a", SpanAttributes(), parent: nil, started: nil)
        let b = await tracer.openSpan("tool", "b", SpanAttributes(), parent: a, started: nil)
        _ = await tracer.openSpan("tool", "c", SpanAttributes(), parent: a, started: nil)
        XCTAssertEqual([a, b], [1, 2])
        let open = await tracer.openSpans
        XCTAssertEqual(open, 2)                                                 // the oldest was forgotten
        await tracer.closeSpan(b, SpanEnd(ok: false, error: "boom", usage: ["input": 1, "output": 2]))
        await tracer.closeSpan(a, SpanEnd(ok: true))                            // already forgotten: ignored
        let left = await tracer.openSpans
        XCTAssertEqual(left, 1)
    }
}

extension Sequence where Element: Sendable {
    /// The results of `transform` for each element, in order, one after another.
    func asyncMap<T>(_ transform: (Element) async -> T) async -> [T] {
        var out: [T] = []
        for e in self { out.append(await transform(e)) }
        return out
    }
}

/// A collector that holds every export until `open()`, records each batch's span names in the order exports start and end,
/// the most exports that ran at once, and fails the batches whose first span is listed in `failing`.
private actor Collector {
    private(set) var started: [[String]] = [], finished: [[String]] = []
    private(set) var active = 0, maxActive = 0
    private var held = true
    private var waiters: [CheckedContinuation<Void, Never>] = []
    let failing: Set<String>
    init(failing: Set<String> = []) { self.failing = failing }

    func accept(_ body: JSON) async throws {
        let names = body["resourceSpans"][0]["scopeSpans"][0]["spans"].arr.map { $0["name"].s }
        started.append(names)
        active += 1
        maxActive = max(maxActive, active)
        if held { await withCheckedContinuation { waiters.append($0) } }
        active -= 1
        finished.append(names)
        if let first = names.first, failing.contains(first) { throw SwilError.transport("\(first) down") }
    }
    func open() {
        held = false
        for w in waiters { w.resume() }
        waiters = []
    }
}

extension OpenTelemetryTracerTests {
    fileprivate func tracer(_ c: Collector, batchSize: Int = 1, maxQueue: Int = 2048, interval: Duration = .seconds(60)) -> OpenTelemetryTracer {
        OpenTelemetryTracer(serviceName: "tests", batchSize: batchSize, maxQueue: maxQueue, flushInterval: interval,
                            export: { try await c.accept($0) })
    }
    /// Ends a span named "execute_tool <name>".
    func end(_ t: OpenTelemetryTracer, _ name: String) async {
        await t.closeSpan(await t.openSpan("tool", name, SpanAttributes(), parent: nil, started: nil), SpanEnd(ok: true))
    }
    /// Yields until `ready` holds, at most 5 seconds.
    func until(_ what: String, _ ready: () async -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while !(await ready()) {
            guard ContinuousClock.now < deadline else { return XCTFail("timed out waiting for \(what)") }
            await Task.yield()
        }
    }
    /// Opens `c` after `ms` milliseconds. Only how early an old, non-waiting flush is caught depends on it, never a pass.
    fileprivate func open(_ c: Collector, after ms: Int = 100) { Task { try? await Task.sleep(for: .milliseconds(ms)); await c.open() } }

    // A batch that left the queue and is exporting when flush() is called is part of what flush waits for.
    func testFlushWaitsForTheBatchAlreadyExportingAtEntry() async throws {
        let c = Collector(), t = tracer(c)
        await end(t, "a")
        await until("the export of a") { await c.started.count == 1 }
        open(c)
        try await t.flush()
        let finished = await c.finished, dropped = await t.dropped
        XCTAssertEqual(finished, [["execute_tool a"]])
        XCTAssertEqual(dropped, 0)
    }

    // A failed batch that was exporting at entry reaches the caller; flush still sends the rest and throws the first error.
    func testFlushThrowsTheFirstFailureAmongTheSpansItWaitsFor() async throws {
        let c = Collector(failing: ["execute_tool a", "execute_tool b"]), t = tracer(c, batchSize: 2)
        await end(t, "a"); await end(t, "a2")
        await until("the export of a") { await c.started.count == 1 }
        await end(t, "b")                                                   // queued behind the export, below the batch size
        open(c)
        do { try await t.flush(); XCTFail("flushed") } catch { XCTAssertEqual("\(error)", "execute_tool a down") }
        let finished = await c.finished, dropped = await t.dropped, waiting = await t.waiting
        XCTAssertEqual(finished, [["execute_tool a", "execute_tool a2"], ["execute_tool b"]])
        XCTAssertEqual(dropped, 3)
        XCTAssertEqual(waiting, 0)
        try await t.flush()                                                 // an earlier failure is not reported again
    }

    // Two overlapping flushes both return only after everything that ended before them, and exports never overlap.
    func testOverlappingFlushesBothWaitAndExportOneBatchAtATime() async throws {
        let c = Collector(), t = tracer(c)
        await end(t, "a")
        await until("the export of a") { await c.started.count == 1 }
        await end(t, "b")
        async let first: Void = t.flush()
        async let second: Void = t.flush()
        open(c)
        _ = try await (first, second)
        let finished = await c.finished, most = await c.maxActive
        XCTAssertEqual(finished, [["execute_tool a"], ["execute_tool b"]])
        XCTAssertEqual(most, 1)
    }

    // The timer fires while flush waits on a held export: the span it sends goes out after that export, not beside it.
    func testATimerFiringDuringFlushWaitsForTheExportInProgress() async throws {
        let c = Collector(), t = tracer(c, batchSize: 10, interval: .milliseconds(5))
        await end(t, "a")
        async let flushed: Void = t.flush()
        await until("the export of a") { await c.started.count == 1 }
        await end(t, "b")                                                   // ended after flush: starts a new timer
        open(c, after: 100)
        try await flushed
        await until("the timer's export of b") { await c.finished.count == 2 }
        let finished = await c.finished, most = await c.maxActive
        XCTAssertEqual(finished, [["execute_tool a"], ["execute_tool b"]])
        XCTAssertEqual(most, 1)
    }

    // Spans ending while an export is held wait in the bounded queue (the oldest are dropped and counted), not in more exports.
    func testSpansEndingDuringAHeldExportStayBoundedAndInOrder() async throws {
        let c = Collector(), t = tracer(c, maxQueue: 2)
        await end(t, "a")
        await until("the export of a") { await c.started.count == 1 }
        for n in ["b", "c", "d"] { await end(t, n) }
        let waiting = await t.waiting, dropped = await t.dropped, started = await c.started.count
        XCTAssertEqual(waiting, 2)
        XCTAssertEqual(dropped, 1)                                          // b
        XCTAssertEqual(started, 1)
        open(c)
        try await t.flush()
        let finished = await c.finished, most = await c.maxActive
        XCTAssertEqual(finished, [["execute_tool a"], ["execute_tool c"], ["execute_tool d"]])
        XCTAssertEqual(most, 1)
    }

    // Cancelled before the exporter is entered: flush throws at once and the span is still sent. Cancelled during a held
    // export: flush stops waiting and throws, while that export runs on and counts as usual.
    func testACancelledFlushStopsWaitingBeforeAndDuringAnExport() async throws {
        let c = Collector(), t = tracer(c, batchSize: 10)
        open(c, after: 3_000)                                               // only a flush that runs the export itself waits this out
        await end(t, "a")
        let before = Task { withUnsafeCurrentTask { $0?.cancel() }; try await t.flush() }
        do { try await before.value; XCTFail("flushed") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        await until("the export of a") { await c.started.count == 1 }

        let during = Task { try await t.flush() }
        during.cancel()
        let result = await during.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError, "\($0)") }
        let running = await c.finished.count
        XCTAssertEqual(running, 0)                                          // a's export is still held
        await c.open()
        try await t.flush()
        let finished = await c.finished, dropped = await t.dropped
        XCTAssertEqual(finished, [["execute_tool a"]])
        XCTAssertEqual(dropped, 0)
    }

    // flush cancels the interval timer. That timer must not fire afterwards and send a span that ended after the flush, which
    // waits for its own interval.
    func testATimerCancelledByFlushDoesNotSendALaterSpan() async throws {
        let tracer = OpenTelemetryTracer(serviceName: "t", batchSize: 2, flushInterval: .seconds(600), export: { _ in })
        let waiting = try await tracer.waitingAfterTheCancelledTimerRan()
        XCTAssertEqual(waiting, 1, "the cancelled timer sent the span that ended after flush")
        try await tracer.flush()
    }
}

private extension OpenTelemetryTracer {
    func end(_ name: String) { closeSpan(openSpan("tool", name, SpanAttributes(), parent: nil, started: nil), SpanEnd(ok: true)) }

    /// Spans waiting once the timer that `flush` cancelled has run to its end, with one span ended after the flush.
    func waitingAfterTheCancelledTimerRan() async throws -> Int {
        end("a")                                       // starts the timer
        end("b")                                       // a full batch: sent at once
        await sender?.value
        let cancelled = timer
        try await flush()
        end("later")                                   // starts a new timer
        await cancelled?.value
        await sender?.value
        return waiting
    }
}
