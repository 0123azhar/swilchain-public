// FoundationModelsLLM without the model: the transcript a request becomes, the tool stand-ins, and schema conversion.
#if canImport(FoundationModels)
import FoundationModels
import os
@_spi(Internal) import SwilChainCore
@testable @_spi(Internal) import SwilChainFoundationModels
import XCTest

final class FoundationModelsLLMTests: XCTestCase {
    func testTurnSplitsInstructionsHistoryPromptAndKnownResults() throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("FoundationModels needs macOS 26") }
        let turn = try FoundationModelsTurn([
            Message(role: .system, content: [.text("Be brief.")]),
            Message(role: .user, content: [.text("earlier")]),
            Message(role: .assistant, content: [.text("answer")], toolCalls: [ToolCall(id: "c0", name: "add", arguments: ["a": 0, "b": 0])]),
            Message(role: .tool, content: [.text("OK: 0")], toolCallId: "c0"),
            Message(role: .user, content: [.text("Reference data")]),
            Message(role: .user, content: [.text("now"), .json(["x": 1])]),
            Message(role: .assistant, content: [], toolCalls: [ToolCall(id: "c1", name: "add", arguments: ["b": 2, "a": 1])]),
            Message(role: .tool, content: [.text("OK: 3")], toolCallId: "c1"),
        ])
        XCTAssertEqual(turn.instructions, "Be brief.")
        XCTAssertEqual(turn.prompt, "Reference data\n\nnow\n{\"x\":1}")
        XCTAssertEqual(turn.known, [ToolStandIn.key("add", ["a": 1, "b": 2]): "OK: 3"])
        guard turn.history.count == 4, case .prompt = turn.history[0], case .response = turn.history[1],
              case .toolCalls(let calls) = turn.history[2], case .toolOutput(let output) = turn.history[3] else { return XCTFail("\(turn.history)") }
        XCTAssertEqual([calls.first?.toolName, output.toolName, output.id], ["add", "add", "c0"])
        XCTAssertThrowsError(try FoundationModelsTurn([Message(role: .system, content: [.text("no question")])]))
    }

    func testStandInsAnswerKnownCallsAndStopAtNewOnes() async throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("FoundationModels needs macOS 26") }
        let spec = ToolSpec(name: "add", description: "Add", inputSchema: .object([ToolParam(name: "a", type: "integer"), ToolParam(name: "b", type: "integer")]))
        let calls = OSAllocatedUnfairLock<[ToolCall]>(initialState: [])
        let tool = try ToolStandIn(spec: spec, known: [ToolStandIn.key("add", ["a": 1, "b": 2]): "OK: 3"], calls: calls)
        let known = try await tool.call(arguments: GeneratedContent(json: #"{"b": 2, "a": 1}"#))
        XCTAssertEqual(known, "OK: 3")
        do {
            _ = try await tool.call(arguments: GeneratedContent(json: #"{"a": 4, "b": 5}"#))
            XCTFail("answered a call without a result")
        } catch is ToolStandIn.Stop {}
        XCTAssertEqual(calls.withLock { $0 }.map { "\($0.name) \($0.arguments.dump())" }, [#"add {"a":4,"b":5}"#])
        let transcript = try FoundationModelsTurn([Message(role: .system, content: [.text("Sys")]), Message(role: .user, content: [.text("q")])])
            .transcript(tools: [tool])
        guard transcript.count == 1, case .instructions(let head) = transcript[0] else { return XCTFail("\(transcript)") }
        XCTAssertEqual(head.toolDefinitions.map(\.name), ["add"])
    }

    func testSchemasCoverObjectsArraysChoicesAndScalars() throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("FoundationModels needs macOS 26") }
        let schema: JSON = ["type": "object", "required": ["query"], "properties": [
            "query": ["type": "string", "description": "What to find"], "limit": ["type": "integer"], "exact": ["type": "boolean"],
            "score": ["type": ["number", "null"]], "mode": ["type": "string", "enum": ["fast", "deep"]],
            "tags": ["type": "array", "items": ["type": "string"]], "filter": ["type": "object", "properties": ["since": ["type": "string"]]]]]
        XCTAssertNoThrow(try GenerationSchema(root: FoundationModelsSchema.dynamic(schema, name: "search"), dependencies: []))
        XCTAssertNoThrow(try GenerationSchema(root: FoundationModelsSchema.dynamic(["type": "object", "properties": [:]], name: "none"), dependencies: []))
    }
}
#endif
