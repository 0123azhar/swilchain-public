// Capture on the backend path: RetryingBackend records each whole-run attempt and the decision between them, the CLI adapter
// pairs the provider's tool calls by its own ids (the issuing response stays unknown), and BackendAgent marks the boundary.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainBackends
@_spi(Internal) import SwilChainAgents
import XCTest

final class CaptureBackendTests: XCTestCase {
    static let toolTurn = jsonl([
        ["type": "assistant", "message": ["content": [["type": "tool_use", "id": "t1", "name": "Read", "input": ["file_path": "/private/x"]]]]],
        ["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "t1", "content": "ok"]]]],
        ["type": "result", "is_error": false, "result": "done", "usage": ["input_tokens": 5, "output_tokens": 7], "total_cost_usd": 0.05],
    ])

    func testRetryingBackendExplainsItsSecondAttempt() throws {
        let host = FakeHost()
        host.settingsValue.retry = (2, 0, 0)
        host.turns = [([#"{"type":"result","is_error":true,"result":"ECONNRESET"}"#], 0, ""), (Self.toolTurn, 0, "")]
        let capture = CaptureSession()
        var spec = RunSpec(prompt: "p", cwd: "/tmp")
        spec.capture = capture.scope
        let r = try RetryingBackend(ClaudeCodeBackend(name: "claude", host: host), host: host).run(spec, onSession: nil)
        XCTAssertTrue(r.ok)
        XCTAssertEqual(r.retries, ["ECONNRESET"])                           // the run's own record is unchanged
        let a = capture.finalize()
        let second = try a.single(.backendStarted) { $0.attempt == 2 }
        let why = a.why(second.id)
        XCTAssertEqual(why.chain.map(\.kind), [.backendRetry, .backendEnded, .backendStarted])
        XCTAssertEqual(why.end, .root(try a.single(.backendStarted) { $0.attempt == 1 }.id))
        let decision = try a.single(.backendRetry)
        XCTAssertEqual([decision.source, decision.reason?.rawValue], ["RetryingBackend", "transient"])
        XCTAssertEqual(decision.budget, 3)
        XCTAssertEqual([a.totals.backendRetries, a.totals.toolRetries, a.totals.modelRetries], [1, 0, 0])
        // The provider's tool is paired by its id, inside the attempt that ran it; the issuing response is unknown.
        let tool = try a.single(.providerToolStarted)
        XCTAssertEqual(tool.link(.partOf)?.target, second.id)
        XCTAssertEqual(a.why(tool.id).end, .unknown(.issuedBy))
        XCTAssertEqual(try a.single(.providerToolEnded).link(.endOf)?.target, tool.id)
        XCTAssertEqual(a.findings.map(\.code), [.providerLinkUnknown])
        let cost = a.cost(second.id)
        XCTAssertEqual([cost.inputTokens, cost.outputTokens], [5, 7])
        // Each attempt keeps its own usage; the failed attempt reported none, so its counts are unavailable, not zero.
        XCTAssertNil(a.cost(try a.single(.backendStarted) { $0.attempt == 1 }.id).inputTokens)
        XCTAssertFalse(String(decoding: try a.jsonData(), as: UTF8.self).contains("/private/x"))
    }

    func testSimRecordsItsScriptedRetryAndToolLikeAProvider() throws {
        let host = FakeHost(), store = DictStore()
        host.settingsValue.retry = (2, 0, 0)
        try store.set("sim", ["s": ["fail_times": 1, "fail_msg": "503 overloaded"]])
        let capture = CaptureSession(privacy: CapturePrivacy(safeNames: ["s", "sim_tool"]))
        var spec = RunSpec(prompt: "p", cwd: "/tmp")
        spec.capture = capture.scope
        XCTAssertTrue(try RetryingBackend(SimBackend(name: "s", host: host, store: store), host: host).run(spec, onSession: nil).ok)
        let a = capture.finalize()
        let second = try a.single(.backendStarted) { $0.attempt == 2 }
        XCTAssertEqual(a.why(second.id).chain.map(\.kind), [.backendRetry, .backendEnded, .backendStarted])
        let tool = try a.single(.providerToolStarted)
        XCTAssertEqual([tool.name, tool.link(.partOf)?.target.map(\.description)], ["sim_tool", second.id.description])
        XCTAssertEqual(try a.single(.providerToolEnded).link(.endOf)?.target, tool.id)      // the known link: paired by id
        XCTAssertEqual(a.why(tool.id).end, .unknown(.issuedBy))                             // the response was never exposed
        XCTAssertEqual(a.findings.map(\.code), [.providerLinkUnknown])
    }

    func testExhaustedBackendRetriesAreDeclinedAndCaptureOffRecordsNothing() throws {
        let host = FakeHost()
        host.settingsValue.retry = (1, 0, 0)
        host.lines = [#"{"type":"result","is_error":true,"result":"ECONNRESET"}"#]
        let capture = CaptureSession()
        var spec = RunSpec(prompt: "p", cwd: "/tmp")
        spec.capture = capture.scope
        _ = try RetryingBackend(ClaudeCodeBackend(name: "c", host: host), host: host).run(spec, onSession: nil)
        let a = capture.finalize()
        XCTAssertEqual(a.events(.backendRetry).map(\.effective), [.retry, .decline])
        XCTAssertEqual(a.events(.backendRetry).last?.reason, CaptureCode(rawValue: "budgetExhausted"))
        let off = CaptureSession()
        _ = try RetryingBackend(ClaudeCodeBackend(name: "c", host: host), host: host).run(RunSpec(prompt: "p", cwd: "/tmp"), onSession: nil)
        XCTAssertTrue(off.finalize().events.isEmpty)
    }

    func testTranscriptKeepsTheIssuingResponse() throws {
        let host = FakeHost()
        host.lines = jsonl([
            ["type": "assistant", "message": ["id": "m1", "content": [["type": "tool_use", "id": "c1", "name": "Read"], ["type": "tool_use", "id": "c2", "name": "Read"]]]],
            ["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "c2"], ["type": "tool_result", "tool_use_id": "c1"]]]],
            ["type": "result", "is_error": false, "result": "done", "usage": ["input_tokens": 17, "output_tokens": 3], "total_cost_usd": 0.25],
        ])
        let capture = CaptureSession()
        var spec = RunSpec(prompt: "p", cwd: "/tmp")
        spec.capture = capture.scope
        XCTAssertTrue(try RetryingBackend(ClaudeCodeBackend(name: "claude", host: host), host: host).run(spec, onSession: nil).ok)
        let a = capture.finalize()
        let response = try a.single(.providerResponded)
        let tools = a.events(.providerToolStarted)
        XCTAssertEqual(tools.map { $0.link(.issuedBy) }, [CaptureLink(.issuedBy, response.id, position: 0), CaptureLink(.issuedBy, response.id, position: 1)])
        XCTAssertEqual(a.why(tools[1].id).chain.map(\.kind), [.providerResponded, .backendStarted])
        XCTAssertTrue(a.findings.isEmpty, "\(a.findings)")
        XCTAssertTrue(a.evidence().isComplete, "\(a.evidence().gaps)")       // a finished standalone run is evidence
        let root = try a.single(.backendStarted)
        XCTAssertTrue(a.evidence(turn: root.id).isComplete)
        XCTAssertEqual(a.cost(root.id).inputTokens, 17)
        XCTAssertEqual(a.cost(root.id).costUsd, 0.25)
    }

    /// Two standalone runs in one capture: each run's findings and usage are its own, and a count Claude did not report is
    /// unavailable, not zero.
    func testStandaloneRunsKeepTheirOwnFindingsAndUsage() throws {
        let host = FakeHost()
        host.turns = [(jsonl([
            ["type": "assistant", "message": ["id": "m1", "content": [["type": "tool_use", "id": "c1", "name": "Read"]]]],
            ["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "c1"]]]],
            ["type": "result", "is_error": false, "result": "done", "usage": ["input_tokens": 17, "output_tokens": 3], "total_cost_usd": 0.25],
        ]), 0, ""), (jsonl([
            ["type": "assistant", "message": ["content": [["type": "tool_use", "id": "c2", "name": "Read"]]]],
            ["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "c2"]]]],
            ["type": "result", "is_error": false, "result": "done"],
        ]), 0, "")]
        let capture = CaptureSession(scenario: "runs")
        var spec = RunSpec(prompt: "p", cwd: "/tmp")
        spec.capture = capture.scope
        let backend = RetryingBackend(ClaudeCodeBackend(name: "claude", host: host), host: host)
        XCTAssertTrue(try backend.run(spec, onSession: nil).ok)
        let second = try backend.run(spec, onSession: nil)
        XCTAssertTrue(second.ok)
        XCTAssertEqual(second.usage, ["input": 0, "cached": 0, "output": 0])         // the stored shape is unchanged
        XCTAssertEqual(second.usageUnreported, ["input", "cached", "output"])
        let a = capture.finalize()
        let roots = a.events(.backendStarted)
        XCTAssertEqual(roots.count, 2)
        let one = try CaptureExpectations(a, scenario: "runs", turn: roots[0].id), two = try CaptureExpectations(a, scenario: "runs", turn: roots[1].id)
        try one.noFinding(.providerLinkUnknown)
        try two.finding(.providerLinkUnknown)
        XCTAssertThrowsError(try two.noFinding(.providerLinkUnknown))
        XCTAssertEqual([a.cost(roots[0].id).inputTokens, a.cost(roots[0].id).outputTokens], [17, 3])
        let unreported = a.cost(roots[1].id)
        XCTAssertEqual([unreported.inputTokens, unreported.cachedTokens, unreported.outputTokens], [nil, nil, nil])
        XCTAssertNil(unreported.costUsd)
        XCTAssertTrue(unreported.partial)
    }

    func testBackendTurnCountsReportedUsageOnce() async throws {
        struct Metered: AgentBackend {
            let name = "metered"
            func run(_ spec: RunSpec, onSession: (@Sendable (String) -> Void)?) async throws -> RunResult {
                var r = RunResult(ok: true, provider: name)
                r.usage = ["input": 17, "cached": 0, "output": 3]
                r.costUsd = 0.25
                return r
            }
        }
        let metered = CaptureSession()
        _ = try await metered.run { try await BackendAgent(name: "m", backend: Metered(), base: RunSpec(prompt: "", cwd: "/tmp")).respond(AgentInput(text: "p", thread: "t")) }
        let m = metered.finalize()
        let c = m.cost(try m.single(.turnStarted).id)
        XCTAssertEqual([c.inputTokens, c.cachedTokens, c.outputTokens], [17, 0, 3])
        XCTAssertEqual(c.costUsd, 0.25)
        // Two attempts inside the turn: the turn counts the run's total once, not the attempts again.
        let host = FakeHost()
        host.settingsValue.retry = (1, 0, 0)
        host.turns = [([#"{"type":"result","is_error":true,"result":"ECONNRESET","usage":{"input_tokens":4,"output_tokens":1},"total_cost_usd":0.01}"#], 0, ""),
                      (Self.toolTurn, 0, "")]
        let capture = CaptureSession()
        let agent = BackendAgent(name: "cli", backend: RetryingBackend(ClaudeCodeBackend(name: "claude", host: host), host: host), base: RunSpec(prompt: "", cwd: "/tmp"))
        _ = try await capture.run { try await agent.respond(AgentInput(text: "p", thread: "t")) }
        let a = capture.finalize()
        let turn = try a.single(.turnStarted)
        let t = a.cost(turn.id)
        XCTAssertEqual([t.inputTokens, t.outputTokens], [9, 8])
        XCTAssertEqual(try XCTUnwrap(t.costUsd), 0.06, accuracy: 1e-12)
        XCTAssertEqual(a.events(.backendStarted).map(\.turn), [turn.id, turn.id])  // the backend's records belong to the turn
        XCTAssertFalse(t.partial)
        // An attempt that says nothing of its tokens is missing from the total, which must not look complete.
        host.turns = [([#"{"type":"result","is_error":true,"result":"ECONNRESET"}"#], 0, ""), (Self.toolTurn, 0, "")]
        let quiet = CaptureSession()
        _ = try await quiet.run { try await agent.respond(AgentInput(text: "p", thread: "t")) }
        let q = quiet.finalize(), known = q.cost(try q.single(.turnStarted).id)
        XCTAssertEqual([known.inputTokens, known.outputTokens], [5, 7])
        XCTAssertTrue(known.partial)
        // Unreported usage stays unavailable, not zero.
        struct Silent: AgentBackend {
            let name = "silent"
            func run(_ spec: RunSpec, onSession: (@Sendable (String) -> Void)?) async throws -> RunResult { RunResult(ok: true, provider: name) }
        }
        let silent = CaptureSession()
        _ = try await silent.run { try await BackendAgent(name: "s", backend: Silent(), base: RunSpec(prompt: "", cwd: "/tmp")).respond(AgentInput(text: "p", thread: "t")) }
        let s = silent.finalize(), sc = s.cost(try s.single(.turnStarted).id)
        XCTAssertEqual([sc.inputTokens, sc.outputTokens], [nil, nil])
        XCTAssertNil(sc.costUsd)
        XCTAssertTrue(sc.partial)
    }

    /// The same work costs the same input whichever way it runs: cached tokens are part of it, as in a response over HTTP. A run
    /// keeps its own count, which is stored.
    func testCachedTokensArePartOfABackendRunsInput() throws {
        let host = FakeHost(), claude: JSON = ["input_tokens": 100, "cache_creation_input_tokens": 5, "cache_read_input_tokens": 300, "output_tokens": 20]
        let runs: [(any SyncAgentBackend, [JSON], JSON, [Int?])] = [
            (ClaudeCodeBackend(name: "claude", host: host), [["type": "result", "is_error": false, "result": "done", "usage": claude]],
             ["input": 105, "cached": 300, "output": 20], [405, 300, 20]),
            (CodexBackend(name: "codex", host: host), [["type": "item.completed", "item": ["id": "m", "type": "agent_message", "text": "done"]],
                                                       ["type": "turn.completed", "usage": ["input_tokens": 500, "cached_input_tokens": 300, "output_tokens": 20]]],
             ["input": 200, "cached": 300, "output": 20], [500, 300, 20]),
            (GeminiBackend(name: "gemini", host: host), [["type": "message", "role": "assistant", "content": "done"],
                                                         ["type": "result", "status": "success", "stats": ["input_tokens": 40, "cached": 10, "output_tokens": 6]]],
             ["input": 40, "cached": 10, "output": 6], [40, 10, 6]),
            (GeminiBackend(name: "gemini", host: host), [["type": "message", "role": "assistant", "content": "done"], ["type": "result", "status": "success"]],
             ["input": 0, "cached": 0, "output": 0], [nil, nil, nil]),
            (CodexBackend(name: "codex", host: host), [["type": "item.completed", "item": ["id": "m", "type": "agent_message", "text": "done"]], ["type": "turn.completed"]],
             ["input": 0, "cached": 0, "output": 0], [nil, nil, nil])]
        for (backend, lines, stored, counted) in runs {
            host.turns = [(jsonl(lines), 0, "")]
            let capture = CaptureSession()
            var spec = RunSpec(prompt: "p", cwd: "/tmp")
            spec.capture = capture.scope
            let r = try RetryingBackend(backend, host: host).run(spec, onSession: nil)
            XCTAssertTrue(r.ok, "\(backend.name): \(r.error)")
            XCTAssertEqual(r.usage, stored, backend.name)
            let a = capture.finalize(), cost = a.cost(try a.single(.backendStarted).id)
            XCTAssertEqual([cost.inputTokens, cost.cachedTokens, cost.outputTokens], counted, backend.name)
            XCTAssertEqual(cost.partial, counted[0] == nil, backend.name)
        }
    }

    func testABackendRunThatNeverReportedATotalIsNotFree() async throws {
        struct Gone: AgentBackend {
            let name = "gone"
            func run(_ spec: RunSpec, onSession: (@Sendable (String) -> Void)?) async throws -> RunResult { throw SwilError.runtime("the program went away") }
        }
        let capture = CaptureSession()
        do {
            _ = try await capture.run { try await BackendAgent(name: "g", backend: Gone(), base: RunSpec(prompt: "", cwd: "/tmp")).respond(AgentInput(text: "p", thread: "t")) }
            XCTFail("answered")
        } catch {}
        let a = capture.finalize(), cost = a.cost(try a.single(.turnStarted).id)
        XCTAssertEqual([cost.inputTokens, cost.cachedTokens, cost.outputTokens], [nil, nil, nil])
        XCTAssertNil(cost.costUsd)
        XCTAssertTrue(cost.partial)
    }

    func testBackendAgentMarksItsOpaqueBoundary() async throws {
        let host = FakeHost()
        host.lines = Self.toolTurn
        let agent = BackendAgent(name: "cli", backend: RetryingBackend(ClaudeCodeBackend(name: "claude", host: host), host: host),
                                 base: RunSpec(prompt: "", cwd: "/tmp"))
        let capture = CaptureSession()
        _ = try await capture.run { try await agent.respond(AgentInput(text: "p", thread: "t")) }
        let a = capture.finalize()
        let boundary = try a.single(.opaqueBoundary)
        XCTAssertEqual(try a.single(.backendStarted).link(.partOf)?.target, boundary.id)
        XCTAssertEqual(try a.single(.turnEnded).outcome, .ok)
        XCTAssertEqual(Set(a.findings.map(\.code)), [.opaqueBoundary, .providerLinkUnknown])
    }

    func testBackendAgentKeepsAFailedRunsUsageAndTheCallersOwnScope() async throws {
        struct Failing: AgentBackend {
            let name = "failing"
            func run(_ spec: RunSpec, onSession: (@Sendable (String) -> Void)?) async throws -> RunResult {
                spec.capture?.session.record(.backendStarted, turn: spec.capture?.turn, links: []) { $0.attempt = 1 }
                var r = RunResult(ok: false, provider: name)
                r.usage = ["input": 17, "cached": 0, "output": 3]
                return r
            }
        }
        let capture = CaptureSession()
        do {
            _ = try await capture.run { try await BackendAgent(name: "f", backend: Failing(), base: RunSpec(prompt: "", cwd: "/tmp")).respond(AgentInput(text: "p", thread: "t")) }
            XCTFail("a failed run must throw")
        } catch { XCTAssertEqual("\(error)", "failing run failed") }
        let a = capture.finalize(), turn = try a.single(.turnStarted), cost = a.cost(turn.id)
        XCTAssertEqual(try a.single(.turnEnded).outcome, .failed)
        XCTAssertEqual([cost.inputTokens, cost.outputTokens], [17, 3])          // a failed run spent tokens too
        XCTAssertEqual(try a.single(.backendStarted).turn, turn.id)
        // Outside a captured turn, a scope the caller put in the base specification still reaches the backend.
        let own = CaptureSession()
        var base = RunSpec(prompt: "", cwd: "/tmp")
        base.capture = own.scope
        _ = try? await BackendAgent(name: "f", backend: Failing(), base: base).respond(AgentInput(text: "p", thread: "t"))
        let o = own.finalize()
        XCTAssertEqual(o.events(.backendStarted).count, 1)
        XCTAssertEqual(o.events(.turnStarted).count, 0)
    }
}
