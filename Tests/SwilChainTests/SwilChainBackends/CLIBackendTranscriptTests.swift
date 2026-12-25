@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainBackends
// The CLI adapters on synthetic transcripts, with no provider login. FakeHost feeds lines straight to each parser. ProcessHost
// runs a /bin/sh stand-in through CLIStream, the way a real host does, so argv, stdin, cwd, cancellation and process cleanup are real.
// Provider differences are deliberate and spelled out per test: Claude answers from its `result` line, Codex from the last agent
// message (or its -o file) and Gemini from every assistant message joined. Claude alone reports cost, and Gemini takes its prompt
// in argv.
import Foundation
import XCTest

func jsonl(_ events: [JSON]) -> [String] { events.map { $0.dump() } }

/// A host that runs a real process through CLIStream, the way a host app does. Every backend name maps to the same script.
final class ProcessHost: BackendHost, RunObserver {
    let bin: String
    let cancelled = Locked(false)
    let log = Locked<[String]>([])
    init(bin: String) { self.bin = bin }

    func binary(_ backend: String) -> String { bin }
    func settings(_ backend: String) -> BackendSettings { BackendSettings(models: ["standard": "m-std"], efforts: ["standard": "low"]) }
    func nativeTools(_ spec: RunSpec) -> Set<String> { Set(spec.tools) }
    func mcpCommand(role: String, project: String, run: Int?, actor: String) -> MCPLaunch { MCPLaunch(command: "srv", args: [role], env: [:]) }
    func extraMCPServers() -> [JSON] { [] }
    func isCancelled(_ run: Int?) throws -> Bool { cancelled.v }
    func activity(_ run: Int, _ line: String) { log.withValue { $0.append(line) } }
    var observer: any RunObserver { self }
    func stream(_ args: [String], stdin: String, cwd: String, timeoutS: Double, run: Int?,
                onLine: (String) throws -> Void) throws -> (code: Int32, why: String, err: String) {
        let log: ((String) -> Void)? = run.map { r in { line in self.activity(r, line) } }
        return try CLIStream.run(args, stdin: stdin, cwd: cwd, timeoutS: timeoutS, env: CLIStream.childEnv(paidAPIAuthorized: false),
                                 activity: log, isCancelled: { try self.isCancelled(run) }, onLine: onLine)
    }
    func sleep(_ seconds: Double) {}
    func rateLimit(_ backend: String, _ info: JSON) throws -> Bool { false }
    func throttled(_ backend: String, resetsAt: Double?, _ why: String) throws { log.withValue { $0.append("throttled \(backend)") } }
    func afterRun(_ backend: String) throws -> JSON? { nil }
    func simulatedPool(_ pool: String, backend: String) {}
    func simulatedReading(_ pool: String, usedPct: Double, resetsAt: Double, note: String) throws {}
}

final class CLIBackendTranscriptTests: Base {
    let schema: JSON = ["type": "object", "properties": ["summary": ["type": "string"]], "required": ["summary"]]

    /// An executable stand-in CLI in `tmp`: it records argv (one per line), stdin, cwd and its pid, then runs `body`.
    func fakeCLI(_ name: String, _ body: String) throws -> String {
        let path = Files.join(tmp, name)
        try Files.write(path, """
        #!/bin/sh
        d='\(tmp)'
        printf '%s\\n' "$@" > "$d/args.txt"
        cat > "$d/stdin.txt"
        pwd -P > "$d/cwd.txt"
        echo $$ > "$d/pid"
        \(body)

        """)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        return path
    }

    /// True once the process whose pid is in `file` no longer exists.
    func exited(_ file: String) -> Bool {
        guard let pid = Int32(Files.read(Files.join(tmp, file))?.trimmed ?? "") else { return false }
        let end = Date().addingTimeInterval(5)
        while Date() < end {
            if kill(pid, 0) != 0 { return true }
            usleep(20_000)
        }
        return false
    }

    func assertCancelled(_ work: () throws -> RunResult, _ line: UInt = #line) {
        XCTAssertThrowsError(try work(), line: line) { e in
            guard case SwilError.cancelled = e else { return XCTFail("expected cancelled, got \(e)", line: line) }
        }
    }

    func value(_ args: [String], after flag: String) -> String? {
        args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
    }

    // MARK: Codex

    func testCodexNewTurnArgumentsStdinSessionUsageAndTools() throws {
        let host = FakeHost()
        host.settingsValue.efforts = ["standard": "minimal"]            // Codex rejects "minimal": the adapter sends "low"
        host.settingsValue.featuresOff = ["apps"]
        host.extra = [["id": "docs", "url": "http://127.0.0.1:9/mcp"], ["id": "local", "command": "x", "args": ["--y"], "env": ["B": "2", "A": "1"]]]
        var schemaSent: JSON?
        host.onStream = { args in schemaSent = JSON.parse(Files.read(self.value(args, after: "--output-schema") ?? "")) }
        host.lines = jsonl([
            ["type": "thread.started", "thread_id": "th-1"],
            ["type": "turn.started"],
            ["type": "item.completed", "item": ["id": "r0", "type": "reasoning", "text": "Check the file"]],
            ["type": "item.completed", "item": ["id": "m0", "type": "agent_message", "text": "Looking at the file first."]],
            ["type": "item.started", "item": ["id": "c1", "type": "command_execution", "command": "cat a.txt"]],
            ["type": "item.completed", "item": ["id": "c1", "type": "command_execution", "command": "cat a.txt",
                                                "aggregated_output": "cat: a.txt: No such file", "exit_code": 1, "status": "failed"]],
            ["type": "item.started", "item": ["id": "t1", "type": "mcp_tool_call", "server": "studio", "tool": "file_read", "arguments": ["path": "a.txt"]]],
            ["type": "item.completed", "item": ["id": "t1", "type": "mcp_tool_call", "server": "studio", "tool": "file_read", "status": "completed",
                                                "result": ["content": [["type": "text", "text": "OK"]]]]],
            ["type": "item.completed", "item": ["id": "m1", "type": "agent_message", "text": #"{"summary":"done"}"#]],
            ["type": "turn.completed", "usage": ["input_tokens": 500, "cached_input_tokens": 300, "output_tokens": 20]],
        ]) + ["a non-JSON warning line"]
        var spec = RunSpec(prompt: "Fix it", cwd: tmp)
        spec.system = "Be brief."; spec.outSchema = schema; spec.tools = ["read"]; spec.mcpRole = "engineer"; spec.workId = 7
        let sessions = Locked<[String]>([])
        let r = try CodexBackend(name: "codex", host: host).run(spec) { s in sessions.withValue { $0.append(s) } }

        XCTAssertTrue(r.ok, r.error)
        XCTAssertEqual(r.text, #"{"summary":"done"}"#)                    // the last agent message, not the progress note
        XCTAssertEqual(r.data, ["summary": "done"])
        XCTAssertEqual(r.sessionId, "th-1")
        XCTAssertEqual(sessions.v, ["th-1"])
        XCTAssertEqual(r.usage, ["input": 200, "cached": 300, "output": 20])   // input excludes the cached part
        XCTAssertNil(r.costUsd)                                                 // Codex reports no cost
        XCTAssertEqual(r.model, "m-std")
        XCTAssertEqual(r.tools.map { $0["name"].s }, ["shell: cat a.txt", "mcp__studio__file_read"])
        XCTAssertEqual(r.tools.map { $0["error"].str }, ["cat: a.txt: No such file", nil])
        XCTAssertTrue(r.tools.allSatisfy { $0["start"].optDbl != nil && $0["end"].optDbl != nil })
        XCTAssertEqual(host.stdinSeen, ["Be brief.\n\nFix it"])
        XCTAssertEqual(host.signals, ["afterRun codex"])
        XCTAssertEqual(schemaSent, schema)

        let a = host.argsSeen[0]
        XCTAssertEqual(Array(a.prefix(5)), ["/fake/codex", "exec", "--json", "--ignore-user-config", "--skip-git-repo-check"])
        XCTAssertEqual(value(a, after: "-m"), "m-std")
        XCTAssertEqual(Array(a.suffix(5)), ["-C", tmp, "-s", "read-only", "-"])
        for opt in [#"model_reasoning_effort="low""#, "features.apps=false", #"mcp_servers.studio.command="srv""#,
                    #"mcp_servers.studio.args=["engineer"]"#, "mcp_servers.studio.env={}", "mcp_servers.studio.tool_timeout_sec=1800", "mcp_servers.docs.tool_timeout_sec=1800", #"mcp_servers.studio.default_tools_approval_mode="approve""#,
                    #"mcp_servers.docs.url="http://127.0.0.1:9/mcp""#, #"mcp_servers.docs.default_tools_approval_mode="approve""#,
                    #"mcp_servers.local.command="x""#, #"mcp_servers.local.args=["--y"]"#, #"mcp_servers.local.env={A="1", B="2"}"#] {
            XCTAssertTrue(a.contains(opt), opt)
        }
        XCTAssertFalse(a.contains("--ephemeral"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: (value(a, after: "-o")! as NSString).deletingLastPathComponent))  // temp files go
    }

    func testCodexResumedTurnUsesExecResumeAndPrefersTheLastMessageFile() throws {
        let host = FakeHost()
        host.settingsValue.models["cheap"] = "m-cheap"
        host.onStream = { args in try Files.write(self.value(args, after: "-o")!, "OK from file\n") }
        host.lines = jsonl([["type": "item.completed", "item": ["id": "m", "type": "agent_message", "text": "OK streamed"]],
                            ["type": "turn.completed", "usage": ["input_tokens": 10, "cached_input_tokens": 0, "output_tokens": 2]]])
        var spec = RunSpec(prompt: "Reply OK", cwd: tmp)
        spec.tier = "cheap"; spec.resumeId = "th-1"; spec.persist = false; spec.effort = "high"; spec.tools = ["web", "write"]
        let sessions = Locked<[String]>([])
        let r = try CodexBackend(name: "codex", host: host).run(spec) { s in sessions.withValue { $0.append(s) } }

        XCTAssertTrue(r.ok, r.error)
        XCTAssertEqual(r.text, "OK from file")
        XCTAssertEqual(r.sessionId, "th-1")                              // no thread.started: the resumed id stands
        XCTAssertEqual(sessions.v, [])
        XCTAssertEqual(r.model, "m-cheap")
        let a = host.argsSeen[0]
        XCTAssertEqual(Array(a.prefix(3)), ["/fake/codex", "exec", "resume"])
        XCTAssertEqual(Array(a.suffix(4)), ["-c", #"sandbox_mode="workspace-write""#, "th-1", "-"])
        for opt in ["--ephemeral", #"web_search="live""#, #"model_reasoning_effort="high""#] { XCTAssertTrue(a.contains(opt), opt) }
        for flag in ["-C", "-s", "--output-schema"] { XCTAssertFalse(a.contains(flag), flag) }   // `exec resume` takes neither -C nor -s
        XCTAssertEqual(host.stdinSeen, ["Reply OK"])
    }

    func testCodexFailuresClassifyExitsLimitsLoginsAndIncompleteTranscripts() throws {
        func run(_ lines: [JSON], code: Int32 = 1, err: String = "", why: String = "", snapshot: JSON? = nil) throws -> (RunResult, [String]) {
            let host = FakeHost()
            host.lines = jsonl(lines); host.code = code; host.err = err; host.why = why; host.snapshot = snapshot
            return (try CodexBackend(name: "codex", host: host).run(RunSpec(prompt: "p", cwd: tmp), onSession: nil), host.signals)
        }
        let started: JSON = ["type": "thread.started", "thread_id": "th-2"]

        var (r, signals) = try run([], code: 2, err: "error: unknown model")             // nonzero exit, stderr only
        XCTAssertEqual([r.ok, r.throttled, r.needsAuth], [false, false, false])
        XCTAssertEqual(r.error, "error: unknown model")
        XCTAssertEqual(r.usage, [:])

        (r, _) = try run([started, ["type": "item.completed", "item": ["id": "m", "type": "agent_message", "text": "partial"]]], code: 0)
        XCTAssertFalse(r.ok)                                             // no turn.completed: incomplete, even with exit 0
        XCTAssertEqual(r.error, "exit 0")
        XCTAssertEqual(r.text, "partial")
        XCTAssertEqual(r.sessionId, "th-2")

        (r, signals) = try run([started, ["type": "turn.failed", "error": ["message": "You've hit your usage limit."]]],
                               snapshot: ["primary": ["resetsAt": 1234]])
        XCTAssertTrue(r.throttled)                                       // message only: the reading's reset time, and the observer hears it
        XCTAssertEqual(r.resetsAt, 1234)
        XCTAssertEqual(signals, ["afterRun codex", "throttled codex"])

        (r, signals) = try run([["type": "error", "message": "stream disconnected before completion"]], snapshot: ["throttled_until": 5678])
        XCTAssertTrue(r.throttled)                                       // the service's reading says limited: the host already knows
        XCTAssertEqual(r.resetsAt, 5678)
        XCTAssertEqual(signals, ["afterRun codex"])

        (r, _) = try run([["type": "error", "message": "401 Unauthorized"]], snapshot: ["throttled_until": 5678])
        XCTAssertEqual([r.needsAuth, r.throttled], [true, false])        // a login problem is never reported as a limit

        (r, _) = try run([started], code: -15, why: "timeout")
        XCTAssertEqual(r.error, "timeout")
    }

    // Codex reports every lost connection as an `error` and connects again by itself. A turn that it then finished had failed for us, and
    // because the message names a broken stream, the whole turn was run once more: its edits and its tokens twice. Both transcripts are
    // what Codex 0.169.0 wrote when a local stand-in for its service broke the connection.
    func testACodexTurnThatRecoveredALostConnectionIsNotAFailure() throws {
        func lost(_ n: Int, of max: Int) -> JSON {
            ["type": "error", "message": "Reconnecting... \(n)/\(max) (stream disconnected before completion: stream closed before response.completed)"]
        }
        let host = FakeHost()
        host.lines = jsonl([
            ["type": "thread.started", "thread_id": "th-4"], ["type": "turn.started"], lost(1, of: 5), lost(2, of: 5),
            ["type": "item.completed", "item": ["id": "item_1", "type": "agent_message", "text": "OK"]],
            ["type": "turn.completed", "usage": ["input_tokens": 5, "cached_input_tokens": 0, "output_tokens": 1]],
        ])
        let r = try RetryingBackend(CodexBackend(name: "codex", host: host), host: host).run(RunSpec(prompt: "p", cwd: tmp), onSession: nil)
        XCTAssertTrue(r.ok, r.error)
        XCTAssertEqual([r.text, r.error], ["OK", ""])
        XCTAssertEqual(r.usage, ["input": 5, "cached": 0, "output": 1])
        XCTAssertEqual(host.argsSeen.count, 1, "the turn ran again")

        // When it gives up, `turn.failed` says why. After several lost connections it was cut off, and a limit was not seen as one.
        let last = "You've hit your usage limit. Try again later."
        host.code = 1
        host.lines = jsonl([["type": "thread.started", "thread_id": "th-5"], ["type": "turn.started"]] + (1...5).map { lost($0, of: 5) }
            + [["type": "error", "message": J(last)], ["type": "turn.failed", "error": ["message": J(last)]]])
        let failed = try CodexBackend(name: "codex", host: host).run(RunSpec(prompt: "p", cwd: tmp), onSession: nil)
        XCTAssertEqual([failed.ok, failed.throttled], [false, true])
        XCTAssertTrue(failed.error.hasPrefix(last), failed.error)
    }

    // MARK: Gemini

    func testGeminiNewTurnSettingsPromptSessionUsageAndTools() throws {
        let host = FakeHost()
        host.extra = [["id": "docs", "url": "http://127.0.0.1:9/mcp"]]
        var settingsSent: JSON?
        host.onStream = { args in
            let path = args.first { $0.hasPrefix("GEMINI_CLI_SYSTEM_SETTINGS_PATH=") }.map { String($0.dropFirst(32)) } ?? ""
            settingsSent = JSON.parse(Files.read(path))
        }
        host.lines = jsonl([
            ["type": "init", "session_id": "g-1", "model": "gemini-x"],
            ["type": "message", "role": "user", "content": "Summarize"],
            ["type": "message", "role": "assistant", "content": #"{"summary":"#, "delta": true],
            ["type": "tool_use", "tool_name": "read_file", "tool_id": "rf1", "parameters": ["path": "a.txt"]],
            ["type": "tool_result", "tool_id": "rf1", "status": "success", "output": "hello"],
            ["type": "message", "role": "assistant", "content": #""hello"}"#, "delta": true],
            ["type": "result", "status": "success", "stats": ["input_tokens": 40, "output_tokens": 6, "cached": 10]],
        ])
        var spec = RunSpec(prompt: "Summarize", cwd: tmp)
        spec.system = "Be brief."; spec.outSchema = schema; spec.mcpRole = "engineer"
        let sessions = Locked<[String]>([])
        let r = try GeminiBackend(name: "gemini", host: host).run(spec) { s in sessions.withValue { $0.append(s) } }

        XCTAssertTrue(r.ok, r.error)
        XCTAssertEqual(r.text, #"{"summary":"hello"}"#)                  // every assistant message joined, across tool calls
        XCTAssertEqual(r.data, ["summary": "hello"])
        XCTAssertEqual(r.sessionId, "g-1")
        XCTAssertEqual(sessions.v, ["g-1"])
        XCTAssertEqual(r.usage, ["input": 40, "cached": 10, "output": 6])
        XCTAssertNil(r.costUsd)
        XCTAssertEqual(r.tools.map { $0["name"].s }, ["read_file"])
        XCTAssertNil(r.tools[0]["error"].str)
        XCTAssertNotNil(r.tools[0]["end"].optDbl)
        XCTAssertEqual(host.stdinSeen, [""])                             // the prompt travels in argv
        let a = host.argsSeen[0]
        XCTAssertEqual(a[0], "/usr/bin/env")
        XCTAssertTrue(a[1].hasPrefix("GEMINI_CLI_SYSTEM_SETTINGS_PATH="))
        XCTAssertEqual(Array(a[2...]), ["/fake/gemini", "-p", "Be brief.\n\nSummarize\n\nReturn only valid JSON matching this schema:\n" + schema.dump(),
                                        "--output-format", "stream-json", "--model", "m-std", "--approval-mode", "yolo"])
        XCTAssertEqual(settingsSent, ["mcpServers": ["studio": ["command": "srv", "args": ["engineer"], "env": [:], "trust": true],
                                                     "docs": ["url": "http://127.0.0.1:9/mcp", "type": "http", "trust": true]]])
        XCTAssertFalse(FileManager.default.fileExists(atPath: String(a[1].dropFirst(32))))
    }

    func testGeminiResumedTurnKeepsTheSessionAndRecordsAFailedTool() throws {
        let host = FakeHost()
        host.lines = jsonl([
            ["type": "tool_use", "tool_name": "run_shell_command", "tool_id": "s1", "parameters": ["command": "make"]],
            ["type": "tool_result", "tool_id": "s1", "status": "error", "error": ["type": "tool_error", "message": "permission denied"]],
            ["type": "message", "role": "assistant", "content": "Could not build.", "delta": true],
            ["type": "result", "status": "success", "stats": ["input_tokens": 5, "output_tokens": 3]],
        ])
        var spec = RunSpec(prompt: "Build", cwd: tmp)
        spec.resumeId = "g-1"
        let sessions = Locked<[String]>([])
        let r = try GeminiBackend(name: "gemini", host: host).run(spec) { s in sessions.withValue { $0.append(s) } }
        XCTAssertTrue(r.ok, r.error)
        XCTAssertEqual(r.text, "Could not build.")
        XCTAssertEqual(r.sessionId, "g-1")
        XCTAssertEqual(sessions.v, [])
        XCTAssertEqual(Array(host.argsSeen[0].suffix(2)), ["--resume", "g-1"])
        XCTAssertEqual(r.tools.map { $0["error"].str }, ["permission denied"])     // like Claude and Codex, a failed tool says why
    }

    func testGeminiFailuresClassifyExitsLimitsLoginsAndIncompleteTranscripts() throws {
        func run(_ lines: [JSON], code: Int32 = 1, err: String = "", schema: JSON? = nil) throws -> (RunResult, [String]) {
            let host = FakeHost()
            host.lines = jsonl(lines); host.code = code; host.err = err
            var spec = RunSpec(prompt: "p", cwd: tmp)
            spec.outSchema = schema
            return (try GeminiBackend(name: "gemini", host: host).run(spec, onSession: nil), host.signals)
        }
        let initLine: JSON = ["type": "init", "session_id": "g-2"]

        var (r, signals) = try run([initLine, ["type": "message", "role": "assistant", "content": "partial", "delta": true]], code: 0)
        XCTAssertFalse(r.ok)                                             // no result line: incomplete, even with exit 0
        XCTAssertEqual(r.error, "exit 0")
        XCTAssertEqual(r.text, "partial")
        XCTAssertEqual(r.sessionId, "g-2")

        (r, signals) = try run([initLine, ["type": "result", "status": "error", "error": ["type": "api", "message": "Quota exceeded for model"]]], code: 0)
        XCTAssertFalse(r.ok)                                             // a result that reports an error is not a success
        XCTAssertEqual(r.error, "Quota exceeded for model")
        XCTAssertTrue(r.throttled)
        XCTAssertEqual(signals, ["throttled gemini"])

        (r, _) = try run([["type": "error", "message": "Please sign in with Google to continue"]])
        XCTAssertEqual([r.ok, r.needsAuth, r.throttled], [false, true, false])
        XCTAssertEqual(r.usage, ["input": 0, "cached": 0, "output": 0])  // Gemini always reports usage, zero without stats

        (r, _) = try run([], code: 41, err: "FatalAuthenticationError: OAuth token expired")
        XCTAssertEqual(r.error, "FatalAuthenticationError: OAuth token expired")
        XCTAssertTrue(r.needsAuth)

        (r, _) = try run([], code: 1)
        XCTAssertEqual(r.error, "exit 1")

        // Provider difference, as Studio's fixture pins it: narration before a tool call joins the answer, so a schema-bound
        // turn that narrates fails to parse.
        (r, _) = try run([["type": "message", "role": "assistant", "content": "Checking. ", "delta": true],
                          ["type": "message", "role": "assistant", "content": #"{"summary":"x"}"#, "delta": true],
                          ["type": "result", "status": "success", "stats": [:]]], code: 0, schema: schema)
        XCTAssertEqual(r.error, "final message is not JSON")
        XCTAssertEqual(r.text, #"Checking. {"summary":"x"}"#)
    }

    // MARK: Claude Code

    func testClaudeNewAndResumedTurnsUsageCostToolsAndIncompleteTranscripts() throws {
        let host = FakeHost()
        host.lines = jsonl([
            ["type": "system", "subtype": "init", "session_id": "S1"],
            ["type": "assistant", "message": ["content": [["type": "text", "text": "Reading"], ["type": "tool_use", "id": "t1", "name": "Read", "input": ["file_path": "a"]]]]],
            ["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "t1", "is_error": true, "content": "FAIL: denied"]]]],
            ["type": "result", "is_error": false, "result": "done", "session_id": "S1",
             "usage": ["input_tokens": 5, "cache_creation_input_tokens": 100, "cache_read_input_tokens": 300, "output_tokens": 7], "total_cost_usd": 0.05],
        ])
        var fresh = RunSpec(prompt: "Go", cwd: tmp)
        fresh.name = "work-7"
        let sessions = Locked<[String]>([])
        let r = try ClaudeCodeBackend(name: "claude", host: host).run(fresh) { s in sessions.withValue { $0.append(s) } }
        XCTAssertTrue(r.ok, r.error)
        XCTAssertEqual(r.text, "done")
        XCTAssertEqual(r.sessionId, "S1")                               // the result's id wins over the generated one
        XCTAssertEqual(r.usage, ["input": 105, "cached": 300, "output": 7])  // cache writes count as input
        XCTAssertEqual(r.costUsd, 0.05)
        XCTAssertEqual(r.tools.map { $0["error"].str }, ["FAIL: denied"])
        XCTAssertEqual(host.stdinSeen, ["Go"])
        var a = host.argsSeen[0]
        XCTAssertEqual(sessions.v, [value(a, after: "--session-id")!])  // a new turn names its session before the CLI starts
        XCTAssertEqual(value(a, after: "--name"), "work-7")
        XCTAssertNil(a.firstIndex(of: "--resume"))

        var resumed = RunSpec(prompt: "Again", cwd: tmp)
        resumed.resumeId = "S1"; resumed.tier = "cheap"; resumed.persist = false; resumed.name = "ignored on resume"
        sessions.v = []
        _ = try ClaudeCodeBackend(name: "claude", host: host).run(resumed) { s in sessions.withValue { $0.append(s) } }
        a = host.argsSeen[1]
        XCTAssertEqual(value(a, after: "--resume"), "S1")
        XCTAssertEqual(sessions.v, ["S1"])
        for flag in ["--session-id", "--name", "--effort"] { XCTAssertFalse(a.contains(flag), flag) }   // cheap tier: no effort flag
        XCTAssertTrue(a.contains("--no-session-persistence"))

        host.lines = jsonl([["type": "system", "subtype": "init", "session_id": "S2"],
                            ["type": "assistant", "message": ["content": [["type": "text", "text": "partial"]]]]])
        let cut = try ClaudeCodeBackend(name: "claude", host: host).run(fresh, onSession: nil)
        XCTAssertFalse(cut.ok)                                           // no result line: incomplete
        XCTAssertEqual(cut.error, "exit 0")

        var bound = fresh
        bound.outSchema = schema
        host.lines = jsonl([["type": "result", "is_error": false, "result": "done"]])
        XCTAssertEqual(try ClaudeCodeBackend(name: "claude", host: host).run(bound, onSession: nil).error, "no structured_output in result")
    }

    // MARK: Retry classification across the real parsers

    func testRetryingRepeatsTransientCLIFailuresButNotLimitsOrLogins() async throws {
        let codexOK = jsonl([["type": "thread.started", "thread_id": "th-b"], ["type": "item.completed", "item": ["id": "m", "type": "agent_message", "text": "ok"]],
                             ["type": "turn.completed", "usage": ["input_tokens": 9, "cached_input_tokens": 0, "output_tokens": 1]]])
        let glitch = jsonl([["type": "thread.started", "thread_id": "th-a"], ["type": "error", "message": "stream disconnected before completion"],
                            ["type": "turn.failed", "error": ["message": "stream disconnected before completion"]]])
        var host = FakeHost()
        host.turns = [(glitch, 1, ""), (codexOK, 0, "")]
        let sessions = Locked<[String]>([])
        let r = try await RetryingBackend(CodexBackend(name: "codex", host: host), host: host).run(RunSpec(prompt: "p", cwd: tmp)) { s in
            sessions.withValue { $0.append(s) }
        }
        XCTAssertTrue(r.ok, r.error)
        XCTAssertEqual(r.retries, ["stream disconnected before completion; stream disconnected before completion"])
        XCTAssertEqual(sessions.v, ["th-a", "th-b"])
        XCTAssertEqual(r.usage, ["input": 9, "cached": 0, "output": 1])
        XCTAssertEqual(host.slept.reduce(0, +), 5)

        let geminiOK = jsonl([["type": "message", "role": "assistant", "content": "ok"], ["type": "result", "status": "success", "stats": [:]]])
        host = FakeHost()
        host.turns = [(jsonl([["type": "error", "message": "fetch failed"]]), 1, ""), (geminiOK, 0, "")]
        let gemini = try await RetryingBackend(GeminiBackend(name: "gemini", host: host), host: host).run(RunSpec(prompt: "p", cwd: tmp), onSession: nil)
        XCTAssertTrue(gemini.ok, gemini.error)
        XCTAssertEqual(gemini.retries, ["fetch failed"])

        let once: [(String, any SyncAgentBackend, [String])] = [
            ("codex limit", CodexBackend(name: "codex", host: host), jsonl([["type": "turn.failed", "error": ["message": "stream disconnected; You've hit your usage limit."]]])),
            ("gemini login", GeminiBackend(name: "gemini", host: host), jsonl([["type": "error", "message": "Please sign in with Google (network error)"]])),
            ("gemini incomplete", GeminiBackend(name: "gemini", host: host), jsonl([["type": "message", "role": "assistant", "content": "network"]])),
        ]
        for (label, backend, lines) in once {
            host.argsSeen = []
            host.turns = [(lines, label.hasSuffix("incomplete") ? 0 : 1, ""), (geminiOK, 0, "")]
            let got = try await RetryingBackend(backend, host: host).run(RunSpec(prompt: "p", cwd: tmp), onSession: nil)
            XCTAssertFalse(got.ok, label)
            XCTAssertEqual(host.argsSeen.count, 1, label)
            XCTAssertEqual(got.retries, [], label)
        }
    }

    func testCancellationDuringARetryWaitStopsBeforeTheNextAttempt() async throws {
        let host = FakeHost()
        host.lines = jsonl([["type": "error", "message": "ECONNRESET"]]); host.code = 1
        host.onStream = { [unowned host] _ in host.cancelled = true }  // the owner cancels while the first attempt runs
        var spec = RunSpec(prompt: "p", cwd: tmp)
        spec.workId = 3
        do {
            _ = try await RetryingBackend(CodexBackend(name: "codex", host: host), host: host).run(spec, onSession: nil)
            XCTFail("expected cancelled")
        } catch SwilError.cancelled {}
        XCTAssertEqual(host.argsSeen.count, 1)
        XCTAssertEqual(host.slept, [])
    }

    // MARK: Through a real process

    func testCodexThroughARealProcessGetsStdinCwdAndWritesItsLastMessageFile() throws {
        try Files.write(Files.join(tmp, "out.jsonl"), jsonl([
            ["type": "thread.started", "thread_id": "th-p"],
            ["type": "item.started", "item": ["id": "c", "type": "command_execution", "command": "ls"]],
            ["type": "item.completed", "item": ["id": "c", "type": "command_execution", "command": "ls", "exit_code": 0, "status": "completed"]],
            ["type": "item.completed", "item": ["id": "m", "type": "agent_message", "text": "streamed answer"]],
            ["type": "turn.completed", "usage": ["input_tokens": 3, "cached_input_tokens": 1, "output_tokens": 2]],
        ]).joined(separator: "\n"))                                     // the last line has no newline
        let bin = try fakeCLI("codex", """
        prev=""; for a in "$@"; do [ "$prev" = "-o" ] && printf 'answer from file\\n' > "$a"; prev="$a"; done
        cat "$d/out.jsonl"
        echo "a warning on stderr" >&2
        """)
        let work = Files.join(tmp, "work")
        try Files.mkdir(work)
        var spec = RunSpec(prompt: "Fix it", cwd: work)
        spec.system = "Be brief."; spec.workId = 9
        let host = ProcessHost(bin: bin)
        let r = try CodexBackend(name: "codex", host: host).run(spec, onSession: nil)

        XCTAssertTrue(r.ok, r.error)
        XCTAssertEqual(r.text, "answer from file")
        XCTAssertEqual(r.sessionId, "th-p")
        XCTAssertEqual(r.usage, ["input": 2, "cached": 1, "output": 2])
        XCTAssertEqual(r.tools.map { $0["name"].s }, ["shell: ls"])
        XCTAssertEqual(Files.read(Files.join(tmp, "stdin.txt")), "Be brief.\n\nFix it")
        XCTAssertEqual(Files.read(Files.join(tmp, "cwd.txt"))?.trimmed, realpath(work, nil).map { p in defer { free(p) }; return String(cString: p) })
        let argv = Files.read(Files.join(tmp, "args.txt"))?.split(separator: "\n").map(String.init) ?? []
        XCTAssertEqual(argv.first, "exec")
        XCTAssertEqual(argv.suffix(5), ["-C", work, "-s", "read-only", "-"])
        XCTAssertEqual(host.log.v, ["▶︎ started codex", "🔧 $ ls", "💬 streamed answer"])
    }

    func testGeminiThroughARealProcessGetsItsSettingsFileAndEmptyStdin() throws {
        try Files.write(Files.join(tmp, "out.jsonl"), jsonl([["type": "init", "session_id": "g-p"],
                                                             ["type": "message", "role": "assistant", "content": "hi", "delta": true],
                                                             ["type": "result", "status": "success", "stats": ["input_tokens": 1, "output_tokens": 1]]])
                                                        .joined(separator: "\n") + "\n")
        let bin = try fakeCLI("gemini", #"cp "$GEMINI_CLI_SYSTEM_SETTINGS_PATH" "$d/settings.json"; cat "$d/out.jsonl""#)
        var spec = RunSpec(prompt: "Hello", cwd: tmp)
        spec.mcpRole = "qa"
        let r = try GeminiBackend(name: "gemini", host: ProcessHost(bin: bin)).run(spec, onSession: nil)
        XCTAssertTrue(r.ok, r.error)
        XCTAssertEqual(r.text, "hi")
        XCTAssertEqual(r.sessionId, "g-p")
        XCTAssertEqual(Files.read(Files.join(tmp, "stdin.txt")), "")
        XCTAssertEqual(JSON.parse(Files.read(Files.join(tmp, "settings.json")))?["mcpServers"]["studio"]["args"], ["qa"])
        XCTAssertEqual(Files.read(Files.join(tmp, "args.txt"))?.split(separator: "\n").prefix(2).map(String.init), ["-p", "Hello"])
    }

    func testCancellationStopsTheCLIAndItsChildrenThroughSyncAndAsyncEntryPoints() async throws {
        let bin = try fakeCLI("cli", """
        sleep 30 & echo $! > "$d/child"
        printf '%s\\n' '{"type":"thread.started","thread_id":"th-c"}' '{"type":"init","session_id":"g-c"}'
        wait
        """)
        let host = ProcessHost(bin: bin)
        let cancel: @Sendable (String) -> Void = { _ in host.cancelled.v = true }   // the owner cancels once the session is known
        let t0 = Date()
        assertCancelled { try CodexBackend(name: "codex", host: host).run(RunSpec(prompt: "p", cwd: tmp), onSession: cancel) }
        XCTAssertTrue(exited("pid"))
        XCTAssertTrue(exited("child"))

        host.cancelled.v = false
        do {
            _ = try await GeminiBackend(name: "gemini", host: host).run(RunSpec(prompt: "p", cwd: tmp), onSession: cancel)
            XCTFail("expected cancelled")
        } catch SwilError.cancelled {}
        XCTAssertTrue(exited("child"))

        host.cancelled.v = true                                          // already cancelled when the turn starts
        do {
            _ = try await ClaudeCodeBackend(name: "claude", host: host).run(RunSpec(prompt: "p", cwd: tmp), queue: .global())
            XCTFail("expected cancelled")
        } catch SwilError.cancelled {}
        XCTAssertTrue(exited("child"))
        XCTAssertLessThan(Date().timeIntervalSince(t0), 10)
    }

    func testTimeoutStopsASilentCLIAndIsNotRetried() throws {
        let bin = try fakeCLI("claude", #"sleep 30 & echo $! > "$d/child"; wait"#)
        var spec = RunSpec(prompt: "p", cwd: tmp)
        spec.timeoutS = 0.2
        let host = ProcessHost(bin: bin)
        let r = try RetryingBackend(ClaudeCodeBackend(name: "claude", host: host), host: host).run(spec, onSession: nil)
        XCTAssertEqual(r.error, "timeout")
        XCTAssertEqual(r.retries, [])
        XCTAssertTrue(exited("child"))
    }

    // MARK: CLIStream and StreamSummary

    // The run waited for the end of the CLI's output, which a program that the CLI had left in the background kept open. So a turn that
    // had long been finished took its whole time (30 minutes, as a rule) and then failed with "timeout".
    func testAFinishedCLIIsNotWaitedForWhenAProgramItLeftHoldsItsOutput() throws {
        try Files.write(Files.join(tmp, "out.jsonl"), jsonl([["type": "result", "is_error": false, "result": "done", "session_id": "S",
                                                              "usage": ["input_tokens": 2, "output_tokens": 1]]]).joined() + "\n")
        let bin = try fakeCLI("claude", "cat \"$d/out.jsonl\"; sleep 40 & echo $! > \"$d/left\"")
        var spec = RunSpec(prompt: "p", cwd: tmp)
        spec.timeoutS = 25
        let start = now(), r = try ClaudeCodeBackend(name: "claude", host: ProcessHost(bin: bin)).run(spec, onSession: nil)
        if let left = Int32(Files.read(Files.join(tmp, "left"))?.trimmed ?? "") { kill(left, SIGKILL) }
        XCTAssertTrue(r.ok, r.error)
        XCTAssertEqual(r.text, "done")
        XCTAssertLessThan(now() - start, 20)
    }

    // The same with a program that keeps printing, and with a CLI that ends just before its time does: both had failed with "timeout".
    // The program goes on afterwards. It had been ended by its next line to a pipe that nobody read any more.
    func testAFinishedTurnHoldsWhenTheProgramItLeftPrintsOnAndItsTimeRunsOut() throws {
        try Files.write(Files.join(tmp, "out.jsonl"), jsonl([["type": "result", "is_error": false, "result": "done", "session_id": "S",
                                                              "usage": ["input_tokens": 2, "output_tokens": 1]]]).joined() + "\n")
        let bin = try fakeCLI("claude", "cat \"$d/out.jsonl\"; (while :; do echo tick; echo tock >&2; sleep 0.3; done) & echo $! > \"$d/left\"; sleep 1")
        var spec = RunSpec(prompt: "p", cwd: tmp)
        spec.timeoutS = 4
        let start = now(), r = try ClaudeCodeBackend(name: "claude", host: ProcessHost(bin: bin)).run(spec, onSession: nil)
        let left = try XCTUnwrap(Int32(Files.read(Files.join(tmp, "left"))?.trimmed ?? ""))
        defer { kill(left, SIGKILL) }
        XCTAssertTrue(r.ok, r.error)
        XCTAssertEqual(r.text, "done")
        XCTAssertLessThan(now() - start, 15)
        usleep(1_500_000)
        XCTAssertEqual(kill(left, 0), 0, "the program that the CLI left has ended")
    }

    func testCLIStreamReportsLaunchFailureExitCodeStderrAndStopsOnAThrowingHandler() throws {
        let none = try CLIStream.run(["/nonexistent/cli"], stdin: "", cwd: tmp, timeoutS: 5, env: [:], activity: nil, isCancelled: { false }) { _ in }
        XCTAssertEqual(none.code, 127)
        XCTAssertEqual(none.err, "cannot launch /nonexistent/cli")

        let bin = try fakeCLI("cli", #"printf 'one\ntwo'; echo 'bad things' >&2; exit 3"#)
        var got: [String] = []
        let r = try CLIStream.run([bin], stdin: "in", cwd: tmp, timeoutS: 5, env: [:], activity: nil, isCancelled: { false }) { got.append($0) }
        XCTAssertEqual(got, ["one", "two"])
        XCTAssertEqual(r.code, 3)
        XCTAssertEqual(r.why, "")
        XCTAssertEqual(r.err.trimmed, "bad things")

        let hang = try fakeCLI("hang", #"sleep 30 & echo $! > "$d/child"; echo line; wait"#)
        struct Stop: Error {}
        XCTAssertThrowsError(try CLIStream.run([hang], stdin: "", cwd: tmp, timeoutS: 30, env: [:], activity: nil, isCancelled: { false }) { _ in throw Stop() })
        XCTAssertTrue(exited("pid"))
        XCTAssertTrue(exited("child"))

        let base = ["PATH": "/bin", "CLAUDECODE": "1", "CLAUDE_CODE_ENTRYPOINT": "x", "ANTHROPIC_API_KEY": "k", "OPENAI_API_KEY": "k", "GEMINI_API_KEY": "k"]
        XCTAssertEqual(CLIStream.childEnv(paidAPIAuthorized: false, base: base), ["PATH": "/bin"])
        XCTAssertEqual(CLIStream.childEnv(paidAPIAuthorized: true, base: base).keys.sorted(), ["ANTHROPIC_API_KEY", "GEMINI_API_KEY", "OPENAI_API_KEY", "PATH"])
    }

    func testStreamSummaryLinesForClaudeAndCodex() {
        let cases: [(JSON, String?)] = [
            (["type": "assistant", "message": ["content": [["type": "text", "text": "Reading\nfile"], ["type": "thinking", "thinking": "hmm"],
                                                           ["type": "tool_use", "name": "mcp__studio__file_read", "input": ["path": "a.txt"]]]]],
             "💬 Reading file\n💭 hmm\n🔧 file_read a.txt"),
            (["type": "result", "is_error": true, "result": "limit"], "❌ limit"),
            (["type": "result", "is_error": false, "result": "ok"], "✅ finished"),
            (["type": "item.started", "item": ["type": "mcp_tool_call", "server": "github", "tool": "search_code", "arguments": ["query": "x"]]],
             "🔧 github.search_code x"),
            (["type": "item.completed", "item": ["type": "mcp_tool_call", "server": "github", "tool": "search_code"]], nil),
            (["type": "item.completed", "item": ["type": "file_change", "changes": [["path": "a"], ["path": "b"]]]], "✏️ a, b"),
            (["type": "item.started", "item": ["type": "web_search", "query": "swift"]], "🔎 swift"),
            (["type": "turn.failed", "error": ["message": "boom"]], "❌ boom"),
            (["type": "error", "message": "Reconnecting"], "❌ Reconnecting"),
            (["type": "result", "status": "success", "stats": [:]], "✅ finished"),                                  // Gemini
            (["type": "result", "status": "error", "error": ["message": "Quota exceeded"]], "❌ Quota exceeded"),
            (["type": "message", "role": "assistant", "content": "hi"], nil),         // Gemini progress has no summary line
        ]
        for (event, want) in cases { XCTAssertEqual(StreamSummary.line(event.dump()), want, event.dump()) }
        XCTAssertNil(StreamSummary.line("not json"))
    }
}
