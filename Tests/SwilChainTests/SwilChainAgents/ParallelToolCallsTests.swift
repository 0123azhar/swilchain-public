// Tool calls of one model reply: async tools run at the same time up to `parallelToolCalls`, answers keep call order, and
// synchronous tools run one at a time on the default serial queue but in parallel on a concurrent one.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainAgents
@_spi(Internal) import SwilChainTools
import XCTest

/// Counts calls in flight and the most at once.
private final class Gauge: Sendable {
    let state = Locked((now: 0, peak: 0))
    func enter() { state.withValue { $0.now += 1; $0.peak = max($0.peak, $0.now) } }
    func leave() { state.withValue { $0.now -= 1 } }
    var peak: Int { state.v.peak }
}

/// An async tool that takes `ms` milliseconds.
private struct Wait: Tool {
    let gauge: Gauge
    let name = "wait", description = "waits", hints = ToolHints()
    var params: [ToolParam] { [.i("ms", 0...1000, required: true)] }
    var inputSchema: JSONSchema { .object(params) }
    func call(_ args: JSON) async throws -> String {
        gauge.enter()
        defer { gauge.leave() }
        try await Task.sleep(for: .milliseconds(args["ms"].int))
        return "OK: waited \(args["ms"].int)"
    }
}

final class ParallelToolCallsTests: XCTestCase {
    static let reply = ScriptedLLM.call(("wait", ["ms": 300]), ("wait", ["ms": 10]), ("wait", ["ms": 10]))

    func testAsyncToolCallsRunInParallelUpToTheLimitAndAnswerInCallOrder() async throws {
        for (limit, peak) in [(4, 3), (2, 2), (1, 1)] {
            let gauge = Gauge(), llm = ScriptedLLM([Self.reply, ScriptedLLM.say("done")])
            let agent = ToolAgent(name: "a", llm: llm, tools: [Wait(gauge: gauge)], settings: .init(parallelToolCalls: limit))
            let started = Date()
            _ = try await agent.respond(AgentInput(text: "go", thread: "t"))
            XCTAssertEqual(gauge.peak, peak, "limit \(limit)")
            XCTAssertEqual(toolResults(llm.requests.v[1]), ["OK: waited 300", "OK: waited 10", "OK: waited 10"])
            XCTAssertEqual(llm.requests.v[1].messages.filter { $0.role == .tool }.map(\.toolCallId), ["c1", "c2", "c3"])
            if limit == 4 { XCTAssertLessThan(Date().timeIntervalSince(started), 0.32 + 0.25) }
        }
    }

    func testSyncToolsKeepTheirQueue() async throws {
        for (queue, peak) in [(DispatchQueue(label: "serial"), 1), (DispatchQueue(label: "concurrent", attributes: .concurrent), 3)] {
            let gauge = Gauge()
            let nap = FunctionTool(name: "wait", desc: "naps", params: [.i("ms", 0...1000, required: true)]) { a in
                gauge.enter()
                defer { gauge.leave() }
                Thread.sleep(forTimeInterval: Double(a["ms"].int) / 1000)
                return "OK: napped"
            }
            let llm = ScriptedLLM([ScriptedLLM.call(("wait", ["ms": 100]), ("wait", ["ms": 100]), ("wait", ["ms": 100])), ScriptedLLM.say("done")])
            _ = try await ToolAgent(name: "a", llm: llm, tools: [nap], queue: queue).respond(AgentInput(text: "go", thread: "t"))
            XCTAssertEqual(gauge.peak, peak)
        }
    }
}
