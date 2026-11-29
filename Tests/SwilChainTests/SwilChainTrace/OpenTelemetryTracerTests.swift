// OpenTelemetryTracer and OSLogTracer: an agent turn exported as one OTLP trace with GenAI attributes, batching, a bounded
// queue, failed exports, and the OSLog tracer's bounded open-span table.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainAgents
@_spi(Internal) import SwilChainTrace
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
