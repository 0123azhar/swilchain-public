@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainBackends
@_spi(Internal) import SwilChainAgents
// SwilChainBackends on their own (FRAMEWORK.md step 4): adapters on a fake host with no studio config, the async entry point,
// BackendAgent over a conversation memory, and the LLM protocol through a test fake (it has no real conformer yet).
import Foundation
import XCTest

/// A host that knows nothing of the studio: fixed settings, scripted CLI output, recorded signals.
final class FakeHost: BackendHost, RunObserver, @unchecked Sendable {
    var lines: [String] = []
    var code: Int32 = 0
    var argsSeen: [[String]] = []
    var signals: [String] = []
    var slept: [Double] = []
    var err = "", why = ""                                       // stderr tail and stop reason the fake process reports
    var turns: [(lines: [String], code: Int32, err: String)] = []  // per-call transcripts, used in order before `lines`
    var stdinSeen: [String] = []
    var snapshot: JSON?                                          // what `afterRun` reports (Codex usage reading)
    var extra: [JSON] = []
    var cancelled = false
    var onStream: (([String]) throws -> Void)?                   // sees the argv while the turn's temporary files exist
    var onSleep: (() -> Void)?                                   // called when a retry starts to wait
    var settingsValue = BackendSettings(models: ["standard": "m-std"], efforts: ["standard": "high"], retry: (2, 5, 60), pool: "fake")

    func binary(_ backend: String) -> String { "/fake/\(backend)" }
    func settings(_ backend: String) -> BackendSettings { settingsValue }
    func nativeTools(_ spec: RunSpec) -> Set<String> { Set(spec.tools) }
    var serverName: String?                                      // nil: the pre-0.3.2 three-argument MCPLaunch, as existing hosts build it
    func mcpCommand(role: String, project: String, run: Int?, actor: String) -> MCPLaunch {
        serverName.map { MCPLaunch(command: "srv", args: [role], env: [:], serverName: $0) } ?? MCPLaunch(command: "srv", args: [role], env: [:])
    }
    func extraMCPServers() -> [JSON] { extra }
    func isCancelled(_ run: Int?) throws -> Bool { cancelled }
    func activity(_ run: Int, _ line: String) { signals.append("activity \(line)") }
    var observer: RunObserver { self }
    func stream(_ args: [String], stdin: String, cwd: String, timeoutS: Double, run: Int?,
                onLine: (String) throws -> Void) throws -> (code: Int32, why: String, err: String) {
        argsSeen.append(args)
        stdinSeen.append(stdin)
        try onStream?(args)
        let t = turns.isEmpty ? (lines: lines, code: code, err: err) : turns.removeFirst()
        for l in t.lines { try onLine(l) }
        return (t.code, why, t.err)
    }
    func sleep(_ seconds: Double) { slept.append(seconds); onSleep?() }
    func rateLimit(_ backend: String, _ info: JSON) throws -> Bool { signals.append("rateLimit \(backend)"); return false }
    func throttled(_ backend: String, resetsAt: Double?, _ why: String) throws { signals.append("throttled \(backend)") }
    func afterRun(_ backend: String) throws -> JSON? { signals.append("afterRun \(backend)"); return snapshot }
    func simulatedPool(_ pool: String, backend: String) { signals.append("pool \(pool)") }
    func simulatedReading(_ pool: String, usedPct: Double, resetsAt: Double, note: String) throws { signals.append("reading \(pool) \(usedPct)") }
}

final class DictStore: SyncKeyValueStore, @unchecked Sendable {
    private let values = Locked<[String: JSON]>([:])
    func get(_ key: String) throws -> JSON { values.v[key] ?? .null }
    func set(_ key: String, _ value: JSON) throws { values.withValue { $0[key] = value } }
    func update(_ key: String, _ edit: (inout JSON) -> Void) throws { values.withValue { edit(&$0[key, default: .null]) } }
}

final class DictConversation: SyncConversationMemory, @unchecked Sendable {
    var turns: [String: [ChatTurn]] = [:], sessions: [String: String] = [:]
    func history(_ thread: String) throws -> [ChatTurn] { turns[thread] ?? [] }
    func append(_ thread: String, _ t: [ChatTurn]) throws { turns[thread, default: []] += t }
    func replace(_ thread: String, _ t: [ChatTurn]) throws { turns[thread] = t }
    func session(_ thread: String) throws -> ChatSession? { nil }
    func resumeId(_ thread: String, backend: String, now: Double) throws -> String? { sessions[thread + "@" + backend] }
    func setSession(_ thread: String, id: String?, backend: String, at: Double) throws { sessions[thread + "@" + backend] = id }
    func clear(_ thread: String) throws { turns[thread] = nil }
}

/// Scripted LLM: answers each request with the next scripted text.
struct FakeLLM: LLM {
    let id = "fake:echo"
    let replies: [String]
    func complete(_ request: CompletionRequest) async throws -> Completion {
        let n = request.messages.filter { $0.role == .user }.count
        let text = replies[min(n, replies.count) - 1]
        return Completion(message: Message(role: .assistant, content: [.text(text)]), stopReason: .endTurn,
                          usage: Usage(input: 3, output: 1), model: "echo")
    }
}

final class BackendsTests: XCTestCase {
    let ok = #"{"type":"result","is_error":false,"result":"hi","session_id":"S","usage":{"input_tokens":2,"output_tokens":1}}"#

    func testClaudeOnAFakeHostUsesInjectedSettingsAndObserver() throws {
        let host = FakeHost()
        host.lines = [#"{"type":"rate_limit_event","rate_limit_info":{}}"#, ok]
        let r = try ClaudeCodeBackend(name: "c", host: host).run(RunSpec(prompt: "p", cwd: "/tmp"), onSession: nil)
        XCTAssertTrue(r.ok)
        XCTAssertEqual(r.text, "hi")
        let a = host.argsSeen[0]
        XCTAssertEqual(a.first, "/fake/c")
        XCTAssertEqual(a[a.firstIndex(of: "--model")! + 1], "m-std")
        XCTAssertEqual(a[a.firstIndex(of: "--effort")! + 1], "high")
        XCTAssertEqual(host.signals, ["rateLimit c"])

        host.lines = [#"{"type":"result","is_error":true,"result":"usage limit reached"}"#]
        let t = try ClaudeCodeBackend(name: "c", host: host).run(RunSpec(prompt: "p", cwd: "/tmp"), onSession: nil)
        XCTAssertTrue(t.throttled)
        XCTAssertEqual(host.signals.last, "throttled c")
    }

    // The CLI names a run that broke off in `subtype`, with `is_error` false and no result. It passed for a run that had nothing to say.
    func testAClaudeRunThatBrokeOffIsAFailure() throws {
        let host = FakeHost(), claude = ClaudeCodeBackend(name: "c", host: host)
        for (line, why) in [(#"{"type":"result","subtype":"error_max_turns","is_error":false,"session_id":"S"}"#, "error_max_turns"),
                            (#"{"type":"result","subtype":"error_during_execution","is_error":false,"errors":["tool crashed","gave up"]}"#, "tool crashed; gave up")] {
            host.lines = [line]
            let r = try claude.run(RunSpec(prompt: "p", cwd: "/tmp"), onSession: nil)
            XCTAssertFalse(r.ok, why)
            XCTAssertEqual(r.error, why)
        }
        host.lines = [#"{"type":"result","subtype":"success","is_error":false,"result":""}"#]
        XCTAssertTrue(try claude.run(RunSpec(prompt: "p", cwd: "/tmp"), onSession: nil).ok)
    }

    func testRetryingReadsItsLimitsFromTheHost() throws {
        let host = FakeHost()
        host.settingsValue.retry = (1, 3, 60)
        host.lines = [#"{"type":"result","is_error":true,"result":"ECONNRESET"}"#]
        let r = try RetryingBackend(ClaudeCodeBackend(name: "c", host: host), host: host).run(RunSpec(prompt: "p", cwd: "/tmp"), onSession: nil)
        XCTAssertFalse(r.ok)
        XCTAssertEqual(r.retries, ["ECONNRESET"])
        XCTAssertEqual(host.slept, [1, 1, 1])                            // one 3 s wait, slept in 1 s slices
    }

    func testSimReadsItsScriptFromTheInjectedStore() throws {
        let host = FakeHost(), store = DictStore()
        try store.set("sim", ["s": ["fail_times": 1]])
        let sim = SimBackend(name: "s", host: host, store: store) { _, data in data["shaped"] = true }
        XCTAssertFalse(try sim.run(RunSpec(prompt: "p", cwd: "/tmp"), onSession: nil).ok)
        XCTAssertEqual(try store.get("sim")["s"]["fail_times"].int, 0)
        var spec = RunSpec(prompt: "p", cwd: "/tmp")
        spec.outSchema = ["type": "object", "properties": ["a": ["type": "string"]]]
        let r = try sim.run(spec, onSession: nil)
        XCTAssertEqual(r.data, ["a": "simulated", "shaped": true])
        XCTAssertEqual(host.signals, ["pool fake", "pool fake", "reading fake 5.0"])
    }

    func testAsyncEntryPointAndBackendAgentResumeTheThread() async throws {
        let host = FakeHost()
        host.lines = [ok]
        let backend = ClaudeCodeBackend(name: "c", host: host)
        let direct = try await backend.run(RunSpec(prompt: "p", cwd: "/tmp"), queue: .global())
        XCTAssertEqual(direct.text, "hi")

        let memory = DictConversation()
        let agent = BackendAgent(name: "helper", backend: backend, base: RunSpec(prompt: "", cwd: "/tmp"), memory: memory)
        let first = try await agent.respond(AgentInput(text: "one", thread: "t"))
        XCTAssertEqual(first.engine, "c")
        _ = try await agent.respond(AgentInput(text: "two", thread: "t"))
        XCTAssertEqual(memory.turns["t"]?.map(\.text), ["one", "hi", "two", "hi"])
        let resumed = host.argsSeen[2]
        XCTAssertEqual(resumed[resumed.firstIndex(of: "--resume")! + 1], "S")   // the second turn resumes the first turn's session
        _ = try await agent.respond(AgentInput(text: "three", thread: "t", fresh: true))
        XCTAssertNil(host.argsSeen[3].firstIndex(of: "--resume"))
    }

    // `AgentInput.data` never reached the CLI, so the agent answered without what it had been given.
    func testABackendAgentPassesOnTheDataOfATurn() async throws {
        let host = FakeHost(), memory = DictConversation()
        host.lines = [ok]
        let agent = BackendAgent(name: "helper", backend: ClaudeCodeBackend(name: "c", host: host), base: RunSpec(prompt: "", cwd: "/tmp"), memory: memory)
        _ = try await agent.respond(AgentInput(text: "Which is late?", thread: "t", data: ["ship": "Jürgen"]))
        _ = try await agent.respond(AgentInput(text: "", thread: "t", data: ["ship": "Ada"]))
        _ = try await agent.respond(AgentInput(text: "Thanks", thread: "t"))
        XCTAssertEqual(host.stdinSeen, ["Which is late?\n\n{\"ship\":\"Jürgen\"}", #"{"ship":"Ada"}"#, "Thanks"])
        XCTAssertEqual(memory.turns["t"]?.filter { $0.role == "user" }.map(\.text), ["Which is late?", #"{"ship":"Ada"}"#, "Thanks"])   // as ToolAgent does
    }

    func testLLMFakeCompletesAndStreamsThroughTheDefault() async throws {
        let llm = FakeLLM(replies: ["first", "second"])
        let req = CompletionRequest(messages: [Message(role: .user, content: [.text("a")]), Message(role: .assistant, content: [.text("first")]),
                                               Message(role: .user, content: [.text("b")])])
        let c = try await llm.complete(req)
        guard case .text(let t) = c.message.content.first else { return XCTFail("no text") }
        XCTAssertEqual(t, "second")
        var events = 0
        for try await e in llm.stream(req) {
            events += 1
            guard case .done(let d) = e else { return XCTFail("expected done") }
            XCTAssertEqual(d.usage.input, 3)
        }
        XCTAssertEqual(events, 1)
    }
}
