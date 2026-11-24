import Foundation
import XCTest
@testable import Examples
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainMCP

private struct ExampleModel: LLM {
    let id = "local:fixture"
    let reply: @Sendable (CompletionRequest) throws -> Message

    func complete(_ request: CompletionRequest) async throws -> Completion {
        let message = try reply(request)
        return Completion(message: message, stopReason: message.toolCalls.isEmpty ? .endTurn : .toolUse,
                          usage: Usage(), model: id)
    }
}

final class ExamplesTests: XCTestCase {
    func testToolAgentExecutesRequestedConversion() async throws {
        let model = ExampleModel { request in
            if let result = request.messages.last, result.role == .tool {
                XCTAssertEqual(result.toolCallId, "conversion")
                return Message(role: .assistant, content: result.content)
            }
            let tool = try XCTUnwrap(request.tools.first)
            return Message(role: .assistant, content: [], toolCalls: [
                ToolCall(id: "conversion", name: tool.name, arguments: ["celsius": 20])
            ])
        }
        let reply = try await convertTemperature(using: model)
        XCTAssertEqual(reply.text, "OK: 68.0 °F")
        XCTAssertEqual(reply.data?["tools"].strings, ["fahrenheit"])
    }

    func testRAGPresentsCitableSourceToModel() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = ExampleModel { request in
            let context = request.messages.flatMap(\.content).compactMap { part -> String? in
                if case .text(let text) = part { return text }
                return nil
            }.joined(separator: "\n")
            XCTAssertTrue(context.contains("[1] Harbor lights"))
            let passage = try XCTUnwrap(context.components(separatedBy: "\n").first { $0.contains("flashes amber") })
            return Message(role: .assistant, content: [.text("\(passage) [1]")])
        }
        let answer = try await askFieldGuide("lighthouse", databasePath: dir.appendingPathComponent("index.db").path, using: model)
        XCTAssertTrue(answer.contains("flashes amber. [1]"))
    }

    func testMCPRunsRegisteredTool() async throws {
        let reply = await makeGreetingServer().handle(["jsonrpc": "2.0", "id": 1, "method": "tools/call",
                                                       "params": ["name": "greet", "arguments": ["name": "Ada"]]])
        XCTAssertEqual(reply?["result"]["content"][0]["text"].str, "OK: Hello, Ada!")
    }

    func testAgentsExchangeMessageOverA2A() async throws {
        let reply = try await harborReport()
        XCTAssertEqual(reply, "Captain's log — Lookout received: Report in.")
    }
}
