// The build-log diagnostics fixture: one scripted response asks `read_build_log` for CompileSwift (request A) and then for Ld
// (request B). A's first attempt reports a retryable "log busy", B succeeds, A retries once under a two-attempt policy and
// succeeds, and the next model call reads both results in request order. Gates make the overlap deterministic: B is released
// only once both first attempts are in the tool body, A's first attempt fails only after B finished, every wait gives up after
// 5 seconds with FixtureGateTimeout instead of hanging, and `release()` opens every gate whether or not a retry happened.
// Everything is synthetic and local; the paths and thread are leak sentinels. The scripted replies, usage and stub behaviour
// are the replay inputs: tests and the example app build the same run from them.
import Foundation
import os
import SwilChainAgents
import SwilChainCore

/// A gate waited on longer than its limit.
struct FixtureGateTimeout: Error, CustomStringConvertible {
    var gate: String
    var description: String { "fixture gate \(gate) did not open within 5 s" }
}

/// A one-shot gate that async and synchronous code can wait on.
final class FixtureGate: Sendable {
    let name: String
    private let isOpen: OSAllocatedUnfairLock<Bool>
    init(_ name: String, open: Bool = false) {
        self.name = name
        isOpen = OSAllocatedUnfairLock(initialState: open)
    }
    func open() { isOpen.withLock { $0 = true } }
    var opened: Bool { isOpen.withLock { $0 } }
    func wait(limit: Duration = .seconds(5)) async throws {
        let end = ContinuousClock.now + limit
        while !opened {
            guard ContinuousClock.now < end else { throw FixtureGateTimeout(gate: name) }
            try await Task.sleep(for: .milliseconds(2))
        }
    }
    func waitBlocking(limit: Duration = .seconds(5)) throws {
        let end = ContinuousClock.now + limit
        while !opened {
            guard ContinuousClock.now < end else { throw FixtureGateTimeout(gate: name) }
            usleep(2_000)
        }
    }
}

/// Entries into the tool body per build step, and the most bodies in flight at once, counted by the stub itself: oracles
/// independent of the capture.
final class FixtureCounter: Sendable {
    private struct State { var counts: [String: Int] = [:], inFlight = 0, peak = 0 }
    private let state = OSAllocatedUnfairLock(initialState: State())
    func enter(_ key: String) -> Int {
        state.withLock { s in
            s.counts[key, default: 0] += 1
            s.inFlight += 1
            s.peak = max(s.peak, s.inFlight)
            return s.counts[key]!
        }
    }
    func exit() { state.withLock { $0.inFlight -= 1 } }
    subscript(key: String) -> Int { state.withLock { $0.counts[key] ?? 0 } }
    /// The most tool bodies that ran at the same time.
    var peak: Int { state.withLock { $0.peak } }
}

/// The shared fixture. Build a fresh one per run: its model, counters and gates are single-use.
struct BuildLogFixture {
    /// The leak sentinel: it appears in the arguments, the thread and A's error, and must never reach an export.
    static let sentinel = "sentinel-7f3a"
    /// Names the fixture declares safe to export (all synthetic).
    static let privacy = CapturePrivacy(safeNames: ["builder", "read_build_log", "mock:model"], verbatimProviderIds: true)
    /// Usage of each scripted response.
    static let usage = Usage(input: 120, cached: 20, output: 30, costUsd: 0.0012)
    /// A's attempt budget, the first attempt included: 2 permits one retry. The regression check sets it to 1.
    static let attemptBudget = 2

    let model: MockLLM
    let counts = FixtureCounter()
    let aEntered = FixtureGate("aEntered"), bEntered = FixtureGate("bEntered"), bDone = FixtureGate("bDone")
    /// Holds A's second attempt until opened; open from the start unless the run is meant to be inspected live.
    let hold: FixtureGate
    let agent: ToolAgent
    let input = AgentInput(text: "Why did the build fail?", thread: "\(BuildLogFixture.sentinel)-thread")

    /// `maxAttempts` is A's retry budget (2 permits one retry); `sync` runs a synchronous tool on a concurrent queue;
    /// `rewriteB` adds an `afterLLM` middleware that changes only B's arguments, leaving A as the provider made it; `narrate`
    /// adds one before it that changes only the response's text.
    init(maxAttempts: Int = BuildLogFixture.attemptBudget, sync: Bool = false, holdSecondAttempt: Bool = false, rewriteB: Bool = false,
         narrate: Bool = false) {
        var usage = Self.usage
        usage.costSource = .provider
        model = MockLLM([
            .toolCalls([ToolCall(id: "toolu_A", name: "read_build_log", arguments: ["step": "CompileSwift", "path": .string(Self.path("CompileSwift"))]),
                        ToolCall(id: "toolu_B", name: "read_build_log", arguments: ["step": "Ld", "path": .string(Self.path("Ld"))])]),
            .text("CompileSwift recovered after one retry; Ld linked."),
        ], usage: usage)
        hold = FixtureGate("hold", open: !holdSecondAttempt)
        let (counts, aEntered, bEntered, bDone, hold) = (counts, aEntered, bEntered, bDone, hold)
        let params = [ToolParam(name: "step", type: "string"), ToolParam(name: "path", type: "string")]
        let tool: any Tool
        if sync {
            tool = FunctionTool(name: "read_build_log", desc: "Reads one build step's log.", params: params, hints: ToolHints(readOnly: true)) { args in
                try Self.read(args["step"].s, path: args["path"].s, counts: counts, aEntered: aEntered, bEntered: bEntered) {
                    try ($0 == "bDone" ? bDone : $0 == "aEntered" ? aEntered : hold).waitBlocking()
                }
            }
        } else {
            tool = AsyncLogTool(counts: counts, aEntered: aEntered, bEntered: bEntered, bDone: bDone, hold: hold, params: params)
        }
        let gates = Hooks(afterTool: { call, result, _ in
            if call.arguments["step"].s == "Ld" { bDone.open() }                    // A's first attempt fails after B finished
            return result
        })
        agent = ToolAgent(name: "builder", llm: model, tools: [tool], settings: ToolAgent.Settings(parallelToolCalls: 2),
                          middleware: (narrate ? [NarrateCalls()] : []) + (rewriteB ? [VerboseLd()] : []) + [gates, ToolRetryPolicy(tools: ["read_build_log"], maxAttempts: maxAttempts)],
                          queue: DispatchQueue(label: "fixture.read_build_log", attributes: .concurrent))
    }

    static func path(_ step: String) -> String { "/Users/\(sentinel)/Private/\(step).log" }

    /// Opens every gate, so nothing waits on a step that did not happen (a retry that a budget of one never grants).
    func release() {
        for g in [aEntered, bEntered, bDone, hold] { g.open() }
    }

    /// The stub's behaviour per input; `wait` blocks on a gate by name. B returns once A's first attempt is also in the body.
    static func read(_ step: String, path: String, counts: FixtureCounter, aEntered: FixtureGate, bEntered: FixtureGate,
                     wait: (String) throws -> Void) throws -> String {
        let n = counts.enter(step)
        defer { counts.exit() }
        if step == "CompileSwift" {
            if n == 1 {
                aEntered.open()
                try wait("bDone")
                throw RetryableToolError("log busy: \(path)")
            }
            try wait("hold")
            return "OK: CompileSwift: 0 errors"
        }
        bEntered.open()
        try wait("aEntered")                                                    // both first attempts are in flight
        return "OK: Ld: linked"
    }
}

/// The asynchronous `read_build_log`, run in the agent's task group.
private struct AsyncLogTool: Tool {
    let counts: FixtureCounter
    let aEntered: FixtureGate, bEntered: FixtureGate, bDone: FixtureGate, hold: FixtureGate
    let params: [ToolParam]
    let name = "read_build_log", description = "Reads one build step's log."
    var inputSchema: JSONSchema { .object(params) }
    var hints: ToolHints { ToolHints(readOnly: true) }
    func call(_ args: JSON) async throws -> String {
        let n = counts.enter(args["step"].s)
        defer { counts.exit() }
        if args["step"].s == "CompileSwift" {
            if n == 1 {
                aEntered.open()
                try await bDone.wait()
                throw RetryableToolError("log busy: \(args["path"].s)")
            }
            try await hold.wait()
            return "OK: CompileSwift: 0 errors"
        }
        bEntered.open()
        try await aEntered.wait()                                               // both first attempts are in flight
        return "OK: Ld: linked"
    }
}

/// The diagnostics workflow end to end: capture the fixture's turn, select A's second attempt by structure, ask why it ran
/// and what it cost, then export the artifact and read it back.
func explainBuildLogRetry() async throws -> (why: CaptureWhy, cost: CaptureCost, artifact: CaptureArtifact) {
    let fixture = BuildLogFixture()
    defer { fixture.release() }
    let capture = CaptureSession(scenario: "build-log", privacy: BuildLogFixture.privacy)
    _ = try await capture.run { try await fixture.agent.respond(fixture.input) }
    let artifact = capture.finalize()

    let first = try artifact.single(.modelResponded) { $0.step == 1 }
    let a = try artifact.toolRequest(issuedBy: first.id, position: 0)
    let secondAttempt = artifact.executions(of: a.id)[1]

    let saved = try CaptureArtifact.decode(artifact.jsonData())
    return (saved.why(secondAttempt.id), saved.cost(a.id), saved)
}

/// Changes only the text of a response that calls tools.
struct NarrateCalls: AgentMiddleware {
    func afterLLM(_ c: Completion, context: AgentContext) async throws -> Completion {
        guard !c.message.toolCalls.isEmpty else { return c }
        var out = c
        out.message.content = [.text("Reading both logs.")]
        return out
    }
}

/// Changes only B's arguments: Ld's verbose log instead of its log.
struct VerboseLd: AgentMiddleware {
    func afterLLM(_ c: Completion, context: AgentContext) async throws -> Completion {
        guard let i = c.message.toolCalls.firstIndex(where: { $0.arguments["step"].s == "Ld" }) else { return c }
        var out = c
        out.message.toolCalls[i].arguments = ["step": "Ld", "path": .string(BuildLogFixture.path("Ld-verbose"))]
        return out
    }
}
