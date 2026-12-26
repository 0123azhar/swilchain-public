// FoundationModelsLLM without the model: the transcript a request becomes, the tool stand-ins, and schema conversion.
#if canImport(FoundationModels)
import FoundationModels
import os
@_spi(Internal) import SwilChainCore
@testable @_spi(Internal) import SwilChainFoundationModels
import XCTest

final class FoundationModelsLLMTests: XCTestCase {
    func testTurnSplitsInstructionsHistoryPromptAndKnownResults() throws {
        guard #available(macOS 26.0, iOS 26.0, *) else { throw XCTSkip("FoundationModels needs macOS 26 or iOS 26") }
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
        XCTAssertEqual(turn.known, [ToolStandIn.key("add", ["a": 1, "b": 2]): ["OK: 3"]])
        guard turn.history.count == 4, case .prompt = turn.history[0], case .response = turn.history[1],
              case .toolCalls(let calls) = turn.history[2], case .toolOutput(let output) = turn.history[3] else { return XCTFail("\(turn.history)") }
        XCTAssertEqual([calls.first?.toolName, output.toolName, output.id], ["add", "add", "c0"])
        XCTAssertThrowsError(try FoundationModelsTurn([Message(role: .system, content: [.text("no question")])]))
    }

    func testStandInsAnswerKnownCallsAndStopAtNewOnes() async throws {
        guard #available(macOS 26.0, iOS 26.0, *) else { throw XCTSkip("FoundationModels needs macOS 26 or iOS 26") }
        let spec = ToolSpec(name: "add", description: "Add", inputSchema: .object([ToolParam(name: "a", type: "integer"), ToolParam(name: "b", type: "integer")]))
        let calls = OSAllocatedUnfairLock<[ToolCall]>(initialState: [])
        let tool = try ToolStandIn(spec: spec, known: OSAllocatedUnfairLock(initialState: [ToolStandIn.key("add", ["a": 1, "b": 2]): ["OK: 3"]]), calls: calls)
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

    func testRepeatedIdenticalCallsReplayTheirOwnResults() async throws {
        guard #available(macOS 26.0, iOS 26.0, *) else { throw XCTSkip("FoundationModels needs macOS 26 or iOS 26") }
        // The third step of "roll twice": the agent answered the model's first roll() with 4 and its second with 2.
        let turn = try FoundationModelsTurn([
            Message(role: .user, content: [.text("Roll twice")]),
            Message(role: .assistant, content: [], toolCalls: [ToolCall(id: "c1", name: "roll", arguments: [:])]),
            Message(role: .tool, content: [.text("4")], toolCallId: "c1"),
            Message(role: .assistant, content: [], toolCalls: [ToolCall(id: "c2", name: "roll", arguments: [:])]),
            Message(role: .tool, content: [.text("2")], toolCallId: "c2"),
        ])
        let calls = OSAllocatedUnfairLock<[ToolCall]>(initialState: [])
        let roll = try ToolStandIn(spec: ToolSpec(name: "roll", description: "Roll a die", inputSchema: .object([])),
                                   known: OSAllocatedUnfairLock(initialState: turn.known), calls: calls)
        var replayed: [String] = []
        for _ in 0..<3 {
            do { replayed.append(try await roll.call(arguments: GeneratedContent(json: "{}"))) } catch is ToolStandIn.Stop { replayed.append("stop") }
        }
        XCTAssertEqual(replayed, ["4", "2", "stop"])                     // a third roll is new, so it goes back to the agent
        XCTAssertEqual(calls.withLock { $0 }.map(\.name), ["roll"])
    }

    func testCancelledCallNeverReachesTheModel() async throws {
        guard #available(macOS 26.0, iOS 26.0, *) else { throw XCTSkip("FoundationModels needs macOS 26 or iOS 26") }
        let call = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await FoundationModelsLLM().complete(CompletionRequest(messages: [Message(role: .user, content: [.text("hi")])]))
        }
        do {
            _ = try await call.value
            XCTFail("a cancelled call answered")
        } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
    }

    // Cancelled after the call started but before the model runs: during the availability query, which took 55 ms to seconds
    // on a Mac. The query's answer is ignored, so the call neither reports it nor opens a session.
    func testCallCancelledDuringTheAvailabilityQueryNeverReachesTheModel() async throws {
        guard #available(macOS 26.0, iOS 26.0, *) else { throw XCTSkip("FoundationModels needs macOS 26 or iOS 26") }
        let queries = OSAllocatedUnfairLock(initialState: 0)
        let llm = FoundationModelsLLM { () -> SystemLanguageModel.Availability in
            queries.withLock { $0 += 1 }
            withUnsafeCurrentTask { $0?.cancel() }                     // the caller cancels while the query runs
            return .unavailable(.modelNotReady)
        }
        let call = Task { try await llm.complete(CompletionRequest(messages: [Message(role: .user, content: [.text("hi")])])) }
        do {
            _ = try await call.value
            XCTFail("a cancelled call answered")
        } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertEqual(queries.withLock { $0 }, 1)
    }

    func testUnavailableModelThrowsItsReason() async throws {
        guard #available(macOS 26.0, iOS 26.0, *) else { throw XCTSkip("FoundationModels needs macOS 26 or iOS 26") }
        guard case .unavailable(let reason) = SystemLanguageModel.default.availability else { throw XCTSkip("the on-device model is ready on this Mac") }
        do {
            _ = try await FoundationModelsLLM().complete(CompletionRequest(messages: [Message(role: .user, content: [.text("hi")])]))
            XCTFail("an unavailable model answered")
        } catch { XCTAssertEqual("\(error)", "Apple Foundation Models are unavailable: \(reason)") }
    }

    func testSchemasCoverObjectsArraysChoicesAndScalars() throws {
        guard #available(macOS 26.0, iOS 26.0, *) else { throw XCTSkip("FoundationModels needs macOS 26 or iOS 26") }
        let schema: JSON = ["type": "object", "required": ["query"], "properties": [
            "query": ["type": "string", "description": "What to find"], "limit": ["type": "integer"], "exact": ["type": "boolean"],
            "score": ["type": ["number", "null"]], "mode": ["type": "string", "enum": ["fast", "deep"]],
            "tags": ["type": "array", "items": ["type": "string"]], "filter": ["type": "object", "properties": ["since": ["type": "string"]]]]]
        XCTAssertNoThrow(try GenerationSchema(root: FoundationModelsSchema.dynamic(schema, name: "search"), dependencies: []))
        XCTAssertNoThrow(try GenerationSchema(root: FoundationModelsSchema.dynamic(["type": "object", "properties": [:]], name: "none"), dependencies: []))
    }
}
#endif
