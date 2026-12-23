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

    // Only the first line of a private key was hidden, and a token up to its first "+", "/" or "=". The secret itself came after it.
    func testAPrivateKeyOrATokenIsHiddenToItsEnd() {
        let body = (0..<20).map { _ in String(repeating: "MIIEvQIBADANBgkq+/hkiG9w0BAQEFAASC", count: 2).cut(64) }, end = "-----END RSA PRIVATE KEY-----"
        let key = "-----BEGIN RSA PRIVATE KEY-----\nProc-Type: 4,ENCRYPTED\n\n" + body.joined(separator: "\n") + "\nMIIE==\n"
        func hidden(_ s: String) -> String { Redactor.standard.redact(s) }
        XCTAssertEqual(hidden("a\n\(key)\(end)\nb"), "a\n<redacted>\nb")
        XCTAssertEqual(hidden("\(key)\(end)\nb\n\(key)\(end)"), "<redacted>\nb\n<redacted>")          // two keys, and what is between them
        XCTAssertEqual(hidden(key), "<redacted>")                                                     // cut off before its end
        XCTAssertEqual(hidden((["key": J(key + end), "n": 1] as JSON).dump()), #"{"key":"<redacted>","n":1}"#)
        let lines = (key + end).components(separatedBy: "\n").enumerated().map { "\($0.offset + 1)\t\($0.element)" }.joined(separator: "\n")
        XCTAssertEqual(hidden(lines), "1\t<redacted>")                                                // as file_read shows it
        XCTAssertEqual(hidden(#"look for "-----BEGIN PRIVATE KEY-----" in every file"#), #"look for "<redacted>" in every file"#)
        for token in ["abc+def/ghi~jkl.mno_pqr-stu==", "AAAAAAAAAAAAAAAAAAAAAAAA/BBBBBBBBBBBBBBBB+CCCCCCCC="] {
            XCTAssertEqual(hidden("Authorization: Bearer \(token)\nHost: x"), "Authorization: <redacted>\nHost: x")
        }
    }

    // GitHub's fine-grained tokens and Google's API keys went through, while GitHub's older tokens did not.
    func testTheKeysOfCommonProvidersAreHidden() {
        let a = String(repeating: "aB3", count: 12)
        for key in ["sk-ant-api03-\(a)", "sk-proj-\(a)", "ghp_\(a)", "github_pat_11\(a)_\(a)", "AIza\(a.cut(35))", "xoxb-12345-\(a)", "AKIAABCDEFGHIJKLMNOP"] {
            XCTAssertEqual(Redactor.standard.redact("key=\(key);"), "key=<redacted>;", key)
        }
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
