// ToolAgent middleware: hook order and rewrites, guardrails after middleware, retries with backoff, and cancellation.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainAgents
import XCTest

final class ToolAgentMiddlewareTests: XCTestCase {
    let echo = FunctionTool(name: "echo", desc: "echo", params: [.s("text")]) { a in "OK: \(a["text"].s)" }

    func testHooksRunInOrderAndGuardrailsSeeWhatMiddlewareReturned() async throws {
        let model = MockLLM([.toolCall("echo", ["text": "hi"], id: "e1"), .text("done")])
        let log = Locked<[String]>([])
        let first = Hooks(beforeLLM: { r, c in
            log.withValue { $0.append("before1 \(c.agent)") }
            var r = r
            r.temperature = 0.2
            return r
        }, afterLLM: { c, _ in log.withValue { $0.append("after1") }; return c },
           beforeTool: { call, _ in
            var call = call
            call.arguments = ["text": "rewritten"]
            call.id = "ignored"                                    // the model's id is kept
            return call
        }, afterTool: { _, result, _ in result + " +1" })
        let second = Hooks(beforeLLM: { r, _ in log.withValue { $0.append("before2 t=\(r.temperature ?? -1)") }; return r },
                           afterTool: { _, result, _ in result + " +2" })
        let seen = Locked<[String]>([])
        let guardrail = FunctionGuardrail("watch") { check, _ in
            if case .toolResult(_, let s) = check { seen.withValue { $0.append(s) } }
            return .allow
        }
        let agent = try await ToolAgent(name: "a", llm: model) {
            echo
            first
            [second] as [any AgentMiddleware]
            guardrail
        }
        var events: [AgentEvent] = []
        for try await e in agent.stream(AgentInput(text: "go", thread: "t")) { events.append(e) }
        XCTAssertEqual(log.v, ["before1 a", "before2 t=0.2", "after1", "before1 a", "before2 t=0.2", "after1"])
        XCTAssertEqual(seen.v, ["OK: rewritten +1 +2"])
        let requests = await model.requests
        XCTAssertEqual(requests.map(\.temperature), [0.2, 0.2])
        XCTAssertEqual(toolResults(requests[1]), ["OK: rewritten +1 +2"])
        XCTAssertEqual(requests[1].messages.last?.toolCallId, "e1")
        let calls = events.compactMap { if case .toolCall(let c) = $0 { c } else { nil } }
        XCTAssertEqual(calls.map(\.id), ["e1"])
        XCTAssertEqual(calls.first?.arguments, ["text": "rewritten"])
    }

    func testRetryPolicyRetriesTransientFailuresAndStopsAtItsLimit() async throws {
        let attempts = Locked<[Int]>([])
        let watch = Hooks(onError: { _, attempt, _ in attempts.withValue { $0.append(attempt) }; return .fail })
        let retry = RetryPolicy(maxAttempts: 3, initialDelay: .milliseconds(1), maxDelay: .milliseconds(2))
        let flaky = MockLLM([.failure(SwilError.transport("Completion HTTP 503")), .failure(SwilError.transport("Completion HTTP 429")), .text("ok")])
        let out = try await ToolAgent(name: "r", llm: flaky, middleware: [watch, retry]).respond(AgentInput(text: "x", thread: "t"))
        XCTAssertEqual(out.text, "ok")
        XCTAssertEqual(attempts.v, [1, 2])                       // every middleware sees every failure

        let down = MockLLM(Array(repeating: .failure(SwilError.transport("Completion HTTP 500")), count: 5))
        do { _ = try await ToolAgent(name: "r", llm: down, middleware: [retry]).respond(AgentInput(text: "x", thread: "t")); XCTFail("answered") }
        catch { XCTAssertEqual("\(error)", "Completion HTTP 500") }
        let downCalls = await down.requests.count
        XCTAssertEqual(downCalls, 3)

        let denied = MockLLM([.failure(SwilError.transport("Completion HTTP 401")), .text("never")])
        do { _ = try await ToolAgent(name: "r", llm: denied, middleware: [retry]).respond(AgentInput(text: "x", thread: "t")); XCTFail("answered") }
        catch { XCTAssertEqual("\(error)", "Completion HTTP 401") }
        let deniedCalls = await denied.requests.count
        XCTAssertEqual(deniedCalls, 1)
    }

    func testRetryDelaysAndTransientErrors() async {
        let p = RetryPolicy(maxAttempts: 5, initialDelay: .milliseconds(100), maxDelay: .milliseconds(300))
        let c = AgentContext(agent: "a", thread: "t", depth: 1), e = SwilError.transport("Completion transport failed")
        var delays: [ErrorRecovery] = []
        for attempt in 1...5 { delays.append(await p.onError(e, attempt: attempt, context: c)) }
        XCTAssertEqual(delays, [.retry(after: .milliseconds(100)), .retry(after: .milliseconds(200)), .retry(after: .milliseconds(300)),
                                .retry(after: .milliseconds(300)), .fail])
        let transient = ["Completion HTTP 408", "Completion HTTP 409", "Completion HTTP 429", "Completion HTTP 529", "Incomplete completion stream"]
        XCTAssertEqual(transient.map { RetryPolicy.isTransient(SwilError.transport($0)) }, [true, true, true, true, true])
        XCTAssertEqual(["Completion HTTP 400", "Completion HTTP 401", "Completion HTTP 404"].map { RetryPolicy.isTransient(SwilError.transport($0)) },
                       [false, false, false])
        XCTAssertFalse(RetryPolicy.isTransient(SwilError.value("bad")))
        XCTAssertFalse(RetryPolicy.isTransient(CancellationError()))
    }

    func testCancellingATurnStopsItsRetryWaitAndIsNeverRetried() async throws {
        let asked = Locked(0)
        let slow = Hooks(onError: { _, _, _ in asked.withValue { $0 += 1 }; return .retry(after: .seconds(60)) })
        let model = MockLLM([.failure(SwilError.transport("Completion HTTP 503")), .text("late")])
        let agent = ToolAgent(name: "c", llm: model, middleware: [slow])
        let turn = Task { try await agent.respond(AgentInput(text: "x", thread: "t")) }
        while asked.v == 0 { await Task.yield() }                    // waiting out the 60 s retry delay
        let started = Date()
        turn.cancel()
        do { _ = try await turn.value; XCTFail("answered") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        XCTAssertEqual(asked.v, 1)
        let calls = await model.requests.count
        XCTAssertEqual(calls, 1)

        // A model call that fails because its turn was cancelled is not offered to onError, and the turn reports the cancellation.
        let hanging = MockLLM([.respond { _ in
            try? await Task.sleep(for: .seconds(60))
            throw SwilError.transport("Completion transport failed")
        }])
        let second = Task { try await ToolAgent(name: "c", llm: hanging, middleware: [slow]).respond(AgentInput(text: "x", thread: "t")) }
        while await hanging.requests.isEmpty { await Task.yield() }
        second.cancel()
        do { _ = try await second.value; XCTFail("answered") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertEqual(asked.v, 1)
    }

    func testAMiddlewareThatThrowsFailsTheTurn() async {
        let broken = Hooks(beforeTool: { _, _ in throw SwilError.value("no tools today") })
        let agent = ToolAgent(name: "b", llm: MockLLM([.toolCall("echo", ["text": "x"]), .text("done")]), tools: [echo], middleware: [broken])
        do { _ = try await agent.respond(AgentInput(text: "x", thread: "t")); XCTFail("answered") } catch { XCTAssertEqual("\(error)", "no tools today") }
    }
}
