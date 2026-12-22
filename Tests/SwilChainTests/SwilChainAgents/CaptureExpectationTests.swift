// The capture as a regression test: CaptureExpectations over the decoded build-log artifact. The named test
// testBuildLogRunMeetsItsExpectations is the one the regression check runs with BuildLogFixture.attemptBudget set to 1; its
// assertions name A's retry and A's success, and use literal counts, never the fixture's budget. Oracles independent of the
// capture: the stub's own entry counts and peak overlap, and the tool messages MockLLM received. No assertion depends on a
// generated id or a time.
@testable import Examples
import SwilChainAgents
import SwilChainCore
import XCTest

final class CaptureExpectationTests: XCTestCase {
    /// Runs one check and reports its failure without stopping the test, so every broken expectation is listed.
    func check(_ name: String, file: StaticString = #filePath, line: UInt = #line, _ body: () throws -> Void) {
        do { try body() } catch { XCTFail("\(name): \(error)", file: file, line: line) }
    }

    /// Captures one fixture run and returns the artifact as read back from its JSON file.
    func capture(_ f: BuildLogFixture, privacy: CapturePrivacy = BuildLogFixture.privacy) async throws -> CaptureArtifact {
        defer { f.release() }
        let session = CaptureSession(scenario: "build-log", privacy: privacy)
        _ = try await session.run { try await f.agent.respond(f.input) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("build-log-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try session.finalize().jsonData().write(to: url)
        return try CaptureArtifact.decode(Data(contentsOf: url))
    }

    func testBuildLogRunMeetsItsExpectations() async throws {
        let f = BuildLogFixture()
        let saved = try await capture(f)
        let expect = try CaptureExpectations(saved, scenario: "build-log")
        let a = try expect.toolRequest(step: 1, position: 0), b = try expect.toolRequest(step: 1, position: 1)
        check("A retried once") { try expect.executions(of: a, 2) }
        check("A within two attempts") { try expect.retryBudget(of: a, maxAttempts: 2) }
        check("A succeeded") { try expect.result(of: a, .ok) }
        check("B ran once") { try expect.executions(of: b, 1) }
        check("B succeeded") { try expect.result(of: b, .ok) }
        check("no failed tool") { try expect.noFinding(.toolFailed) }
        check("no exhausted retry") { try expect.noFinding(.toolRetryExhausted) }
        // A's second attempt was enabled by the retry decision taken after A's first attempt.
        if let second = saved.executions(of: a.id).dropFirst().first {
            let why = saved.why(second.id)
            XCTAssertEqual(why.chain.prefix(4).map(\.kind), [.toolRetry, .toolEnded, .toolStarted, .toolRequested])
            XCTAssertEqual(why.chain.dropFirst(3).first?.event, a.id)
        }
        // Independent oracles: what the stub saw and what the model received.
        XCTAssertEqual([f.counts["CompileSwift"], f.counts["Ld"]], [2, 1], "entries per stub input")
        XCTAssertEqual(f.counts.peak, 2, "both first attempts were in flight at once")
        let sent = await f.model.requests
        XCTAssertEqual(sent.count, 2)
        let delivered = sent[1].messages.filter { $0.role == .tool }
        XCTAssertEqual(delivered.map(\.toolCallId), ["toolu_A", "toolu_B"])
        XCTAssertEqual(delivered.map { $0.content.map { if case .text(let t) = $0 { t } else { "" } }.joined() }, ["OK: CompileSwift: 0 errors", "OK: Ld: linked"])
        // The artifact says the same: the second model request consumes A's then B's result, from the requests with those ids.
        let second = try saved.single(.modelRequested) { $0.step == 2 && $0.turn == expect.turn }
        let consumed = second.links.filter { $0.relation == .consumes && $0.disposition == nil }.sorted { ($0.position ?? 0) < ($1.position ?? 0) }
        let callIds = consumed.compactMap { link in link.target.flatMap(saved.event)?.link(.about)?.target.flatMap(saved.event)?.providerId }
        XCTAssertEqual(callIds, delivered.compactMap(\.toolCallId))
    }

    func testFailuresNameTheConstraintCountIdsAndPath() async throws {
        let saved = try await capture(BuildLogFixture(maxAttempts: 1))
        let expect = try CaptureExpectations(saved, scenario: "build-log")
        let a = try expect.toolRequest(step: 1, position: 0)
        let first = try XCTUnwrap(saved.executions(of: a.id).first)
        func failure(_ body: () throws -> Void) -> CaptureExpectationFailed? {
            do { try body(); return nil } catch { return error as? CaptureExpectationFailed }
        }
        let missingRetry = try XCTUnwrap(failure { try expect.executions(of: a, 2) })
        XCTAssertEqual(missingRetry.reason, .violated)
        XCTAssertEqual(missingRetry.observedCount, 1)
        XCTAssertEqual(missingRetry.events, [first.id])
        XCTAssertEqual(missingRetry.path?.chain.map(\.kind), [.toolRequested, .modelResponded, .modelRequested, .turnStarted])
        XCTAssertEqual(missingRetry.description.components(separatedBy: "\n").map { $0.components(separatedBy: ":").first! },
                       ["expectation violated", "  observed", "  path"])
        let budget = try XCTUnwrap(failure { try expect.retryBudget(of: a, maxAttempts: 2) })
        XCTAssertTrue(budget.observed.hasSuffix("decided under budget 1"), budget.observed)
        XCTAssertEqual(failure { try expect.result(of: a, .ok) }?.observed, "failed (retryable)")
        XCTAssertNil(failure { try expect.finding(.toolRetryExhausted) })
        XCTAssertEqual(failure { try expect.noFinding(.toolFailed) }?.events, [try XCTUnwrap(saved.result(of: a.id)).id])
        XCTAssertNil(failure { try expect.retryBudget(of: a, maxAttempts: 1) })
        XCTAssertEqual(failure { try expect.blocked(a) }?.reason, .violated)
    }

    /// A run whose second request a call-stage guardrail blocks.
    func blockedRun(limits: CaptureLimits = CaptureLimits()) async throws -> CaptureArtifact {
        let guardrail = FunctionGuardrail("policy") { check, _ in
            if case .toolCall(let c) = check, c.arguments["step"].s == "Ld" { return .block("not now") }
            return .allow
        }
        let tool = FunctionTool(name: "read_build_log", desc: "read", params: [ToolParam(name: "step", type: "string")]) { _ in "OK" }
        let model = MockLLM([.toolCalls([ToolCall(id: "A", name: "read_build_log", arguments: ["step": "CompileSwift"]),
                                         ToolCall(id: "B", name: "read_build_log", arguments: ["step": "Ld"])]), .text("done")])
        let session = CaptureSession(scenario: "blocked", limits: limits)
        _ = try await session.run { try await ToolAgent(name: "a", llm: model, tools: [tool], guardrails: [guardrail]).respond(AgentInput(text: "go", thread: "t")) }
        return try CaptureArtifact.decode(session.finalize().jsonData())
    }

    /// A block removed from the saved file, or dropped by the capture's own limit, is insufficient evidence, never a pass or a
    /// violation.
    func testAMissingBlockIsInsufficientEvidence() async throws {
        func reason(_ body: () throws -> Void) -> CaptureExpectationFailed.Reason? {
            do { try body(); return nil } catch { return (error as? CaptureExpectationFailed)?.reason }
        }
        let full = try await blockedRun()
        var edited = full
        edited.events.removeAll { $0.kind == .toolBlocked }
        let tampered = try CaptureExpectations(CaptureArtifact.decode(edited.jsonData()), scenario: "blocked")
        let b = try tampered.toolRequest(step: 1, position: 1)
        XCTAssertEqual(tampered.gaps, ["missing"])
        XCTAssertEqual(reason { try tampered.noFinding(.toolBlocked) }, .insufficientEvidence)
        XCTAssertEqual(reason { try tampered.blocked(b) }, .insufficientEvidence)
        XCTAssertEqual(reason { try tampered.noFinding(.captureIncomplete) }, .violated)
        // Dropped by the recorder: both requests are kept, the block and what follows are not. Requests are recorded before any
        // tool runs; the two calls then run at the same time, so a later cut could fall on either side of the block.
        let kept = try XCTUnwrap(full.events.lastIndex { $0.kind == .toolRequested }) + 1
        let cut = try CaptureExpectations(await blockedRun(limits: CaptureLimits(maxEvents: kept)), scenario: "blocked")
        let cutB = try cut.toolRequest(step: 1, position: 1)
        XCTAssertTrue(cut.artifact.events(.toolBlocked).isEmpty)
        XCTAssertEqual(reason { try cut.blocked(cutB) }, .insufficientEvidence)
        XCTAssertEqual(reason { try cut.noFinding(.toolBlocked) }, .insufficientEvidence)
    }

    func testBlockedRequestHasZeroExecutions() async throws {
        let guardrail = FunctionGuardrail("policy") { check, _ in
            if case .toolCall(let c) = check, c.arguments["step"].s == "Ld" { return .block("not now") }
            return .allow
        }
        let tool = FunctionTool(name: "read_build_log", desc: "read", params: [ToolParam(name: "step", type: "string")]) { _ in "OK" }
        let model = MockLLM([.toolCalls([ToolCall(id: "A", name: "read_build_log", arguments: ["step": "CompileSwift"]),
                                         ToolCall(id: "B", name: "read_build_log", arguments: ["step": "Ld"])]), .text("done")])
        let session = CaptureSession(scenario: "blocked")
        _ = try await session.run { try await ToolAgent(name: "a", llm: model, tools: [tool], guardrails: [guardrail]).respond(AgentInput(text: "go", thread: "t")) }
        let expect = try CaptureExpectations(CaptureArtifact.decode(session.finalize().jsonData()), scenario: "blocked")
        let a = try expect.toolRequest(step: 1, position: 0), b = try expect.toolRequest(step: 1, position: 1)
        try expect.blocked(b)
        try expect.result(of: b, .blocked)
        try expect.finding(.toolBlocked)
        try expect.executions(of: a, 1)
        XCTAssertThrowsError(try expect.blocked(a))
    }

    func testChecksNeverPassVacuously() async throws {
        func reason(_ body: () throws -> Void) -> CaptureExpectationFailed.Reason? {
            do { try body(); return nil } catch { return (error as? CaptureExpectationFailed)?.reason }
        }
        // Empty: nothing was captured.
        XCTAssertEqual(reason { _ = try CaptureExpectations(CaptureSession(scenario: "build-log").finalize(), scenario: "build-log") }, .insufficientEvidence)
        // Wrong run: another scenario, or the same label on a run without the selected structure, or a request from another capture.
        let good = try await capture(BuildLogFixture())
        XCTAssertEqual(reason { _ = try CaptureExpectations(good, scenario: "deploy") }, .notApplicable)
        let other = CaptureSession(scenario: "build-log")
        _ = try await other.run { try await ToolAgent(name: "a", llm: MockLLM([.text("nothing to read")])).respond(AgentInput(text: "go", thread: "t")) }
        let otherExpect = try CaptureExpectations(other.finalize(), scenario: "build-log")
        XCTAssertEqual(reason { _ = try otherExpect.toolRequest(step: 1, position: 0) }, .notApplicable)
        let foreign = try CaptureExpectations(good, scenario: "build-log").toolRequest(step: 1, position: 0)
        XCTAssertEqual(reason { try otherExpect.executions(of: foreign, 0) }, .notApplicable)
        // Truncated by the capture's limits: absences and counts are insufficient evidence, never a pass.
        let f = BuildLogFixture()
        defer { f.release() }
        let small = CaptureSession(scenario: "build-log", privacy: BuildLogFixture.privacy, limits: CaptureLimits(maxEvents: 8))
        _ = try await small.run { try await f.agent.respond(f.input) }
        let cut = try CaptureExpectations(small.finalize(), scenario: "build-log")
        let a = try cut.toolRequest(step: 1, position: 0)
        XCTAssertEqual(cut.gaps, ["unended", "dropped"])
        XCTAssertEqual(reason { try cut.noFinding(.toolFailed) }, .insufficientEvidence)
        XCTAssertEqual(reason { try cut.noFinding(.captureIncomplete) }, .violated)
        XCTAssertEqual(reason { try cut.executions(of: a, 2) }, .insufficientEvidence)
        XCTAssertEqual(reason { try cut.retryBudget(of: a, maxAttempts: 2) }, .insufficientEvidence)
        XCTAssertEqual(reason { try cut.result(of: a, .ok) }, .insufficientEvidence)
        // Truncated file: a JSON Lines export that lost its last lines does not decode.
        let lines = try good.jsonl().split(separator: "\n")
        XCTAssertThrowsError(try CaptureArtifact.decode(jsonl: lines.dropLast(3).joined(separator: "\n"))) {
            XCTAssertEqual($0 as? CaptureArtifact.DecodingError, .truncated(expected: lines.count - 1, found: lines.count - 4))
        }
    }

    /// A query that joins on the tool name instead of the request's structure gets the wrong answer, and the checks catch it.
    func testJoiningOnToolNameWouldFail() async throws {
        let saved = try await capture(BuildLogFixture())
        let expect = try CaptureExpectations(saved, scenario: "build-log")
        let a = try expect.toolRequest(step: 1, position: 0)
        let joinedOnName = saved.events(.toolStarted).filter { $0.name == "read_build_log" }.count
        XCTAssertEqual(joinedOnName, 3)                                     // A's two attempts and B's one
        XCTAssertThrowsError(try expect.executions(of: a, joinedOnName)) {
            XCTAssertEqual(($0 as? CaptureExpectationFailed)?.observedCount, 2)
        }
        XCTAssertThrowsError(try saved.toolRequest(named: "read_build_log")) { XCTAssertEqual($0 as? CaptureQueryError, .ambiguous(2)) }
    }

    func testDefaultExportAndFailuresHoldNoSentinel() async throws {
        let saved = try await capture(BuildLogFixture(maxAttempts: 1), privacy: CapturePrivacy())
        let expect = try CaptureExpectations(saved, scenario: "build-log")
        let a = try expect.toolRequest(step: 1, position: 0)
        var failures: [String] = []
        for body in [{ try expect.executions(of: a, 2) }, { try expect.retryBudget(of: a, maxAttempts: 2) }, { try expect.result(of: a, .ok) },
                     { try expect.noFinding(.toolFailed) }, { try expect.blocked(a) }] as [() throws -> Void] {
            do { try body() } catch { failures.append("\(error)") }
        }
        XCTAssertEqual(failures.count, 5)
        let exports = [String(decoding: try saved.jsonData(), as: UTF8.self), try saved.jsonl(), failures.joined(),
                       saved.findings.map(\.description).joined(), saved.events.map { saved.why($0.id).description }.joined()]
        for (i, text) in exports.enumerated() { XCTAssertFalse(text.contains(BuildLogFixture.sentinel), "export \(i) leaks the sentinel") }
    }
}
