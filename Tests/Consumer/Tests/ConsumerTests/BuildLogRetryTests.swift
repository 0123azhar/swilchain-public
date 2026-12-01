// The documented diagnostics example (SwilChainCore's "Diagnosing a run" article), run as an ordinary consumer test with plain
// imports: capture a turn, save the artifact, read it back, ask why A's second attempt ran, and assert the behaviour.
import Foundation
import SwilChainAgents
import SwilChainCore
import XCTest

/// `read_build_log`: CompileSwift's log is busy the first time it is read; every other read succeeds.
struct BuildLog: Tool {
    actor Reads {
        var counts: [String: Int] = [:]
        func enter(_ step: String) -> Int { counts[step, default: 0] += 1; return counts[step]! }
    }
    let reads = Reads()
    let name = "read_build_log", description = "Reads one build step's log."
    var params: [ToolParam] { [ToolParam(name: "step", type: "string")] }
    var inputSchema: JSONSchema { .object(params) }
    var hints: ToolHints { ToolHints(readOnly: true) }
    func call(_ args: JSON) async throws -> String {
        let step = args["step"].s
        if await reads.enter(step) == 1, step == "CompileSwift" { throw RetryableToolError("log busy") }
        return "OK: \(step)"
    }
}

final class BuildLogRetryTests: XCTestCase {
    func testRequestARetriedOnceAndSucceeded() async throws {
        // One response asks for two logs with the same tool; A's first read is busy and the policy permits one retry.
        let model = MockLLM([
            .toolCalls([ToolCall(id: "toolu_A", name: "read_build_log", arguments: ["step": "CompileSwift"]),
                        ToolCall(id: "toolu_B", name: "read_build_log", arguments: ["step": "Ld"])]),
            .text("CompileSwift recovered after one retry; Ld linked."),
        ], usage: Usage(input: 120, cached: 20, output: 30, costUsd: 0.0012))
        let agent = ToolAgent(name: "builder", llm: model, tools: [BuildLog()],
                              middleware: [ToolRetryPolicy(tools: ["read_build_log"], maxAttempts: 2)])

        // Capture the turn.
        let capture = CaptureSession(scenario: "build-log", privacy: CapturePrivacy(safeNames: ["builder", "read_build_log"]))
        _ = try await capture.run { try await agent.respond(AgentInput(text: "Why did the build fail?", thread: "ci")) }

        // Save the artifact and read it back.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("build-log-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try capture.finalize().jsonData().write(to: url)
        let saved = try CaptureArtifact.decode(Data(contentsOf: url))

        // Select A and B by structure (step 1, positions 0 and 1) and assert the behaviour first; a failure names the
        // constraint, the observed count, the event ids and the causal path.
        let expect = try CaptureExpectations(saved, scenario: "build-log")
        let a = try expect.toolRequest(step: 1, position: 0), b = try expect.toolRequest(step: 1, position: 1)
        try expect.executions(of: a, 2)
        try expect.retryBudget(of: a, maxAttempts: 2)       // the first attempt counts: one retry
        try expect.result(of: a, .ok)
        try expect.executions(of: b, 1)
        try expect.noFinding(.toolFailed)

        // Ask why A's second attempt ran.
        let second = try XCTUnwrap(saved.executions(of: a.id).dropFirst().first, "A has no second attempt")
        let why = saved.why(second.id)
        print(why.chain.map(\.kind.rawValue).joined(separator: " ← "))
        // tool.retry ← tool.ended ← tool.started ← tool.requested ← model.responded ← model.requested ← turn.started
        XCTAssertEqual(why.chain.map(\.kind), [.toolRetry, .toolEnded, .toolStarted, .toolRequested, .modelResponded, .modelRequested, .turnStarted])
        XCTAssertEqual(why.chain.dropFirst(3).first?.event, a.id)   // the retry belongs to request A, not to B
    }
}
