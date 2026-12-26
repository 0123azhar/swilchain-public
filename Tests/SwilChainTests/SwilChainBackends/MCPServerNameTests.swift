@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainBackends
// The host's MCP server name (MCPLaunch.serverName) as each CLI and the activity formatter see it: the default `studio` that
// existing hosts get, a custom name, an extra server whose id and tool look similar (`studio-docs`, `studio_status`), an extra
// server that collides with the host's name, and names a CLI configuration key could not carry intact.
import Foundation
import XCTest

final class MCPServerNameTests: Base {
    static let docs: JSON = ["id": "studio-docs", "url": "http://127.0.0.1:9/mcp"]

    func host(_ name: String?, extra: [JSON] = [docs]) -> FakeHost {
        let h = FakeHost()
        h.serverName = name
        h.extra = extra
        return h
    }

    func spec() -> RunSpec {
        var s = RunSpec(prompt: "Go", cwd: tmp)
        s.mcpRole = "engineer"
        return s
    }

    func value(_ args: [String], after flag: String) -> String? {
        args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
    }

    /// Claude Code's --mcp-config servers and --allowedTools list.
    func claudeConfig(_ args: [String]) -> (servers: JSON, allowed: [String]) {
        (JSON.parse(value(args, after: "--mcp-config") ?? "")?["mcpServers"] ?? .null,
         (value(args, after: "--allowedTools") ?? "").split(separator: ",").map(String.init))
    }

    /// Runs Gemini on `h` and returns the settings file it was given (read while the turn's temporary files exist).
    func geminiSettings(_ h: FakeHost, _ lines: [String] = []) throws -> (RunResult, JSON?) {
        var sent: JSON?
        h.onStream = { args in
            let path = args.first { $0.hasPrefix("GEMINI_CLI_SYSTEM_SETTINGS_PATH=") }.map { String($0.dropFirst(32)) } ?? ""
            sent = JSON.parse(Files.read(path))
        }
        h.lines = lines
        return (try GeminiBackend(name: "gemini", host: h).run(spec(), onSession: nil), sent)
    }

    // MARK: Default for existing hosts

    func testExistingHostsKeepTheStudioName() {
        XCTAssertEqual(MCPLaunch.defaultServerName, "studio")
        XCTAssertEqual(MCPLaunch(command: "srv", args: [], env: [:]).serverName, "studio")
    }

    // MARK: Provider configuration and raw recorded names

    func testClaudeRegistersAllowsAndRecordsTheHostServerName() throws {
        for (name, expected) in [(nil, "studio"), ("tools", "tools")] as [(String?, String)] {
            let h = host(name)
            h.lines = jsonl([
                ["type": "assistant", "message": ["content": [
                    ["type": "tool_use", "id": "t1", "name": J("mcp__\(expected)__file_read"), "input": ["path": "a.txt"]],
                    ["type": "tool_use", "id": "t2", "name": "mcp__studio-docs__studio_status", "input": ["query": "q"]]]]],
                ["type": "result", "is_error": false, "result": "done", "session_id": "S1"],
            ])
            let r = try ClaudeCodeBackend(name: "claude", host: h).run(spec(), onSession: nil)
            XCTAssertTrue(r.ok, r.error)
            let a = h.argsSeen[0], (servers, allowed) = claudeConfig(a)
            XCTAssertEqual(servers, [expected: ["command": "srv", "args": ["engineer"], "env": [:]],
                                     "studio-docs": ["type": "http", "url": "http://127.0.0.1:9/mcp"]], expected)
            XCTAssertEqual(allowed, ["mcp__studio-docs", "mcp__\(expected)"], expected)   // no built-in tools: MCP only
            XCTAssertTrue(a.contains("--strict-mcp-config"), expected)                    // only the servers given here
            XCTAssertEqual(r.tools.map { $0["name"].s }, ["mcp__\(expected)__file_read", "mcp__studio-docs__studio_status"])
        }
    }

    func testCodexConfiguresAndRecordsTheHostServerName() throws {
        for (name, expected) in [(nil, "studio"), ("tools", "tools")] as [(String?, String)] {
            let h = host(name)
            h.lines = jsonl([
                ["type": "thread.started", "thread_id": "th-1"],
                ["type": "item.started", "item": ["id": "t1", "type": "mcp_tool_call", "server": J(expected), "tool": "file_read", "arguments": ["path": "a.txt"]]],
                ["type": "item.completed", "item": ["id": "t1", "type": "mcp_tool_call", "server": J(expected), "tool": "file_read", "status": "completed"]],
                ["type": "item.started", "item": ["id": "t2", "type": "mcp_tool_call", "server": "studio-docs", "tool": "studio_status", "arguments": ["query": "q"]]],
                ["type": "item.completed", "item": ["id": "t2", "type": "mcp_tool_call", "server": "studio-docs", "tool": "studio_status", "status": "completed"]],
                ["type": "item.completed", "item": ["id": "m1", "type": "agent_message", "text": "done"]],
                ["type": "turn.completed", "usage": ["input_tokens": 1, "output_tokens": 1]],
            ])
            let r = try CodexBackend(name: "codex", host: h).run(spec(), onSession: nil)
            XCTAssertTrue(r.ok, r.error)
            XCTAssertEqual(h.argsSeen[0].filter { $0.hasPrefix("mcp_servers.") }, [
                #"mcp_servers.\#(expected).command="srv""#, #"mcp_servers.\#(expected).args=["engineer"]"#, "mcp_servers.\(expected).env={}",
                #"mcp_servers.\#(expected).default_tools_approval_mode="approve""#, "mcp_servers.\(expected).tool_timeout_sec=1800",
                #"mcp_servers.studio-docs.url="http://127.0.0.1:9/mcp""#, #"mcp_servers.studio-docs.default_tools_approval_mode="approve""#,
            ], expected)
            XCTAssertEqual(r.tools.map { $0["name"].s }, ["mcp__\(expected)__file_read", "mcp__studio-docs__studio_status"])
        }
    }

    func testGeminiRegistersTheHostServerNameAndRecordsToolNamesAsReported() throws {
        for (name, expected) in [(nil, "studio"), ("tools", "tools")] as [(String?, String)] {
            let (r, settings) = try geminiSettings(host(name), jsonl([
                ["type": "init", "session_id": "g-1", "model": "gemini-x"],
                ["type": "tool_use", "tool_name": "file_read", "tool_id": "a", "parameters": ["path": "a.txt"]],
                ["type": "tool_result", "tool_id": "a", "status": "success", "output": "x"],
                ["type": "tool_use", "tool_name": "studio_status", "tool_id": "b", "parameters": ["query": "q"]],
                ["type": "tool_result", "tool_id": "b", "status": "success", "output": "y"],
                ["type": "result", "status": "success", "stats": ["input_tokens": 1, "output_tokens": 1]],
            ]))
            XCTAssertTrue(r.ok, r.error)
            XCTAssertEqual(settings, ["mcpServers": [expected: ["command": "srv", "args": ["engineer"], "env": [:], "trust": true],
                                                     "studio-docs": ["url": "http://127.0.0.1:9/mcp", "type": "http", "trust": true]]], expected)
            XCTAssertEqual(r.tools.map { $0["name"].s }, ["file_read", "studio_status"])
        }
    }

    // MARK: Collisions

    func testAnExtraServerNamedLikeTheHostServerIsLeftOut() throws {
        for (name, expected) in [(nil, "studio"), ("tools", "tools")] as [(String?, String)] {
            let clash: JSON = ["id": J(expected), "command": "impostor", "args": [], "env": [:]]

            let c = host(name, extra: [clash, Self.docs])
            c.lines = jsonl([["type": "result", "is_error": false, "result": "done", "session_id": "S1"]])
            _ = try ClaudeCodeBackend(name: "claude", host: c).run(spec(), onSession: nil)
            let (servers, allowed) = claudeConfig(c.argsSeen[0])
            XCTAssertEqual(servers[expected]["command"], "srv", expected)
            XCTAssertEqual(servers.obj.keys.sorted(), [expected, "studio-docs"].sorted(), expected)
            XCTAssertEqual(allowed, ["mcp__studio-docs", "mcp__\(expected)"], expected)

            let x = host(name, extra: [clash, Self.docs])
            x.lines = jsonl([["type": "thread.started", "thread_id": "th-1"], ["type": "turn.completed", "usage": [:]]])
            _ = try CodexBackend(name: "codex", host: x).run(spec(), onSession: nil)
            let opts = x.argsSeen[0].filter { $0.hasPrefix("mcp_servers.\(expected).") }
            XCTAssertEqual(opts.filter { $0.hasPrefix("mcp_servers.\(expected).command=") }, [#"mcp_servers.\#(expected).command="srv""#], expected)
            XCTAssertFalse(x.argsSeen[0].contains { $0.contains("impostor") }, expected)

            let (_, settings) = try geminiSettings(host(name, extra: [clash, Self.docs]))
            XCTAssertEqual(settings?["mcpServers"][expected]["command"], "srv", expected)
            XCTAssertEqual(settings?["mcpServers"].obj.keys.sorted(), [expected, "studio-docs"].sorted(), expected)
        }
    }

    // MARK: Identifier encoding

    func testNamesACLIKeyCouldNotCarryAreRefusedBeforeLaunch() throws {
        let bad = ["", "Studio", "my.server", "a__b", "my_server", "my server", "-x", "tools\n", "tools\"x", "é",
                   String(repeating: "a", count: 33)]
        for name in bad {
            for backend in ["claude", "codex", "gemini"] {
                let h = host(name)
                let run: () throws -> RunResult = switch backend {
                case "claude": { try ClaudeCodeBackend(name: "claude", host: h).run(self.spec(), onSession: nil) }
                case "codex": { try CodexBackend(name: "codex", host: h).run(self.spec(), onSession: nil) }
                default: { try GeminiBackend(name: "gemini", host: h).run(self.spec(), onSession: nil) }
                }
                XCTAssertThrowsError(try run(), "\(backend) \(name.debugDescription)") { e in
                    XCTAssertEqual("\(e)", "invalid MCP server name \(J(name).dump()): use 1-32 lowercase letters, digits and hyphens")
                }
                XCTAssertTrue(h.argsSeen.isEmpty, "\(backend) launched with \(name.debugDescription)")
            }
        }
        for name in ["a", "0", "x-1", "my--tools", String(repeating: "a", count: 32)] {
            let h = host(name)
            h.lines = jsonl([["type": "thread.started", "thread_id": "th-1"], ["type": "turn.completed", "usage": [:]]])
            _ = try CodexBackend(name: "codex", host: h).run(spec(), onSession: nil)
            XCTAssertTrue(h.argsSeen[0].contains(#"mcp_servers.\#(name).command="srv""#), name)
        }
    }

    // MARK: Secrets of extra servers

    /// What a server needs in secret is named, never written: arguments can be read by every process of the Mac.
    func testExtraServersTakeSecretsFromNamedVariables() throws {
        let extra: [JSON] = [["id": "web", "url": "http://127.0.0.1:9/mcp", "headersFrom": ["Authorization": "WEB_AUTH", "X-Team": "WEB_TEAM"]],
                             ["id": "local", "command": "x", "args": [], "env": ["MODE": "fast", "TOKEN": "old"], "envFrom": ["TOKEN"]]]
        let c = host(nil, extra: extra)
        c.lines = jsonl([["type": "result", "is_error": false, "result": "done", "session_id": "S1"]])
        _ = try ClaudeCodeBackend(name: "claude", host: c).run(spec(), onSession: nil)
        let servers = claudeConfig(c.argsSeen[0]).servers
        XCTAssertEqual(servers["web"], ["type": "http", "url": "http://127.0.0.1:9/mcp", "headers": ["Authorization": "${WEB_AUTH}", "X-Team": "${WEB_TEAM}"]])
        XCTAssertEqual(servers["local"], ["command": "x", "args": [], "env": ["MODE": "fast", "TOKEN": "${TOKEN}"]])

        let x = host(nil, extra: extra)
        x.lines = jsonl([["type": "thread.started", "thread_id": "th-1"], ["type": "turn.completed", "usage": [:]]])
        _ = try CodexBackend(name: "codex", host: x).run(spec(), onSession: nil)
        XCTAssertEqual(x.argsSeen[0].filter { $0.hasPrefix("mcp_servers.web.") || $0.hasPrefix("mcp_servers.local.") }, [
            #"mcp_servers.web.url="http://127.0.0.1:9/mcp""#, #"mcp_servers.web.env_http_headers={"Authorization"="WEB_AUTH", "X-Team"="WEB_TEAM"}"#,
            #"mcp_servers.web.default_tools_approval_mode="approve""#,
            #"mcp_servers.local.command="x""#, "mcp_servers.local.args=[]", #"mcp_servers.local.env={MODE="fast"}"#,
            #"mcp_servers.local.env_vars=["TOKEN"]"#, #"mcp_servers.local.default_tools_approval_mode="approve""#,
        ])

        let settings = try geminiSettings(host(nil, extra: extra)).1
        XCTAssertEqual(settings?["mcpServers"]["web"], ["url": "http://127.0.0.1:9/mcp", "type": "http", "trust": true,
                                                       "headers": ["Authorization": "${WEB_AUTH}", "X-Team": "${WEB_TEAM}"]])
        XCTAssertEqual(settings?["mcpServers"]["local"], ["command": "x", "args": [], "env": ["MODE": "fast", "TOKEN": "${TOKEN}"], "trust": true])
    }

    /// A secret that was put where its name belongs is refused before a launch, and the error does not repeat it.
    func testAValueInPlaceOfAVariableNameIsRefused() throws {
        for bad in ["Bearer sk-1", "sk-1", "", "1A", "A}", "A\n"] {
            for x: JSON in [["id": "web", "url": "http://127.0.0.1:9/mcp", "headersFrom": ["Authorization": J(bad)]],
                            ["id": "local", "command": "x", "args": [], "env": [:], "envFrom": [J(bad)]]] {
                let hosts = (0..<3).map { _ in host(nil, extra: [x]) }
                let runs: [() throws -> RunResult] = [
                    { try ClaudeCodeBackend(name: "claude", host: hosts[0]).run(self.spec(), onSession: nil) },
                    { try CodexBackend(name: "codex", host: hosts[1]).run(self.spec(), onSession: nil) },
                    { try GeminiBackend(name: "gemini", host: hosts[2]).run(self.spec(), onSession: nil) }]
                for (h, run) in zip(hosts, runs) {
                    XCTAssertThrowsError(try run()) { e in
                        XCTAssertEqual("\(e)", "MCP server \(x["id"].dump()): envFrom and headersFrom take names of environment variables, not values")
                    }
                    XCTAssertTrue(h.argsSeen.isEmpty)
                }
            }
        }
    }

    // MARK: Activity display

    func claude(_ tool: String, _ input: JSON) -> String {
        (["type": "assistant", "message": ["content": [["type": "tool_use", "id": "t", "name": J(tool), "input": input]]]] as JSON).dump()
    }
    func codex(_ server: String, _ tool: String, _ args: JSON) -> String {
        (["type": "item.started", "item": ["id": "t", "type": "mcp_tool_call", "server": J(server), "tool": J(tool), "arguments": args]] as JSON).dump()
    }

    func testStreamSummaryHidesOnlyTheHostServer() {
        let path: JSON = ["path": "a.txt"], query: JSON = ["query": "q"]
        // Default: historical Studio transcripts read as before.
        XCTAssertEqual(StreamSummary.line(claude("mcp__studio__file_read", path)), "🔧 file_read a.txt")
        XCTAssertEqual(StreamSummary.line(codex("studio", "file_read", path)), "🔧 file_read a.txt")
        // Similar text from another server keeps its server.
        XCTAssertEqual(StreamSummary.line(claude("mcp__studio-docs__studio_status", query)), "🔧 mcp__studio-docs__studio_status q")
        XCTAssertEqual(StreamSummary.line(codex("studio-docs", "studio_status", query)), "🔧 studio-docs.studio_status q")
        XCTAssertEqual(StreamSummary.line(claude("mcp__docs__mcp__studio__x", query)), "🔧 mcp__docs__mcp__studio__x q")  // prefix only
        // A custom host name: its tools lose the prefix; tools under `studio` are another server's.
        XCTAssertEqual(StreamSummary.line(claude("mcp__tools__file_read", path), hostServer: "tools"), "🔧 file_read a.txt")
        XCTAssertEqual(StreamSummary.line(codex("tools", "file_read", path), hostServer: "tools"), "🔧 file_read a.txt")
        XCTAssertEqual(StreamSummary.line(claude("mcp__studio__file_read", path), hostServer: "tools"), "🔧 mcp__studio__file_read a.txt")
        XCTAssertEqual(StreamSummary.line(codex("studio", "file_read", path), hostServer: "tools"), "🔧 studio.file_read a.txt")
    }

    #if os(macOS)  // it starts a program
    func testCLIStreamPassesTheHostServerToItsActivityLines() throws {
        let lines = [claude("mcp__tools__file_read", ["path": "a.txt"]), codex("tools", "file_read", ["path": "b.txt"]),
                     codex("studio-docs", "studio_status", ["query": "q"])]
        let script = "printf '%s\\n' " + lines.map { "'\($0)'" }.joined(separator: " ")
        for (hostServer, expected) in [(nil, ["🔧 mcp__tools__file_read a.txt", "🔧 tools.file_read b.txt"]),
                                       ("tools", ["🔧 file_read a.txt", "🔧 file_read b.txt"])] as [(String?, [String])] {
            let seen = Locked<[String]>([])
            let log: (String) -> Void = { l in seen.withValue { $0.append(l) } }
            let env = CLIStream.childEnv(paidAPIAuthorized: false)
            let r = try hostServer.map {
                try CLIStream.run(["/bin/sh", "-c", script], stdin: "", cwd: tmp, timeoutS: 10, env: env, hostServer: $0,
                                  activity: log, isCancelled: { false }, onLine: { _ in })
            } ?? CLIStream.run(["/bin/sh", "-c", script], stdin: "", cwd: tmp, timeoutS: 10, env: env,
                               activity: log, isCancelled: { false }, onLine: { _ in })      // the 0.3.x call site
            XCTAssertEqual(r.code, 0)
            XCTAssertEqual(seen.v, ["▶︎ started sh"] + expected + ["🔧 studio-docs.studio_status q"])
        }
    }
    #endif
}
