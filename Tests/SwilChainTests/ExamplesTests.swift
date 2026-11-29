import Foundation
import XCTest
@testable import Examples
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainMCP
@_spi(Internal) import SwilChainAgents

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

    func testDeclarativeResearcherDelegatesToItsCalculator() async throws {
        let seen = Locked<[String]>([])
        let model = ExampleModel { request in
            let tools = request.tools.map(\.name), context = AgentContext.current.get()
            seen.withValue { $0.append("\(context?.agent ?? "-")@\(context?.thread ?? "-")#\(context?.depth ?? 0): \(tools.joined(separator: ","))") }
            if let result = request.messages.last, result.role == .tool { return Message(role: .assistant, content: result.content) }
            return tools.contains("add")
                ? Message(role: .assistant, content: [], toolCalls: [ToolCall(id: "sum", name: "add", arguments: ["a": 2, "b": 3])])
                : Message(role: .assistant, content: [], toolCalls: [ToolCall(id: "ask", name: "calculator", arguments: ["message": "2 + 3"])])
        }
        let server = makeGreetingServer(), notes = MCPClient("notes", client: "test") { throw SwilError.value("in-process") }
        await notes.setTransport { server.handle($0) ?? [:] }
        let researcher = try await makeResearcher(using: model, notes: notes)
        let reply = try await researcher.respond(AgentInput(text: "What is 2 + 3?", thread: "lab"))
        XCTAssertEqual(reply.text, "OK: calculator\nOK: 5.0")
        XCTAssertEqual(seen.v, ["researcher@lab#1: notes_greet,calculator", "calculator@lab/calculator#2: add",
                                "calculator@lab/calculator#2: add", "researcher@lab#1: notes_greet,calculator"])
    }

    func testChatStreamsAnswersUsesItsTypedToolAndRemembersTheThread() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = MockLLM([
            .toolCall("tip", ["bill": 40, "percent": 20, "people": 2]),
            .respond { r in Message(role: .assistant, content: [.text("Each of you pays " + (toolResults(r).last?.components(separatedBy: "each pays ").last ?? "?"))]) },
            .failure(SwilError.transport("Completion HTTP 529")),                       // retried by the example's RetryPolicy
            .text("You asked me to split a bill."),
        ])
        let out = Locked("")
        try await chat(["Split a 40 bill between two of us with a 20% tip", " ", "What did I ask?"], databasePath: dir.appendingPathComponent("chat.db").path,
                       using: model) { s in out.withValue { $0 += s } }
        XCTAssertEqual(out.v, "Each of you pays 24.00\nYou asked me to split a bill.\n")
        let requests = await model.requests
        XCTAssertEqual(requests.count, 4)
        let schema = try XCTUnwrap(requests[0].tools.first { $0.name == "tip" }).inputSchema.json
        XCTAssertEqual(schema["required"], ["bill"])
        XCTAssertEqual(schema["properties"]["percent"]["description"], "Tip percentage; 15 when not given")
        let replayed = requests[3].messages.filter { $0.role == .user || $0.role == .assistant }.map { m in
            m.content.compactMap { if case .text(let t) = $0 { t } else { nil } }.joined()
        }
        XCTAssertEqual(replayed, ["Split a 40 bill between two of us with a 20% tip", "Each of you pays 24.00", "What did I ask?"])
    }

    func testAgentsExchangeMessageOverA2A() async throws {
        let reply = try await harborReport()
        XCTAssertEqual(reply, "Captain's log — Lookout received: Report in.")
    }
}
