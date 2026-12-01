// The shared build-log fixture under capture: respond and stream, async tools in the task group and synchronous tools on a
// concurrent queue, capture on and off, a live inspection while A's second attempt is held, and the regression that a budget
// of one must fail. Oracles independent of the capture: the stub's own entry counts, MockLLM.requests and the provider ids.
@testable import Examples
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainAgents
import XCTest

/// What the fixture must show; each broken expectation is one line naming the constraint, the observation and the ids.
func buildLogViolations(_ a: CaptureArtifact) -> [String] {
    var out: [String] = []
    func expect(_ ok: Bool, _ line: @autoclosure () -> String) { if !ok { out.append(line()) } }
    let t = a.totals
    expect(t.modelResponses == 2, "model responses: expected 2, observed \(t.modelResponses)")
    expect(t.toolRequests == 2, "tool requests: expected 2, observed \(t.toolRequests)")
    expect(t.toolExecutions == 3, "tool executions: expected 3, observed \(t.toolExecutions)")
    expect(t.toolRetries == 1, "tool retries: expected 1, observed \(t.toolRetries)")
    expect(t.toolResults == 2, "model-facing tool results: expected 2, observed \(t.toolResults)")
    guard let first = try? a.single(.modelResponded, where: { $0.step == 1 }),
          let reqA = try? a.toolRequest(issuedBy: first.id, position: 0), let reqB = try? a.toolRequest(issuedBy: first.id, position: 1) else {
        return out + ["requests A and B: not found under the first response"]
    }
    let execA = a.executions(of: reqA.id), execB = a.executions(of: reqB.id)
    expect(execA.count == 2, "executions of request A (\(reqA.id)): expected 2, observed \(execA.count) \(execA.map(\.id))")
    expect(execB.count == 1, "executions of request B (\(reqB.id)): expected 1, observed \(execB.count) \(execB.map(\.id))")
    guard execA.count == 2 else { return out }
    let why = a.why(execA[1].id)
    let expected: [(CaptureRelation, CaptureKind)] = [(.enabledBy, .toolRetry), (.decidedAfter, .toolEnded), (.endOf, .toolStarted),
                                                      (.attemptOf, .toolRequested), (.issuedBy, .modelResponded), (.respondsTo, .modelRequested),
                                                      (.partOf, .turnStarted)]
    expect(why.chain.map(\.via) == expected.map(\.0) && why.chain.map(\.kind) == expected.map(\.1), "why(\(execA[1].id)): expected the retry chain, observed \(why)")
    expect(why.chain.count == 7 && why.chain[2].event == execA[0].id && why.chain[3].event == reqA.id && why.chain[4].event == first.id,
           "why(\(execA[1].id)) passes through A#1 \(execA[0].id), A \(reqA.id) and \(first.id): observed \(why)")
    if case .root = why.end {} else { out.append("why(\(execA[1].id)) ends at \(why.end), expected a root") }
    if let decision = why.chain.first.flatMap({ a.event($0.event) }) {
        expect(decision.source == "ToolRetryPolicy" && decision.attempt == 1 && decision.budget == 2 && decision.effective == .retry
               && decision.reason == CaptureCode(rawValue: "eligible"), "retry decision \(decision.id): \(String(describing: decision))")
    }
    let bEvents = Set([reqB.id] + execB.map(\.id) + [a.result(of: reqB.id)?.id].compactMap { $0 })
    expect(bEvents.isDisjoint(with: why.ancestry), "B \(bEvents.sorted()) appears in the ancestry of A#2 \(why.ancestry)")
    guard let resA = a.result(of: reqA.id), let resB = a.result(of: reqB.id), let second = try? a.single(.modelRequested, where: { $0.step == 2 }),
          let answer = try? a.single(.modelResponded, where: { $0.step == 2 }) else { return out + ["results or the second model call: not found"] }
    let after = a.successors(of: execA[1].id)
    expect([resA.id, second.id, answer.id].allSatisfy(after.contains), "successors of \(execA[1].id): expected \(resA.id), \(second.id), \(answer.id); observed \(after)")
    expect(!after.contains(resB.id), "B's result \(resB.id) is a successor of A#2")
    let consumed = second.links.filter { $0.relation == .consumes }
    expect(consumed.map(\.target) == [resA.id, resB.id] && consumed.map(\.position) == [0, 1] && consumed.allSatisfy { $0.disposition == nil },
           "\(second.id) consumes: expected [\(resA.id)@0, \(resB.id)@1], observed \(consumed)")
    expect(reqB.link(.issuedBy)?.target == first.id && a.consumers(of: resB.id) == [second.id], "B shares the issuing response and the consuming call")
    let findings = a.findings
    expect(findings.isEmpty, "findings: expected none, observed \(findings.map(\.description))")
    let bEnd = a.events(.toolEnded).first { $0.link(.endOf)?.target == execB[0].id }, aEnd = a.events(.toolEnded).first { $0.link(.endOf)?.target == execA[0].id }
    expect((bEnd?.id ?? 0) < (aEnd?.id ?? 0), "B finished (\(bEnd?.id.description ?? "-")) before A#1 failed (\(aEnd?.id.description ?? "-"))")
    return out
}

final class CaptureFixtureTests: XCTestCase {
    /// Runs the fixture under a fresh capture and checks every oracle shared by the variants.
    func runFixture(stream: Bool = false, sync: Bool = false, file: StaticString = #filePath, line: UInt = #line) async throws -> CaptureArtifact {
        let f = BuildLogFixture(sync: sync)
        defer { f.release() }
        let capture = CaptureSession(scenario: "build-log", privacy: BuildLogFixture.privacy)
        let text: String
        if stream {
            var done: AgentOutput?
            for try await e in capture.bind({ f.agent.stream(f.input) }) { if case .done(let o) = e { done = o } }
            text = try XCTUnwrap(done).text
        } else { text = try await capture.run { try await f.agent.respond(f.input) }.text }
        XCTAssertEqual(text, "CompileSwift recovered after one retry; Ld linked.", file: file, line: line)
        let a = capture.finalize()
        XCTAssertEqual(buildLogViolations(a), [], file: file, line: line)
        XCTAssertEqual([f.counts["CompileSwift"], f.counts["Ld"]], [2, 1], "per-input entries", file: file, line: line)
        XCTAssertEqual(f.counts.peak, 2, "both first attempts in flight at once", file: file, line: line)
        let sent = await f.model.requests
        XCTAssertEqual(sent.count, 2, file: file, line: line)
        let tools = sent[1].messages.filter { $0.role == .tool }
        XCTAssertEqual(tools.map(\.toolCallId), ["toolu_A", "toolu_B"], file: file, line: line)
        XCTAssertEqual(tools.map { ToolAgent.text($0) }, ["OK: CompileSwift: 0 errors", "OK: Ld: linked"], file: file, line: line)
        let first = try a.single(.modelResponded) { $0.step == 1 }
        XCTAssertEqual(try [0, 1].map { try a.toolRequest(issuedBy: first.id, position: $0).providerId }, ["toolu_A", "toolu_B"], file: file, line: line)
        // Each result's consumers are exactly the model requests that carried it.
        for (i, call) in ["toolu_A", "toolu_B"].enumerated() {
            let result = try XCTUnwrap(a.result(of: try a.toolRequest(issuedBy: first.id, position: i).id), file: file, line: line)
            let carried = sent.filter { $0.messages.contains { $0.role == .tool && $0.toolCallId == call } }.count
            XCTAssertEqual(a.consumers(of: result.id).count, carried, call, file: file, line: line)
        }
        return a
    }

    func testRespondExplainsTheRetry() async throws {
        let a = try await runFixture()
        // Reordering the timeline gives the same answers.
        var shuffled = a
        shuffled.events.shuffle()
        let a2 = a.executions(of: try a.toolRequest(issuedBy: try a.single(.modelResponded) { $0.step == 1 }.id, position: 0).id)[1].id
        XCTAssertEqual(shuffled.why(a2), a.why(a2))
        XCTAssertEqual(shuffled.successors(of: a2), a.successors(of: a2))
        XCTAssertEqual(shuffled.totals, a.totals)
        XCTAssertEqual(buildLogViolations(shuffled), [])
        // The saved file answers the same questions.
        let saved = try CaptureArtifact.decode(a.jsonData())
        XCTAssertEqual(saved, a)
        XCTAssertEqual(saved.why(a2), a.why(a2))
        XCTAssertEqual(try CaptureArtifact.decode(jsonl: a.jsonl()), a)
        XCTAssertEqual(saved.formatVersion, 1)
        XCTAssertFalse(saved.open)
        XCTAssertTrue(saved.evidence().isComplete)
    }

    func testStreamExplainsTheRetryWithoutDoubleCounting() async throws {
        let a = try await runFixture(stream: true)
        XCTAssertEqual(a.cost(try a.single(.turnStarted).id).responses, 2)  // streamed fragments are provisional, never counted
    }

    func testSyncToolsOnAConcurrentQueueExplainTheRetry() async throws {
        _ = try await runFixture(sync: true)
    }

    func testCostBelongsToEachResponse() async throws {
        let a = try await runFixture()
        let first = try a.single(.modelResponded) { $0.step == 1 }
        let c = a.cost(first.id)
        XCTAssertEqual([c.inputTokens, c.cachedTokens, c.outputTokens], [120, 20, 30])
        XCTAssertEqual(try XCTUnwrap(c.costUsd), 0.0012, accuracy: 1e-12)
        XCTAssertEqual(c.costSources, [.provider])
        XCTAssertFalse(c.partial)
        let turn = a.cost(try a.single(.turnStarted).id)
        XCTAssertEqual([turn.responses, turn.inputTokens, turn.cachedTokens, turn.outputTokens], [2, 240, 40, 60])
        XCTAssertEqual(try XCTUnwrap(turn.costUsd), 0.0024, accuracy: 1e-12)
        XCTAssertNotNil(turn.elapsedNs)
        XCTAssertFalse(turn.partial)
        let reqA = try a.toolRequest(issuedBy: first.id, position: 0)
        XCTAssertEqual(a.cost(reqA.id).executions, 2)
        XCTAssertNil(a.cost(reqA.id).inputTokens)                           // a request's tokens belong to its response
    }

    func testNothingPrivateLeavesTheCapture() async throws {
        let f = BuildLogFixture(maxAttempts: 1)                              // A's error, path and thread all carry the sentinel
        let capture = CaptureSession(scenario: "build-log", privacy: BuildLogFixture.privacy)
        _ = try await capture.run { try await f.agent.respond(f.input) }
        let a = capture.finalize()
        let sent = await f.model.requests
        XCTAssertTrue(ToolAgent.text(sent[1].messages.first { $0.role == .tool }!).contains(BuildLogFixture.sentinel), "the oracle reaches the model")
        let exports = [String(decoding: try a.jsonData(), as: UTF8.self), try a.jsonl(), a.findings.map(\.description).joined(),
                       a.events.map { a.why($0.id).description }.joined(), buildLogViolations(a).joined()]
        for (i, text) in exports.enumerated() { XCTAssertFalse(text.contains(BuildLogFixture.sentinel), "export \(i) leaks the sentinel") }
        // Without declared names everything is an alias.
        let g = BuildLogFixture()
        let plain = CaptureSession()
        _ = try await plain.run { try await g.agent.respond(g.input) }
        let json = String(decoding: try plain.finalize().jsonData(), as: UTF8.self)
        for word in ["builder", "read_build_log", "mock:model", "toolu_A", BuildLogFixture.sentinel] { XCTAssertFalse(json.contains(word), word) }
        XCTAssertTrue(json.contains("tool#1") && json.contains("agent#1") && json.contains("call#1") && json.contains("thread#1"))
    }

    func testCaptureOnAndOffBehaveTheSame() async throws {
        func run(captured: Bool) async throws -> ([String], [Int]) {
            let f = BuildLogFixture()
            if captured { _ = try await CaptureSession().run { try await f.agent.respond(f.input) } } else { _ = try await f.agent.respond(f.input) }
            let requests = await f.model.requests
            let shape = requests.flatMap { $0.messages.map { "\($0.role)|\($0.toolCallId ?? "")|\(ToolAgent.text($0))|\($0.toolCalls.map(\.id))" } }
            return (shape, [f.counts["CompileSwift"], f.counts["Ld"]])
        }
        let off = try await run(captured: false), on = try await run(captured: true)
        XCTAssertEqual(off.0, on.0)
        XCTAssertEqual(off.1, [2, 1])
        XCTAssertEqual(on.1, [2, 1])
    }

    /// The same checks with A's budget at one: the missing retry is reported with its ids, and the model reads the unchanged FAIL.
    func testBudgetOfOneIsCaught() async throws {
        let f = BuildLogFixture(maxAttempts: 1)
        let capture = CaptureSession(privacy: BuildLogFixture.privacy)
        _ = try await capture.run { try await f.agent.respond(f.input) }
        let a = capture.finalize()
        let problems = buildLogViolations(a)
        XCTAssertTrue(problems.contains { $0.hasPrefix("executions of request A (") && $0.contains("expected 2, observed 1") }, "\(problems)")
        XCTAssertEqual(Set(a.findings.map(\.code)), [.toolFailed, .toolRetryExhausted])
        let exhausted = try a.single(.toolRetry)
        XCTAssertEqual([exhausted.effective, exhausted.reason], [.decline, CaptureCode(rawValue: "budgetExhausted")])
        XCTAssertEqual(exhausted.budget, 1)
        let sent = await f.model.requests
        XCTAssertEqual(ToolAgent.text(sent[1].messages.first { $0.role == .tool }!), "FAIL: log busy: \(BuildLogFixture.path("CompileSwift"))")
        XCTAssertEqual(f.counts["CompileSwift"], 1)
    }

    /// An afterLLM middleware that changes only B leaves A's provenance alone: A is still issued by the provider's response.
    func testRewritingOnlyBKeepsAIssuedByTheProvider() async throws {
        let f = BuildLogFixture(rewriteB: true)
        let capture = CaptureSession(scenario: "build-log", privacy: BuildLogFixture.privacy)
        _ = try await capture.run { try await f.agent.respond(f.input) }
        let a = capture.finalize()
        let first = try a.single(.modelResponded) { $0.step == 1 }
        let reqA = try a.toolRequest(issuedBy: first.id, position: 0)
        XCTAssertEqual(reqA.origin, .provider)
        XCTAssertNil(reqA.link(.providerCall))
        let transform = try a.single(.completionTransformed)
        let reqB = try a.toolRequest(issuedBy: transform.id, position: 1)
        XCTAssertEqual(reqB.origin, .transformed)
        XCTAssertEqual(reqB.link(.providerCall)?.target, nil)
        let why = a.why(a.executions(of: reqA.id)[1].id)
        XCTAssertEqual(why.chain.map(\.kind), [.toolRetry, .toolEnded, .toolStarted, .toolRequested, .modelResponded, .modelRequested, .turnStarted])
        XCTAssertEqual(why.chain[4].event, first.id)
        XCTAssertFalse(why.ancestry.contains(transform.id))
        XCTAssertEqual([f.counts["CompileSwift"], f.counts["Ld"]], [2, 1])
        XCTAssertEqual(a.findings.map(\.code), [.providerLinkUnknown])
        XCTAssertEqual(a.findings.first?.subject, reqB.id)
    }

    /// Two middlewares change one response: the first only its text, the second only B. A keeps the provider as its issuer, and
    /// B names the second middleware's transformation, which transforms the first's.
    func testEachRequestNamesTheMiddlewareThatChangedIt() async throws {
        let f = BuildLogFixture(rewriteB: true, narrate: true)
        defer { f.release() }
        let capture = CaptureSession(scenario: "build-log", privacy: BuildLogFixture.privacy)
        _ = try await capture.run { try await f.agent.respond(f.input) }
        let a = capture.finalize()
        let first = try a.single(.modelResponded) { $0.step == 1 }
        let transforms = a.events(.completionTransformed)
        XCTAssertEqual(transforms.map(\.source), ["NarrateCalls", "VerboseLd"])
        XCTAssertEqual(transforms.map { $0.link(.transforms)?.target }, [first.id, transforms[0].id])
        let reqA = try a.toolRequest(issuedBy: first.id, position: 0)
        XCTAssertEqual(reqA.origin, .provider)
        let reqB = try a.toolRequest(issuedBy: transforms[1].id, position: 1)
        XCTAssertEqual(reqB.origin, .transformed)
        let whyB = a.why(reqB.id)
        XCTAssertEqual(whyB.chain.first?.event, transforms[1].id)          // B was changed by VerboseLd, not NarrateCalls
        XCTAssertEqual(whyB.chain.first?.via, .issuedBy)
        let expect = try CaptureExpectations(a, scenario: "build-log")
        XCTAssertEqual(try expect.toolRequest(step: 1, position: 1).id, reqB.id)
        XCTAssertEqual(try expect.toolRequest(step: 1, position: 0).id, reqA.id)
        try expect.executions(of: reqA, 2)
        try expect.executions(of: reqB, 1)
        XCTAssertEqual([f.counts["CompileSwift"], f.counts["Ld"]], [2, 1])
    }

    func testSelectingByToolNameIsAmbiguous() async throws {
        let a = try await runFixture()
        XCTAssertThrowsError(try a.toolRequest(named: "read_build_log")) { XCTAssertEqual($0 as? CaptureQueryError, .ambiguous(2)) }
        let joinedOnName = a.events(.toolStarted).filter { $0.name == "read_build_log" }.count
        XCTAssertEqual(joinedOnName, 3)                                     // 3 ≠ the 2 executions of request A
        XCTAssertThrowsError(try a.single(.toolBlocked)) { XCTAssertEqual($0 as? CaptureQueryError, .noMatch(.toolBlocked)) }
    }

    func testLiveQueriesMatchTheExportedFile() async throws {
        let f = BuildLogFixture(holdSecondAttempt: true)
        let capture = CaptureSession(scenario: "build-log", privacy: BuildLogFixture.privacy)
        let turn = Task { try await capture.run { try await f.agent.respond(f.input) } }
        var held: CaptureEvent?
        let end = ContinuousClock.now + .seconds(5)
        while held == nil, ContinuousClock.now < end {
            held = capture.snapshot().events(.toolStarted).first { $0.attempt == 2 }
            if held == nil { try await Task.sleep(for: .milliseconds(2)) }
        }
        let a2 = try XCTUnwrap(held, "A's second attempt never started")
        XCTAssertTrue(capture.isActive)
        let snapshot = capture.snapshot()
        XCTAssertTrue(snapshot.open)
        XCTAssertEqual(snapshot.evidence().gaps, ["open", "unended"])
        let liveWhy = capture.why(a2.id), liveCost = capture.cost(a2.id)
        XCTAssertEqual(liveWhy.chain.first?.kind, .toolRetry)
        XCTAssertNil(liveCost.elapsedNs)                                     // still running
        f.hold.open()
        _ = try await turn.value
        let saved = try CaptureArtifact.decode(capture.finalize().jsonData())
        XCTAssertFalse(capture.isActive)
        XCTAssertEqual(saved.why(a2.id), liveWhy)
        XCTAssertNotNil(saved.cost(a2.id).elapsedNs)
        XCTAssertEqual(buildLogViolations(saved), [])
        XCTAssertEqual(capture.finalize(), capture.finalize())                // finalized once
    }
}
