// Capture and tool retry beyond the shared fixture: retry eligibility and exhaustion, model retry, a later response's fresh
// request, call blocks versus result guardrails, transformed completions and requests, cancellation at each point, nested and
// opaque turns, overlapping captures, unavailable usage, unfamiliar formats and limits.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainAgents
import XCTest

/// A read-only async tool whose answer `body` decides; it counts its entries.
private struct Probe: Tool {
    let name: String
    let readOnly: Bool
    let entries = Locked(0)
    let body: @Sendable (Int) async throws -> String
    init(_ name: String = "probe", readOnly: Bool = true, _ body: @escaping @Sendable (Int) async throws -> String) {
        self.name = name
        self.readOnly = readOnly
        self.body = body
    }
    var description: String { "probe" }
    var params: [ToolParam] { [ToolParam(name: "q", type: "string")] }
    var inputSchema: JSONSchema { .object(params) }
    var hints: ToolHints { ToolHints(readOnly: readOnly) }
    func call(_ args: JSON) async throws -> String {
        var n = 0
        entries.withValue { $0 += 1; n = $0 }
        return try await body(n)
    }
}

private func toolText(_ r: CompletionRequest) -> [String] { r.messages.filter { $0.role == .tool }.map { ToolAgent.text($0) } }

/// Polls a capture until `match` holds, for up to 5 seconds.
private func waitFor(_ capture: CaptureSession, _ match: (CaptureArtifact) -> Bool) async throws {
    let end = ContinuousClock.now + .seconds(5)
    while !match(capture.snapshot()) {
        guard ContinuousClock.now < end else { throw FixtureWaitTimeout() }
        try await Task.sleep(for: .milliseconds(2))
    }
}
private struct FixtureWaitTimeout: Error {}

final class CaptureBehaviourTests: XCTestCase {
    let input = AgentInput(text: "go", thread: "t")

    func testExhaustedRetryKeepsTheFailAnswerWithAndWithoutCapture() async throws {
        for captured in [false, true] {
            let tool = Probe { _ in throw RetryableToolError("log busy") }
            let model = MockLLM([.toolCall("probe", ["q": "x"]), .text("done")])
            let agent = ToolAgent(name: "a", llm: model, tools: [tool], middleware: [ToolRetryPolicy(tools: ["probe"], maxAttempts: 2)])
            let capture = CaptureSession()
            if captured { _ = try await capture.run { try await agent.respond(input) } } else { _ = try await agent.respond(input) }
            XCTAssertEqual(tool.entries.v, 2)
            let sent = await model.requests
            XCTAssertEqual(toolText(sent[1]), ["FAIL: log busy"])
            guard captured else { continue }
            let a = capture.finalize()
            let decisions = a.events(.toolRetry)
            XCTAssertEqual(decisions.map(\.effective), [.retry, .decline])
            XCTAssertEqual(decisions.last?.reason, CaptureCode(rawValue: "budgetExhausted"))
            XCTAssertEqual(decisions.last?.budget, 2)
            XCTAssertEqual(Set(a.findings.map(\.code)), [.toolFailed, .toolRetryExhausted])
            let failed = try XCTUnwrap(a.findings.first { $0.code == .toolFailed })
            XCTAssertEqual(failed.evidence["executions"], "2")
            XCTAssertEqual(failed.evidence["reason"], "retryable")
            XCTAssertEqual(failed.agent, "agent#1")
            XCTAssertEqual(failed.turn, try a.single(.turnStarted).id)
        }
    }

    func testOnlyAnEligibleRetryableFailureRunsAgain() async throws {
        func run(_ tool: Probe, _ middleware: [any AgentMiddleware], args: JSON = ["q": "x"]) async throws -> CaptureArtifact {
            let agent = ToolAgent(name: "a", llm: MockLLM([.toolCall(tool.name, args), .text("done")]), tools: [tool], middleware: middleware)
            let capture = CaptureSession()
            _ = try await capture.run { try await agent.respond(input) }
            return capture.finalize()
        }
        let busy: @Sendable (Int) async throws -> String = { _ in throw RetryableToolError("busy") }
        let cases: [(Probe, [any AgentMiddleware], String)] = [
            (Probe("other", busy), [ToolRetryPolicy(tools: ["probe"])], "notListed"),
            (Probe("probe", readOnly: false, busy), [ToolRetryPolicy(tools: ["probe"])], "notReadOnly"),
            (Probe("probe", busy), [], "noPolicy"),
        ]
        for (tool, mw, reason) in cases {
            let a = try await run(tool, mw)
            XCTAssertEqual(tool.entries.v, 1, reason)
            XCTAssertEqual(a.events(.toolRetry).map(\.reason), [CaptureCode(rawValue: reason)])
        }
        let writer = Probe("probe", readOnly: false, busy)                   // a writer the caller explicitly allows
        _ = try await run(writer, [ToolRetryPolicy(tools: ["probe"], requireReadOnly: false)])
        XCTAssertEqual(writer.entries.v, 2)
        let plain = Probe { _ in throw SwilError.value("not retryable") }    // only RetryableToolError is eligible
        let a = try await run(plain, [ToolRetryPolicy(tools: ["probe"])])
        XCTAssertEqual(plain.entries.v, 1)
        XCTAssertTrue(a.events(.toolRetry).isEmpty)
        let invalid = Probe("probe", busy)                                             // invalid arguments never enter the body
        let rejected = try await run(invalid, [ToolRetryPolicy(tools: ["probe"])], args: [:])
        XCTAssertEqual(invalid.entries.v, 0)
        XCTAssertEqual(rejected.totals.toolExecutions, 0)
        XCTAssertEqual(try rejected.single(.toolRejected).reason, CaptureCode.invalidArguments)
        XCTAssertEqual(try rejected.single(.toolResult).reason, CaptureCode.invalidArguments)
        let unknown = try await run(Probe("probe", busy), [], args: ["q": "x"]).totals
        XCTAssertEqual(unknown.toolExecutions, 1)
    }

    // The first policy declined every tool it did not list, so a policy listed after it never got to decide about its own tools.
    func testEachToolIsRetriedByThePolicyThatListsIt() async throws {
        let policies = [ToolRetryPolicy(tools: ["a"], maxAttempts: 2), ToolRetryPolicy(tools: ["b"], maxAttempts: 3)]
        for (name, attempts, budget, reason) in [("a", 2, 2, "budgetExhausted"), ("b", 3, 3, "budgetExhausted"), ("c", 1, nil, "notListed")] {
            let tool = Probe(name) { _ in throw RetryableToolError("busy") }, capture = CaptureSession()
            let agent = ToolAgent(name: "a", llm: MockLLM([.toolCall(name, ["q": "x"]), .text("done")]), tools: [tool], middleware: policies)
            _ = try await capture.run { try await agent.respond(input) }
            let last = try XCTUnwrap(capture.finalize().events(.toolRetry).last)
            XCTAssertEqual(tool.entries.v, attempts, name)
            XCTAssertEqual(last.reason, CaptureCode(rawValue: reason), name)
            XCTAssertEqual(last.budget, budget, name)
        }
    }

    func testModelRetryIsSeparateFromToolRetry() async throws {
        let model = MockLLM([.failure(SwilError.transport("HTTP 503")), .text("ok")])
        let agent = ToolAgent(name: "a", llm: model, middleware: [RetryPolicy(maxAttempts: 2, initialDelay: .zero)])
        let capture = CaptureSession()
        _ = try await capture.run { try await agent.respond(input) }
        let a = capture.finalize()
        XCTAssertEqual([a.totals.modelRetries, a.totals.toolRetries, a.totals.modelResponses], [1, 0, 1])
        let second = try a.single(.modelRequested) { $0.attempt == 2 }
        let why = a.why(second.id)
        XCTAssertEqual(why.chain.prefix(3).map(\.kind), [.modelRetry, .modelFailed, .modelRequested])
        XCTAssertEqual(try a.single(.modelRetry).source, "RetryPolicy")
        XCTAssertEqual(try a.single(.modelFailed).reason, .thrown)
        XCTAssertEqual(a.cost(try a.single(.turnStarted).id).responses, 1)   // a failed attempt has no response to count
    }

    func testALaterResponseMakesAFreshRequestEvenWithAReusedId() async throws {
        let tool = Probe { _ in "OK" }
        let model = MockLLM([.toolCall("probe", ["q": "x"], id: "same"), .toolCall("probe", ["q": "x"], id: "same"), .text("done")])
        let capture = CaptureSession(privacy: CapturePrivacy(verbatimProviderIds: true))
        _ = try await capture.run { try await ToolAgent(name: "a", llm: model, tools: [tool]).respond(input) }
        let a = capture.finalize()
        let requests = a.events(.toolRequested)
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests.map { a.executions(of: $0.id).count }, [1, 1])
        XCTAssertNotEqual(requests[0].link(.issuedBy)?.target, requests[1].link(.issuedBy)?.target)
        XCTAssertEqual(a.findings.map(\.code), [.providerIdReused])
        XCTAssertEqual(a.findings.first?.severity, .info)
        // A provider that sends no id: recorded as unknown, never merged with another request.
        let anonymous = Message(role: .assistant, content: [], toolCalls: [ToolCall(id: "", name: "probe", arguments: ["q": "x"]),
                                                                          ToolCall(id: "", name: "probe", arguments: ["q": "x"])])
        let unnamed = CaptureSession()
        _ = try await unnamed.run { try await ToolAgent(name: "a", llm: MockLLM([.message(anonymous), .text("done")]), tools: [tool]).respond(input) }
        let b = unnamed.finalize()
        XCTAssertEqual(b.events(.toolRequested).map(\.providerId), ["unknown", "unknown"])
        XCTAssertEqual(b.totals.toolExecutions, 2)
        XCTAssertEqual(b.findings.map(\.code), [.providerLinkUnknown, .providerLinkUnknown])
    }

    func testCallBlockRunsNothingAndResultGuardrailWithholdsAfterRunning() async throws {
        let danger = Probe("danger") { _ in "OK" }, secret = Probe("secret") { _ in "OK: hunter2" }
        let guardrail = FunctionGuardrail("policy") { check, _ in
            switch check {
            case .toolCall(let c) where c.name == "danger": .block("not allowed")
            case .toolResult(let c, _) where c.name == "secret": .block("contains a secret")
            default: .allow
            }
        }
        let model = MockLLM([.toolCalls([ToolCall(id: "1", name: "danger", arguments: ["q": "x"]), ToolCall(id: "2", name: "secret", arguments: ["q": "x"])]),
                             .text("done")])
        let agent = ToolAgent(name: "a", llm: model, tools: [danger, secret], guardrails: [guardrail])
        let capture = CaptureSession()
        _ = try await capture.run { try await agent.respond(input) }
        let a = capture.finalize()
        XCTAssertEqual([danger.entries.v, secret.entries.v], [0, 1])
        let first = try a.single(.modelResponded) { $0.step == 1 }
        let (blocked, withheld) = (try a.toolRequest(issuedBy: first.id, position: 0), try a.toolRequest(issuedBy: first.id, position: 1))
        XCTAssertEqual(a.executions(of: blocked.id).count, 0)
        XCTAssertEqual(a.executions(of: withheld.id).count, 1)
        XCTAssertEqual(a.result(of: blocked.id)?.outcome, .blocked)
        XCTAssertEqual(a.result(of: withheld.id)?.disposition, .withheld)
        // The two calls run at the same time, so either finding can come first.
        XCTAssertEqual(a.findings.count, 2)
        for (code, call, executions) in [(CaptureFinding.Code.toolBlocked, blocked, "0"), (.toolResultWithheld, withheld, "1")] {
            let finding = try XCTUnwrap(a.findings.first { $0.code == code })
            XCTAssertEqual(finding.subject.flatMap { a.event($0) }?.link(.about)?.target, call.id)
            XCTAssertEqual(finding.evidence["executions"], executions)
        }
        let sent = await model.requests
        XCTAssertEqual(toolText(sent[1]), ["FAIL: guardrail policy blocked danger: not allowed", "FAIL: guardrail policy withheld the answer of secret: contains a secret"])
        XCTAssertFalse(String(decoding: try a.jsonData(), as: UTF8.self).contains("not allowed"), "guardrail reasons are never exported")
    }

    func testAThrowingGuardrailIsRecordedAndItsErrorPreserved() async throws {
        struct Broken: Error, Equatable {}
        let guardrail = FunctionGuardrail("broken") { check, _ in if case .toolCall = check { throw Broken() }; return .allow }
        let agent = ToolAgent(name: "a", llm: MockLLM([.toolCall("probe", ["q": "x"]), .text("done")]), tools: [Probe { _ in "OK" }], guardrails: [guardrail])
        let capture = CaptureSession()
        do { _ = try await capture.run { try await agent.respond(input) }; XCTFail("no throw") } catch { XCTAssertEqual(error as? Broken, Broken()) }
        let a = capture.finalize()
        XCTAssertEqual(try a.single(.guardrailThrew).verdict, .threw)
        XCTAssertEqual(try a.single(.turnEnded).reason, .thrown)
        XCTAssertEqual(a.totals.toolExecutions, 0)
    }

    func testTransformedCompletionAndRequestLoseOnlyTheirOwnProvenance() async throws {
        let tool = Probe { _ in "OK" }
        let inject = Hooks(beforeLLM: { request, _ in
            var r = request
            r.messages.removeAll { $0.role == .tool }                          // beforeLLM drops the delivered result
            return r
        }, afterLLM: { completion, _ in
            guard completion.message.toolCalls.isEmpty, completion.message.content.isEmpty == false, ToolAgent.text(completion.message) == "first" else { return completion }
            var c = completion                                                 // afterLLM injects a call the provider never made
            c.message = Message(role: .assistant, content: [], toolCalls: [ToolCall(id: "injected", name: "probe", arguments: ["q": "x"])])
            return c
        })
        let model = MockLLM([.text("first"), .text("done")])
        let capture = CaptureSession()
        _ = try await capture.run { try await ToolAgent(name: "a", llm: model, tools: [tool], middleware: [inject]).respond(input) }
        let a = capture.finalize()
        let request = try a.single(.toolRequested)
        XCTAssertEqual(request.origin, .transformed)
        XCTAssertTrue(request.links.contains(CaptureLink(.providerCall, nil)))
        let why = a.why(request.id)
        XCTAssertEqual(why.chain.prefix(2).map(\.kind), [.completionTransformed, .modelResponded])
        XCTAssertEqual(why.unknownLinks, [.providerCall])
        XCTAssertEqual(try a.single(.completionTransformed).source, "Hooks")
        let second = try a.single(.modelRequested) { $0.step == 2 }
        XCTAssertEqual(second.links.filter { $0.relation == .consumes }.map(\.disposition), [.removed])
        XCTAssertEqual(try a.single(.requestTransformed).source, "Hooks")
        XCTAssertTrue(a.consumers(of: try XCTUnwrap(a.result(of: request.id)).id).isEmpty)
        XCTAssertEqual(a.findings.map(\.code), [.providerLinkUnknown])
    }

    func testCancellationBeforeDispatchRunsNothing() async throws {
        let tool = Probe { _ in "OK" }
        let model = MockLLM([.respond { _ in
            withUnsafeCurrentTask { $0?.cancel() }                             // the turn is cancelled as the response arrives
            return Message(role: .assistant, content: [], toolCalls: [ToolCall(id: "1", name: "probe", arguments: ["q": "x"])])
        }])
        let capture = CaptureSession()
        do { _ = try await capture.run { try await ToolAgent(name: "a", llm: model, tools: [tool]).respond(input) }; XCTFail("no throw") }
        catch { XCTAssertTrue(error is CancellationError) }
        let a = capture.finalize()
        XCTAssertEqual(tool.entries.v, 0)
        XCTAssertEqual(a.totals.toolExecutions, 0)
        XCTAssertEqual(try a.single(.toolCancelled).link(.about)?.target, try a.single(.toolRequested).id)
        XCTAssertEqual(try a.single(.turnEnded).outcome, .cancelled)
        XCTAssertTrue(a.evidence().isComplete)
    }

    func testCancellationDuringBackoffStartsNoNextAttempt() async throws {
        let tool = Probe { _ in throw RetryableToolError("busy") }
        let agent = ToolAgent(name: "a", llm: MockLLM([.toolCall("probe", ["q": "x"]), .text("done")]), tools: [tool],
                              middleware: [ToolRetryPolicy(tools: ["probe"], delay: .seconds(30))])
        let capture = CaptureSession()
        let turn = Task { try await capture.run { try await agent.respond(input) } }
        try await waitFor(capture) { !$0.events(.toolRetry).isEmpty }
        turn.cancel()
        do { _ = try await turn.value; XCTFail("no throw") } catch { XCTAssertTrue(error is CancellationError) }
        let a = capture.finalize()
        XCTAssertEqual(tool.entries.v, 1)
        let cancelled = try a.single(.toolCancelled)
        XCTAssertEqual(cancelled.link(.decidedAfter)?.target, try a.single(.toolRetry).id)
        XCTAssertEqual(try a.single(.turnEnded).outcome, .cancelled)
    }

    func testASyncToolAlreadyRunningFinishesAndItsResultIsUnconsumed() async throws {
        let release = Locked(false)
        let slow = FunctionTool(name: "slow", desc: "slow", params: []) { _ in
            let end = Date().addingTimeInterval(5)
            while !release.v, Date() < end { usleep(1_000) }
            return "OK: finished"
        }
        let model = MockLLM([.toolCall("slow"), .text("done")])
        let capture = CaptureSession()
        let turn = Task { try await capture.run { try await ToolAgent(name: "a", llm: model, tools: [slow]).respond(input) } }
        try await waitFor(capture) { !$0.events(.toolStarted).isEmpty }
        turn.cancel()
        release.v = true
        do { _ = try await turn.value; XCTFail("no throw") } catch { XCTAssertTrue(error is CancellationError) }
        let a = capture.finalize()
        XCTAssertEqual(try a.single(.toolEnded).outcome, .ok)
        let result = try a.single(.toolResult)
        XCTAssertEqual(result.outcome, .ok)
        XCTAssertTrue(a.consumers(of: result.id).isEmpty)
        XCTAssertEqual(try a.single(.turnEnded).outcome, .cancelled)
        let sent = await model.requests
        XCTAssertEqual(sent.count, 1)
    }

    func testAStreamWhoseConsumerStopsKeepsItsEvidence() async throws {
        let model = MockLLM([.respond { _ in
            try await Task.sleep(for: .seconds(5))                           // ends early only through cancellation
            return Message(role: .assistant, content: [.text("late")])
        }])
        let capture = CaptureSession()
        for try await event in capture.bind({ ToolAgent(name: "a", llm: model).stream(input) }) {
            if case .step = event { break }                                  // the consumer stops listening
        }
        try await waitFor(capture) { !$0.events(.turnEnded).isEmpty }
        let a = capture.finalize()
        XCTAssertEqual(try a.single(.turnEnded).outcome, .cancelled)
        XCTAssertEqual(try a.single(.modelFailed).reason, .cancelled)
        XCTAssertEqual(a.totals.modelResponses, 0)
        XCTAssertTrue(a.evidence().isComplete)
    }

    func testNestedTurnsJoinTheirParentsCaptureAndOpaqueChildrenAreReported() async throws {
        let inner = ToolAgent(name: "inner", llm: MockLLM([.text("inner answer")], usage: Usage(input: 5, output: 1)))
        let outerModel = MockLLM([.toolCall("inner", ["message": "help"]), .text("outer answer")], usage: Usage(input: 10, output: 2))
        let outer = ToolAgent(name: "outer", llm: outerModel, tools: [AgentTool(inner, description: "inner")])
        let capture = CaptureSession()
        _ = try await capture.run { try await outer.respond(input) }
        let a = capture.finalize()
        let turns = a.events(.turnStarted)
        XCTAssertEqual(turns.map(\.depth), [1, 2])
        let execution = try a.single(.toolStarted)
        XCTAssertEqual(execution.delegates, true)
        XCTAssertEqual(turns[1].link(.calledBy)?.target, execution.id)
        XCTAssertNil(turns[1].root)
        let why = a.why(turns[1].id)
        XCTAssertEqual(why.chain.first?.kind, .toolStarted)
        XCTAssertEqual(why.end, .root(turns[0].id))
        XCTAssertEqual(a.cost(turns[0].id).inputTokens, 20)                   // its own two responses
        XCTAssertEqual(a.cost(turns[0].id, includingNested: true).inputTokens, 25)
        XCTAssertEqual(a.cost(turns[1].id).inputTokens, 5)
        XCTAssertTrue(a.findings.isEmpty)

        actor Opaque: Agent {                                                 // an agent that records nothing
            nonisolated let name = "opaque"
            func respond(_ input: AgentInput) async throws -> AgentOutput { AgentOutput(text: "hidden", engine: "x") }
        }
        let wrapper = ToolAgent(name: "outer", llm: MockLLM([.toolCall("opaque", ["message": "m"]), .text("ok")]), tools: [AgentTool(Opaque(), description: "o")])
        let second = CaptureSession()
        _ = try await second.run { try await wrapper.respond(input) }
        let b = second.finalize()
        XCTAssertEqual(b.findings.map(\.code), [.opaqueBoundary])
        XCTAssertEqual(b.findings.first?.evidence["boundary"], "agent")
    }

    func testOverlappingCapturesOnOneAgentAndThreadStaySeparate() async throws {
        let both = Locked(0)
        let model = MockLLM([.respond { _ in
            both.withValue { $0 += 1 }
            let end = ContinuousClock.now + .seconds(5)
            while both.v < 2, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(2)) }   // both turns in flight
            return Message(role: .assistant, content: [.text("one")])
        }, .respond { _ in
            both.withValue { $0 += 1 }
            let end = ContinuousClock.now + .seconds(5)
            while both.v < 2, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(2)) }
            return Message(role: .assistant, content: [.text("two")])
        }])
        let agent = ToolAgent(name: "a", llm: model)
        let (c1, c2) = (CaptureSession(), CaptureSession())
        async let r1 = c1.run { try await agent.respond(AgentInput(text: "x", thread: "same")) }
        async let r2 = c2.run { try await agent.respond(AgentInput(text: "y", thread: "same")) }
        _ = try await (r1, r2)
        XCTAssertEqual(both.v, 2)
        for a in [c1.finalize(), c2.finalize()] {
            XCTAssertEqual([a.totals.turns, a.totals.modelResponses], [1, 1])
            XCTAssertTrue(a.evidence().isComplete)
            XCTAssertEqual(a.events.map(\.id), (1...a.events.count).map { CaptureEventID(rawValue: $0) })
        }
    }

    func testUnavailableUsageIsNotZero() async throws {
        var unreported = Usage()
        unreported.reported = []
        let capture = CaptureSession()
        _ = try await capture.run { try await ToolAgent(name: "a", llm: MockLLM([.text("ok")], usage: unreported)).respond(input) }
        let a = capture.finalize()
        let c = a.cost(try a.single(.modelResponded).id)
        XCTAssertEqual([c.inputTokens, c.cachedTokens, c.outputTokens], [nil, nil, nil])
        XCTAssertNil(c.costUsd)
        XCTAssertTrue(c.partial)
        XCTAssertTrue(c.description.contains("unavailable"))
        let zero = CaptureSession()                                           // a reported zero stays a known zero
        _ = try await zero.run { try await ToolAgent(name: "a", llm: MockLLM([.text("ok")])).respond(input) }
        let z = zero.finalize().cost(try zero.finalize().single(.modelResponded).id)
        XCTAssertEqual([z.inputTokens, z.outputTokens], [0, 0])
        XCTAssertFalse(z.partial)
    }

    // A model call that broke off may have cost tokens that nobody reported. Its turn used to read "0 tokens, 0.0 USD".
    func testACallThatBrokeOffIsNotFree() async throws {
        let usage = Usage(input: 10, output: 2, costUsd: 0.5), busy = SwilError.transport("busy")
        func cost(_ model: MockLLM, _ guardrails: [any Guardrail] = [], tools: [any Tool] = []) async throws -> (own: CaptureCost, all: CaptureCost, a: CaptureArtifact) {
            let capture = CaptureSession()
            let agent = ToolAgent(name: "a", llm: model, tools: tools, guardrails: guardrails, middleware: [RetryPolicy(maxAttempts: 2, initialDelay: .zero)])
            _ = try? await capture.run { try await agent.respond(input) }
            let a = capture.finalize(), turn = try a.single(.turnStarted).id
            return (a.cost(turn), a.cost(turn, includingNested: true), a)
        }
        let failed = try await cost(MockLLM([.failure(busy)]))
        XCTAssertEqual([failed.own.inputTokens, failed.own.cachedTokens, failed.own.outputTokens], [nil, nil, nil])
        XCTAssertNil(failed.own.costUsd)
        XCTAssertTrue(failed.own.partial)
        XCTAssertTrue(failed.a.cost(try XCTUnwrap(failed.a.events(.modelRequested).first).id).partial)

        let recovered = try await cost(MockLLM([.failure(busy), .text("ok")], usage: usage))
        XCTAssertEqual([recovered.own.inputTokens, recovered.own.outputTokens], [10, 2])
        XCTAssertEqual(recovered.own.costUsd, 0.5)
        XCTAssertTrue(recovered.own.partial)                                  // the first attempt's tokens are missing

        let blocked = try await cost(MockLLM([.text("never")]), [FunctionGuardrail("no") { _, _ in .block("no") }])
        XCTAssertEqual([blocked.own.inputTokens, blocked.own.outputTokens], [0, 0])   // no model was asked
        XCTAssertFalse(blocked.own.partial)

        actor Silent: Agent {                                                 // an agent that records nothing
            nonisolated let name = "silent"
            func respond(_ input: AgentInput) async throws -> AgentOutput { AgentOutput(text: "ok", engine: "x") }
        }
        let asked = try await cost(MockLLM([.toolCall("silent", ["message": "m"]), .text("ok")], usage: usage), tools: [AgentTool(Silent(), description: "s")])
        XCTAssertEqual([asked.own.inputTokens, asked.all.inputTokens], [20, 20])
        XCTAssertEqual([asked.own.partial, asked.all.partial], [false, true]) // only the total should hold the other agent's cost
    }

    func testUnfamiliarFormatsAndKindsAreDisclosed() throws {
        let capture = CaptureSession()
        let root = capture.record(.turnStarted, turn: nil, root: true)
        capture.record(CaptureKind(rawValue: "future.thing"), turn: root, links: [CaptureLink(CaptureRelation(rawValue: "future"), root)])
        capture.record(.turnEnded, turn: root, links: [CaptureLink(.endOf, root)])
        let data = try capture.finalize().jsonData()
        let back = try CaptureArtifact.decode(data)
        XCTAssertEqual(back.unfamiliar, ["kind:future.thing", "relation:future"])
        var newer = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        newer["formatVersion"] = 99
        XCTAssertThrowsError(try CaptureArtifact.decode(JSONSerialization.data(withJSONObject: newer))) {
            XCTAssertEqual($0 as? CaptureArtifact.DecodingError, .unsupportedFormat(found: 99, supported: 1))
        }
    }

    func testConsumersAreEveryModelRequestThatCarriedTheResult() async throws {
        struct Down: Error {}
        let model = MockLLM([.toolCall("probe", ["q": "a"], id: "a"), .failure(Down()), .toolCall("probe", ["q": "b"], id: "b"), .text("done")])
        let agent = ToolAgent(name: "a", llm: model, tools: [Probe { _ in "OK" }], middleware: [Hooks(onError: { _, _, _ in .retry(after: .zero) })])
        let capture = CaptureSession()
        _ = try await capture.run { try await agent.respond(input) }
        let a = capture.finalize()
        let sent = await model.requests
        let first = try a.single(.modelResponded) { $0.step == 1 }
        let result = try XCTUnwrap(a.result(of: try a.toolRequest(issuedBy: first.id, position: 0).id))
        let carried = sent.filter { $0.messages.contains { $0.role == .tool && $0.toolCallId == "a" } }.count
        XCTAssertEqual(carried, 3)                                          // the failed attempt, its retry and the next step
        XCTAssertEqual(a.consumers(of: result.id).count, carried)
        XCTAssertEqual(a.consumers(of: result.id), a.events(.modelRequested).filter { $0.step! >= 2 }.map(\.id))
    }

    func testCustomDeclineReasonsAreExportedAsACode() async throws {
        struct Decline: AgentMiddleware {
            func onToolFailure(_ failure: ToolFailure, context: AgentContext) async -> ToolRetryDecision {
                .decline(.init(rawValue: String(describing: failure.error)))
            }
        }
        let secret = "/Build/PrivateFixture.swift"
        func run(_ privacy: CapturePrivacy) async throws -> CaptureArtifact {
            let agent = ToolAgent(name: "a", llm: MockLLM([.toolCall("probe", ["q": "x"]), .text("done")]),
                                  tools: [Probe { _ in throw RetryableToolError(secret) }], middleware: [Decline()])
            let capture = CaptureSession(privacy: privacy)
            _ = try await capture.run { try await agent.respond(input) }
            return capture.finalize()
        }
        let a = try await run(CapturePrivacy())
        XCTAssertEqual(try a.single(.toolRetry).reason, .custom)
        for text in [String(decoding: try a.jsonData(), as: UTF8.self), try a.jsonl()] { XCTAssertFalse(text.contains(secret)) }
        let declared = try await run(CapturePrivacy(safeReasons: [secret]))
        XCTAssertEqual(try declared.single(.toolRetry).reason, CaptureCode(rawValue: String(secret.prefix(64))))
    }

    func testDropBookkeepingStaysBounded() async throws {
        let capture = CaptureSession(limits: CaptureLimits(maxEvents: 1))
        let agent = ToolAgent(name: "a", llm: MockLLM(Array(repeating: .text("done"), count: 20)))
        for i in 0..<20 { _ = try await capture.run { try await agent.respond(AgentInput(text: "go", thread: "thread-\(i)")) } }
        let a = capture.finalize()
        XCTAssertEqual(a.events.count, 1)
        XCTAssertEqual(a.dropped.byTurn.map(\.turn), [a.events[0].id])   // only the retained turn keeps a per-turn count
        XCTAssertEqual(a.dropped.events, 20 * 4 - 1)
        XCTAssertEqual(a.evidence().gaps, ["unended", "dropped"])
        XCTAssertEqual(a.evidence(turn: a.events[0].id).gaps, ["unended", "dropped"])
        XCTAssertEqual(capture.alias("next", "thread"), "thread#2")          // the dropped turns created no aliases
    }

    func testLimitsDropAndDiscloseEvidence() async throws {
        let capture = CaptureSession(limits: CaptureLimits(maxEvents: 3))
        _ = try await capture.run { try await ToolAgent(name: "a", llm: MockLLM([.toolCall("probe", ["q": "x"]), .text("done")]), tools: [Probe { _ in "OK" }]).respond(input) }
        let a = capture.finalize()
        XCTAssertEqual(a.events.count, 3)
        XCTAssertGreaterThan(a.dropped.events, 0)
        XCTAssertEqual(a.evidence().gaps, ["unended", "dropped"])
        XCTAssertEqual(a.findings.map(\.code), [.captureIncomplete])
        XCTAssertTrue(a.cost(try a.single(.turnStarted).id).partial)
        var orphan = CaptureEvent(id: 99, kind: .toolStarted, turn: nil, atNs: 0, links: [CaptureLink(.attemptOf, 50)])
        orphan.attempt = 1
        var withOrphan = a
        withOrphan.events.append(orphan)
        XCTAssertEqual(withOrphan.why(99).end, .evicted(50))
        XCTAssertEqual(a.why(12345).end, .missing)
        let late = capture.record(.toolRequested, turn: nil)
        XCTAssertGreaterThan(late.rawValue, 3)
        XCTAssertEqual(capture.late, 1)
    }
}
