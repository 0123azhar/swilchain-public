// MockLLM: scripted replies in order, generated tool call ids, recorded requests, streaming and an exhausted script.
@_spi(Internal) import SwilChainCore
import XCTest

final class MockLLMTests: XCTestCase {
    func testRepliesInOrderRecordsRequestsAndFailsPastTheScript() async throws {
        let model = MockLLM([.text("one"), .toolCalls([ToolCall(id: "", name: "a", arguments: [:]), ToolCall(id: "mine", name: "b", arguments: [:])]),
                             .failure(SwilError.transport("down")), .respond { r in Message(role: .assistant, content: [.text("\(r.messages.count)")]) }],
                            usage: Usage(input: 3, output: 1))
        let ask = CompletionRequest(messages: [Message(role: .user, content: [.text("hi")])])
        let first = try await model.complete(ask)
        XCTAssertEqual(ToolAgentText.of(first.message), "one")
        XCTAssertEqual(first.usage.input, 3)
        let second = try await model.complete(ask)
        XCTAssertEqual(second.message.toolCalls.map(\.id), ["call_2_1", "mine"])
        XCTAssertEqual("\(second.stopReason)", "toolUse")
        do { _ = try await model.complete(ask); XCTFail("answered") } catch { XCTAssertEqual("\(error)", "down") }
        let fourth = try await model.complete(ask)
        XCTAssertEqual(ToolAgentText.of(fourth.message), "1")
        do { _ = try await model.complete(ask); XCTFail("answered") } catch {
            XCTAssertEqual("\(error)", "mock:model: no reply scripted for call 5 (4 scripted)")
        }
        let (count, remaining) = await (model.requests.count, model.remaining)
        XCTAssertEqual(count, 5)
        XCTAssertEqual(remaining, 0)
        await model.append(.text("more"))
        let more = try await model.complete(ask)
        XCTAssertEqual(ToolAgentText.of(more.message), "more")
    }

    func testStreamSendsWordsToolCallsUsageAndTheCompletion() async throws {
        let model = MockLLM([.text("hello there world"), .toolCall("add", ["a": 1])])
        let ask = CompletionRequest(messages: [])
        var text = "", done = 0
        for try await e in model.stream(ask) {
            if case .textDelta(let t) = e { text += t }
            if case .done = e { done += 1 }
        }
        XCTAssertEqual(text, "hello there world")
        XCTAssertEqual(done, 1)
        var fragments: [String] = []
        for try await e in model.stream(ask) { if case .toolCallDelta(let id, _, let f) = e { fragments.append("\(id) \(f)") } }
        XCTAssertEqual(fragments, [#"call_2_1 {"a":1}"#])
    }
}

/// The text parts of a message, joined (Core tests cannot use ToolAgent's).
enum ToolAgentText {
    static func of(_ m: Message) -> String { m.content.compactMap { if case .text(let t) = $0 { t } else { nil } }.joined() }
}
