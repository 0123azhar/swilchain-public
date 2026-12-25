// Codex: `codex exec --json` emits `thread.started`, `item.completed`, `turn.completed` (usage), `turn.failed`, `error`
// (verified 2026-11-14).
import Foundation
@_spi(Internal) import SwilChainCore

/// Runs Codex CLI sessions with host-selected models, tools and settings.
public struct CodexBackend: SyncAgentBackend {
    /// Current Codex models reject "minimal" (the request fails and the step is wasted); "low" is the lowest accepted reasoning level.
    @_spi(Internal) public static func codexEffort(_ e: String) -> String { e == "minimal" ? "low" : e }
    public let name: String
    let host: any BackendHost
    /// Creates a named adapter using the host's launch and observation services.
    public init(name: String, host: any BackendHost) {
        self.name = name
        self.host = host
    }

    public func run(_ spec: RunSpec, onSession: (@Sendable (String) -> Void)?) throws -> RunResult {
        let bin = host.binary(name)
        var res = RunResult(ok: false, provider: name, sessionId: spec.resumeId)
        if bin.isEmpty {
            res.error = "codex binary not found"
            return res
        }
        let settings = host.settings(name)
        let model = spec.model ?? settings.models[spec.tier] ?? ""
        let tmp = Files.join(NSTemporaryDirectory(), "studio-codex-\(randomHex(6))")
        try Files.mkdir(tmp)
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        let last = Files.join(tmp, "last.txt")
        var opts = ["--json", "--ignore-user-config", "--skip-git-repo-check", "-m", model, "-o", last,
                    "-c", "model_reasoning_effort=\"\(Self.codexEffort(spec.effort ?? settings.efforts[spec.tier] ?? ""))\""]
        if let s = spec.outSchema {
            let sf = Files.join(tmp, "schema.json")
            try Files.write(sf, s.dump())
            opts += ["--output-schema", sf]
        }
        let native = host.nativeTools(spec)
        if native.contains("web") { opts += ["-c", "web_search=\"live\""] }
        // files and commands go through the host's tools: Codex's own shell is switched off
        var off = settings.featuresOff                         // Codex extras no run uses: each costs prompt tokens every turn
        if spec.tools.contains("read"), !native.contains("read"), !native.contains("write") { off += ["shell_tool", "unified_exec"] }
        for f in off { opts += ["-c", "features.\(f)=false"] }
        if let role = spec.mcpRole {
            let m = host.mcpCommand(role: role, project: spec.project, run: spec.workId, actor: "agent:\(spec.role)@\(name)")
            let envToml = m.env.sorted { $0.key < $1.key }.map { "\($0.key)=\(J($0.value).dump())" }.joined(separator: ", ")
            let server = "mcp_servers.\(try m.checkedServerName())"
            opts += ["-c", "\(server).command=\(J(m.command).dump())", "-c", "\(server).args=\(J(m.args).dump())",
                     "-c", "\(server).env={\(envToml)}",
                     // exec has nobody to answer approval prompts; the host's server already limits tools per role and audits each call
                     "-c", "\(server).default_tools_approval_mode=\"approve\"",
                     // Codex drops a tool call after 5 minutes by itself, while the host's build goes on and its result is lost. The host ends its
                     // own tools; an extra server keeps Codex's limit, or one that never answers would use up the run.
                     "-c", "\(server).tool_timeout_sec=\(Int(min(max(1, spec.timeoutS), 86400)))"]
            for x in host.extraMCPServers() where "mcp_servers.\(x["id"].s)" != server {   // the host's own server keeps its name
                let k = "mcp_servers.\(x["id"].s)", secrets = try ServerSecrets(x)
                if !x["url"].s.isEmpty {
                    opts += ["-c", "\(k).url=\(x["url"].dump())"]
                    let headers = secrets.headers.map { "\(J($0.header).dump())=\(J($0.name).dump())" }.joined(separator: ", ")
                    if !headers.isEmpty { opts += ["-c", "\(k).env_http_headers={\(headers)}"] }
                } else { opts += ["-c", "\(k).command=\(x["command"].dump())", "-c", "\(k).args=\(x["args"].dump())"] }
                let env = x["env"].obj.filter { !secrets.env.contains($0.key) }.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.dump())" }.joined(separator: ", ")
                if !env.isEmpty { opts += ["-c", "\(k).env={\(env)}"] }
                if x["url"].s.isEmpty, !secrets.env.isEmpty { opts += ["-c", "\(k).env_vars=\(J(secrets.env).dump())"] }
                opts += ["-c", "\(k).default_tools_approval_mode=\"approve\""]
            }
        }
        if !spec.persist { opts.append("--ephemeral") }       // no session file (probes); such a run cannot be resumed
        let sandbox = spec.tools.contains("write") ? "workspace-write" : "read-only"
        let args: [String]
        if let rid = spec.resumeId {                           // `exec resume` has no -C/-s: cwd comes from the process, sandbox from -c
            args = [bin, "exec", "resume"] + opts + ["-c", "sandbox_mode=\"\(sandbox)\"", rid, "-"]
        } else {
            args = [bin, "exec"] + opts + ["-C", spec.cwd, "-s", sandbox, "-"]
        }
        res.model = model
        let t0 = now()
        var errs: [String] = []
        var open: [String: Int] = [:]
        let recorder = ProviderToolRecorder(spec.capture)
        let prompt = (spec.system.isEmpty ? "" : spec.system + "\n\n") + spec.prompt
        let (code, why, err) = try host.stream(args, stdin: prompt, cwd: spec.cwd, timeoutS: spec.timeoutS, run: spec.workId) { line in
            guard let m = JSON.parse(line) else { return }
            switch m["type"].s {
            case "thread.started":
                res.sessionId = m["thread_id"].str
                if let s = res.sessionId { onSession?(s) }
            case "turn.completed":
                let u = m["usage"]
                let cached = u["cached_input_tokens"].optInt
                res.setUsage(input: u["input_tokens"].optInt.map { $0 - (cached ?? 0) }, cached: cached, output: u["output_tokens"].optInt)
                errs = []                                      // Codex got over them: it reports each lost connection and connects again
            case "turn.failed", "error":
                let said: String
                if case .object = m["error"] { said = m["error"]["message"].description } else { said = m["message"].str ?? m.dump() }
                errs.insert(said, at: m["type"].s == "turn.failed" ? 0 : errs.count)     // what ended the turn first: the text is cut below
            case "item.started":
                let it = m["item"], t = it["type"].s
                if !["agent_message", "reasoning", "todo_list"].contains(t) {
                    open[it["id"].s] = res.tools.count
                    let n = t == "mcp_tool_call" ? "mcp__\(it["server"].s)__\(it["tool"].s)" : t == "command_execution" ? "shell: \(it["command"].s.cut(60))" : t
                    res.tools.append(["name": .string(n), "start": .double(now())])
                    recorder?.started(id: it["id"].s, name: t == "mcp_tool_call" ? n : t)
                }
            case "item.completed":
                let it = m["item"]
                if it["type"].s == "agent_message" { res.text = it["text"].s }
                if let i = open.removeValue(forKey: it["id"].s) {
                    res.tools[i]["end"] = .double(now())
                    recorder?.ended(id: it["id"].s, failed: it["status"].s == "failed" || (it["exit_code"].optInt ?? 0) != 0 || it["error"].truthy)
                    if it["status"].s == "failed" || (it["exit_code"].optInt ?? 0) != 0 || it["error"].truthy {
                        // an MCP tool that answered with an error (a FAIL line) carries it in result.content, not in error
                        let said = it["result"]["content"].arr.compactMap { $0["text"].str }.joined(separator: " ").trimmed
                        // never a bare "failed": the error string, the tool's own text, the command output, else the item itself
                        res.tools[i]["error"] = .string(firstNonEmpty(it["error"]["message"].s, it["error"].str ?? "", said.cut(300), it["aggregated_output"].s.tail(200),
                                                                      "\(it["status"].s) (exit \(it["exit_code"].optInt.map(String.init) ?? "-")): "
                                                                      + Redactor.standard.redact(it["result"].isNull ? "no result" : it["result"].dump()).cut(200)))
                    }
                }
            default: break
            }
        }
        res.durationS = round1(now() - t0)
        if why == "cancelled" { throw SwilError.cancelled }
        if let t = Files.read(last)?.trimmed, !t.isEmpty { res.text = t }
        let snap = try host.observer.afterRun(name)            // provider-reported reading after every run (no tokens)
        if !errs.isEmpty || code != 0 || !why.isEmpty || !res.usage.truthy {
            res.error = firstNonEmpty(why, errs.joined(separator: "; ").cut(400), err.tail(400), "exit \(code)")
            res.needsAuth = Backends.authRx.test(res.error)
            if let until = snap?["throttled_until"].optDbl, !res.needsAuth {          // the service says a limit is reached
                res.throttled = true
                res.resetsAt = until
            } else if Backends.throttleRx.test(res.error), !res.needsAuth {           // message only: bounded backoff
                res.throttled = true
                res.resetsAt = snap?["primary"]["resetsAt"].optDbl
                try host.observer.throttled(name, resetsAt: res.resetsAt, res.error.cut(120))
            }
            return res
        }
        if spec.outSchema != nil {
            guard let d = JSON.parse(res.text) else {
                res.error = "final message is not JSON"
                return res
            }
            res.data = d
        }
        res.ok = true
        return res
    }
}

// async main API
extension CodexBackend {
    /// The turn blocks for minutes, so it runs on Blocking's pool, never on the cooperative pool. Cancelling the task stops it.
    public func run(_ spec: RunSpec, onSession: (@Sendable (String) -> Void)?) async throws -> RunResult {
        try await Blocking.cancellable { try self.run(spec, onSession: onSession) }
    }
}
