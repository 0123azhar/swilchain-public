// Guardrails: the runner's order (rewrites chain, the first block decides), RedactingGuardrail's stages, listing in a builder.
@_spi(Internal) import SwilChainCore
import XCTest

final class GuardrailTests: XCTestCase {
    let context = AgentContext(agent: "a", thread: "t", depth: 1)

    func testGuardrailsRunInOrderAndTheFirstBlockDecides() async throws {
        let upper = FunctionGuardrail("upper") { check, _ in .rewrite(check.text.uppercased()) }
        let bang = FunctionGuardrail("bang") { check, _ in .rewrite(check.text + "!") }
        let noShout = FunctionGuardrail("no-shout") { check, ctx in check.text.hasSuffix("!") ? .block("shouting in \(ctx.thread)") : .allow }
        let rewritten = try await Guardrails.input([upper, bang], "hi", context: context)
        XCTAssertEqual(rewritten, "HI!")
        do { _ = try await Guardrails.output([bang, noShout, upper], "hi", context: context); XCTFail("not blocked") } catch let e as GuardrailBlocked {
            XCTAssertEqual(e, GuardrailBlocked(guardrail: "no-shout", stage: .output, reason: "shouting in t"))
            XCTAssertEqual("\(e)", "guardrail no-shout blocked the output: shouting in t")
        }
        let call = ToolCall(id: "1", name: "rm", arguments: ["path": "/"])
        let stopRm = FunctionGuardrail("stop-rm") { check, _ in if case .toolCall(let c) = check, c.name == "rm" { .block("no") } else { .allow } }
        let blocked = try await Guardrails.toolCall([stopRm], call, context: context)
        XCTAssertEqual(blocked, "FAIL: guardrail stop-rm blocked rm: no")
        let stub = FunctionGuardrail("stub") { _, _ in .rewrite("OK: stubbed") }
        let stubbed = try await Guardrails.toolCall([stub, stopRm], call, context: context)
        XCTAssertEqual(stubbed, "OK: stubbed")                                                 // answered without running
        let ran = try await Guardrails.toolCall([], call, context: context)
        XCTAssertNil(ran)
        let withheld = try await Guardrails.toolResult([noShout], call, "OK: done!", context: context)
        XCTAssertEqual(withheld, "FAIL: guardrail no-shout withheld the answer of rm: shouting in t")
        XCTAssertEqual(GuardrailCheck.toolCall(call).text, #"{"path":"/"}"#)
        let letter = ToolCall(id: "2", name: "send", arguments: ["to": "Jürgen 東京 🌍", "text": "a\n\"b\"\u{2028}"])
        XCTAssertEqual(GuardrailCheck.toolCall(letter).text, #"{"text":"a\n\"b\"\u2028","to":"Jürgen 東京 🌍"}"#)   // a rule finds the name
        XCTAssertEqual(JSON.parse(GuardrailCheck.toolCall(letter).text), letter.arguments)
    }

    func testRedactingGuardrailRewritesSecretsInItsStagesOnly() async throws {
        let secret = "key: sk-" + String(repeating: "a", count: 20)
        let redact = RedactingGuardrail()
        let fromTool = try await redact.check(.toolResult(ToolCall(id: "1", name: "read", arguments: [:]), secret), context: context)
        XCTAssertEqual(fromTool, .rewrite("key: <redacted>"))
        let answer = try await redact.check(.output("all clear"), context: context)
        XCTAssertEqual(answer, .allow)
        let input = try await redact.check(.input(secret), context: context)
        XCTAssertEqual(input, .allow)                                                          // not a default stage
        XCTAssertEqual(RedactingGuardrail(stages: [.toolCall, .input]).stages, [.input])      // tool calls are never rewritten
    }

    func testGuardrailsCanBeListedInABuilder() async throws {
        let g = FunctionGuardrail("g") { _, _ in .allow }
        let c = try await AgentConfiguration.build {
            g
            [RedactingGuardrail()] as [any Guardrail]
            Limits(parallelToolCalls: 0)
        }
        XCTAssertEqual(c.guardrails.map(\.name), ["g", "redact-secrets"])
        XCTAssertEqual(c.parallelToolCalls, 1)
    }
}
