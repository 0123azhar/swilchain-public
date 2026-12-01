// Uses every product through its public API only and prints one OK line, or FAIL with each difference and exit status 1.
// It needs no credentials, network or model. On an SDK with FoundationModels it also creates the on-device model's adapter.
import Foundation
import SwilChainA2A
import SwilChainAgents
import SwilChainBackends
import SwilChainCore
import SwilChainEmbed
import SwilChainFoundationModels
import SwilChainHTTP
import SwilChainMCP
import SwilChainMemory
import SwilChainRAG
import SwilChainStore
import SwilChainTools
import SwilChainTrace

var problems: [String] = []
@MainActor func expect(_ ok: Bool, _ problem: @autoclosure () -> String) { if !ok { problems.append(problem()) } }

// The README's offline model: asks for `add` once, then answers with its result.
struct FixtureLLM: LLM {
    var id: String { "fixture:add" }
    func complete(_ request: CompletionRequest) async throws -> Completion {
        let message: Message
        if let result = request.messages.last, result.role == .tool, case .text(let sum)? = result.content.first {
            message = Message(role: .assistant, content: [.text("2 + 3 = \(sum)")])
        } else {
            message = Message(role: .assistant, content: [], toolCalls: [ToolCall(id: "call-1", name: "add", arguments: ["a": 2, "b": 3])])
        }
        return Completion(message: message, stopReason: message.toolCalls.isEmpty ? .endTurn : .toolUse, usage: Usage(), model: id)
    }
}

let add = FunctionTool(name: "add", desc: "Adds two integers.",
                       params: [ToolParam(name: "a", type: "integer", range: -1000...1000),
                                ToolParam(name: "b", type: "integer", range: -1000...1000)]) { args in
    String(args["a"].int + args["b"].int)
}
let answer = try await ToolAgent(name: "calculator", llm: FixtureLLM(), tools: [add]).respond(AgentInput(text: "What is 2 + 3?", thread: "t-1")).text
expect(answer == "2 + 3 = 5", "tool agent answered \(answer.debugDescription)")

// Capture the same turn, explain its tool execution offline, and retry a busy read-only tool once.
struct BusyOnce: Tool {
    let name = "busy", description = "Busy on the first call.", params: [ToolParam] = []
    var inputSchema: JSONSchema { .object(params) }
    var hints: ToolHints { ToolHints(readOnly: true) }
    let calls = Counter()
    final class Counter: @unchecked Sendable {     // unchecked: touched by one tool call at a time in this smoke test
        var n = 0
    }
    func call(_ args: JSON) async throws -> String {
        calls.n += 1
        if calls.n == 1 { throw RetryableToolError("busy") }
        return "OK: done"
    }
}
let capture = CaptureSession(scenario: "smoke", privacy: CapturePrivacy(safeNames: ["calculator", "add"]))
_ = try await capture.run { try await ToolAgent(name: "calculator", llm: FixtureLLM(), tools: [add]).respond(AgentInput(text: "2 + 3?", thread: "t-1")) }
let saved = try CaptureArtifact.decode(capture.finalize().jsonData())
let execution = try saved.single(.toolStarted)
expect(saved.why(execution.id).chain.map(\.kind) == [.toolRequested, .modelResponded, .modelRequested, .turnStarted],
       "capture why gave \(saved.why(execution.id))")
expect(saved.totals.toolExecutions == 1 && saved.findings.isEmpty, "capture totals \(saved.totals), findings \(saved.findings)")
let busy = BusyOnce()
let retried = try await ToolAgent(name: "r", llm: MockLLM([.toolCall("busy"), .text("ok")]), tools: [busy],
                                  middleware: [ToolRetryPolicy(tools: ["busy"], maxAttempts: 2)]).respond(AgentInput(text: "go", thread: "t"))
expect(retried.text == "ok" && busy.calls.n == 2, "tool retry ran \(busy.calls.n) times")

let folder = FileManager.default.temporaryDirectory.appendingPathComponent("swilchain-smoke-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
let databasePath = folder.appendingPathComponent("index.db").path
let database = SQLiteDatabase(path: { databasePath }) { connection in
    guard connection.exec(SQLiteRetriever.ddl) else { throw SwilError.runtime(connection.errorMessage) }
}
let index = SQLiteRetriever(db: database)
try index.ingest(scope: "harbor", source: "field-notes", text: "The lighthouse flashes amber every ten seconds.",
                 kind: "note", title: "Harbor lights", revision: "1", sdk: "", ttlDays: nil)
let hits = try index.search(RetrievalQuery(text: "lighthouse amber", scopes: ["harbor"]))
expect(hits.first.map { ($0.source, $0.title, $0.id > 0) } ?? ("", "", false) == ("field-notes", "Harbor lights", true),
       "retrieval returned \(hits.map { "\($0.id) \($0.source)" })")
try? FileManager.default.removeItem(at: folder)

let json = #"{"a":[1,2.5,"x",null,true]}"#
expect(JSON.parse(json)?.dump() == json, "JSON round trip gave \(JSON.parse(json)?.dump() ?? "nil")")
expect(JSON.parse("01") == nil, "JSON.parse accepted 01")

actor Exported { var spans = 0; func add(_ n: Int) { spans += n } }
let exported = Exported()
let tracer = OpenTelemetryTracer(serviceName: "smoke", flushInterval: .seconds(3600)) { body in
    await exported.add(body.dump().components(separatedBy: "\"spanId\"").count - 1)
}
let span = await tracer.openSpan("tool", "add", SpanAttributes(), parent: nil, started: nil)
await tracer.closeSpan(span, SpanEnd(ok: true))
try await tracer.flush()
let exportedSpans = await exported.spans
expect(exportedSpans == 1, "telemetry flush exported \(exportedSpans) spans")

// The built-in web downloader with a client-chosen User-Agent, and the stored default, both usable as a WebTools.Fetch.
let ownAgent: WebTools.Fetch = WebTools.httpFetch(userAgent: "Smoke/1")
let stockAgent: WebTools.Fetch = WebTools.httpFetch
_ = (WebTools(fetch: ownAgent), WebTools(fetch: stockAgent), WebDocumentLoader(approvedDomains: { [] }, userAgent: "Smoke/1"))

// A host's own MCP server name, and activity lines that show its tools without the prefix.
expect(MCPLaunch(command: "srv", args: [], env: [:]).serverName == MCPLaunch.defaultServerName, "MCPLaunch default name changed")
let named = MCPLaunch(command: "srv", args: [], env: [:], serverName: "smoke")
let toolLine = #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"mcp__smoke__file_read","input":{"path":"a"}}]}}"#
expect(StreamSummary.line(toolLine, hostServer: named.serverName) == "🔧 file_read a", "StreamSummary hostServer")
let summarize: (String) -> String? = StreamSummary.line                       // 0.3.x function references still resolve
let launch: (String, [String], [String: String]) -> MCPLaunch = MCPLaunch.init(command:args:env:)
expect(summarize(toolLine) == "🔧 mcp__smoke__file_read a" && launch("srv", [], [:]).serverName == "studio", "0.3.x references")

// One public type from each remaining product, so a product that stops exporting it fails to build here.
let linked: [Any.Type] = [A2AServer.self, ClaudeCodeBackend.self, CoreMLEmbedder.self, HTTPServer.self, MCPClient.self,
                          RetrieverMemory.self, AgentTerm.self, SQLiteCheckpointer.self]
var apple = "not in this SDK"
#if canImport(FoundationModels)
if #available(macOS 26.0, *) {
    apple = FoundationModelsLLM().id
    expect(apple == "apple:foundation-models", "FoundationModelsLLM.id is \(apple)")
} else { apple = "needs macOS 26" }
#endif

if problems.isEmpty {
    print("OK: public consumer: tool agent, capture and tool retry, retrieval, JSON, telemetry flush, \(linked.count + 5) products linked, FoundationModelsLLM \(apple)")
} else {
    print("FAIL: public consumer: " + problems.joined(separator: "; "))
    exit(1)
}
