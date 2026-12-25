// Claude Code: `claude -p --output-format stream-json --verbose` emits `system/init`, `rate_limit_event` and a final `result` line
// with `is_error`, `result`, `structured_output`, `usage`, `total_cost_usd`, `session_id` (verified 2026-11-14).
import Foundation
@_spi(Internal) import SwilChainCore

/// Runs Claude Code with the tools, model and credentials configured by its host.
public struct ClaudeCodeBackend: SyncAgentBackend {
    public let name: String
    let host: any BackendHost
    /// Creates a named adapter using the host's launch and observation services.
    public init(name: String, host: any BackendHost) {
        self.name = name
        self.host = host
    }

    public func run(_ spec: RunSpec, onSession: (@Sendable (String) -> Void)?) throws -> RunResult {
        let bin = host.binary(name)
        var res = RunResult(ok: false, provider: name)
        if bin.isEmpty {
            res.error = "claude binary not found"
            return res
        }
        let settings = host.settings(name)
        let model = spec.model ?? settings.models[spec.tier] ?? ""
        let sid = spec.resumeId ?? uuid()
        let native = host.nativeTools(spec)
        let tools = (native.contains("read") ? ["Read", "Glob", "Grep"] : []) + (native.contains("write") ? ["Write", "Edit"] : [])
            + (native.contains("web") ? ["WebSearch", "WebFetch"] : [])
        var args = [bin, "-p", "--output-format", "stream-json", "--verbose", "--model", model, "--setting-sources", "project",
                    "--strict-mcp-config", "--disable-slash-commands", "--permission-mode", "acceptEdits", "--permission-prompts", "none",
                    "--tools", tools.joined(separator: ",")]
        var allowed = tools
        if let role = spec.mcpRole {
            let m = host.mcpCommand(role: role, project: spec.project, run: spec.workId, actor: "agent:\(spec.role)@\(name)")
            let server = try m.checkedServerName()
            var servers: JSON = [server: ["command": J(m.command), "args": J(m.args), "env": J(m.env)]]
            for x in host.extraMCPServers() where x["id"].s != server {          // the host's own server keeps its name
                servers[x["id"].s] = try ServerSecrets(x).added(to: x["url"].s.isEmpty
                    ? ["command": x["command"], "args": x["args"], "env": x["env"]] : ["type": "http", "url": x["url"]])
                allowed.append("mcp__\(x["id"].s)")
            }
            args += ["--mcp-config", (["mcpServers": servers] as JSON).dump()]
            allowed.append("mcp__\(server)")
        }
        if !allowed.isEmpty { args += ["--allowedTools", allowed.joined(separator: ",")] }
        if let e = spec.effort { args += ["--effort", e] }           // chosen by the owner
        else if spec.tier != "cheap" { args += ["--effort", settings.efforts[spec.tier] ?? ""] }
        if !spec.system.isEmpty { args += [!tools.isEmpty || spec.mcpRole != nil ? "--append-system-prompt" : "--system-prompt", spec.system] }
        if let s = spec.outSchema { args += ["--json-schema", s.dump()] }
        args += spec.resumeId != nil ? ["--resume", sid] : ["--session-id", sid]
        if !spec.persist { args += ["--no-session-persistence"] }
        if !spec.name.isEmpty, spec.resumeId == nil { args += ["--name", spec.name] }
        onSession?(sid)
        res.model = model
        res.sessionId = sid
        var final: JSON = [:]
        var open: [String: Int] = [:]
        let recorder = ProviderToolRecorder(spec.capture)
        let t0 = now()
        let (code, why, err) = try host.stream(args, stdin: spec.prompt, cwd: spec.cwd, timeoutS: spec.timeoutS, run: spec.workId) { line in
            guard let m = JSON.parse(line) else { return }
            switch m["type"].s {
            case "rate_limit_event":
                if try host.observer.rateLimit(name, m["rate_limit_info"]) {
                    res.throttled = true
                    res.resetsAt = m["rate_limit_info"]["resetsAt"].optDbl
                }
            case "system":
                if m["subtype"].s == "api_retry", m["error"].description.contains("rate") { res.error = "api_retry: rate_limit" }
            case "assistant":
                for c in m["message"]["content"].arr where c["type"].s == "tool_use" {
                    open[c["id"].s] = res.tools.count
                    res.tools.append(["name": c["name"], "start": .double(now())])
                    recorder?.started(id: c["id"].s, name: c["name"].s, response: m["message"]["id"].s)
                }
            case "user":
                for c in m["message"]["content"].arr where c["type"].s == "tool_result" {
                    guard let i = open.removeValue(forKey: c["tool_use_id"].s) else { continue }
                    res.tools[i]["end"] = .double(now())
                    if c["is_error"].truthy { res.tools[i]["error"] = .string(c["content"].description.cut(200)) }
                    recorder?.ended(id: c["tool_use_id"].s, failed: c["is_error"].truthy)
                }
            case "result": final = m
            default: break
            }
        }
        res.durationS = round1(now() - t0)
        if why == "cancelled" { throw SwilError.cancelled }
        let u = final["usage"]
        res.setUsage(input: RunResult.sum(u["input_tokens"].optInt, u["cache_creation_input_tokens"].optInt),
                     cached: u["cache_read_input_tokens"].optInt, output: u["output_tokens"].optInt)
        res.costUsd = final["total_cost_usd"].optDbl
        res.text = final["result"].isNull ? "" : final["result"].description
        res.sessionId = final["session_id"].str ?? sid
        let broken = final["subtype"].s.hasPrefix("error") ? final["subtype"].s : ""       // error_max_turns, …: no result, and `is_error` may be false
        if !final.truthy || final["is_error"].truthy || !broken.isEmpty || code != 0 || !why.isEmpty {
            let told = final["errors"].strings.joined(separator: "; ")
            res.error = firstNonEmpty(why, res.text.cut(400), told.cut(400), broken, res.error, err.tail(400), "exit \(code)")
            if Backends.throttleRx.test(res.error), !Backends.authRx.test(res.error) { res.throttled = true }
            res.needsAuth = Backends.authRx.test(res.error)
            if res.throttled { try host.observer.throttled(name, resetsAt: res.resetsAt, res.error.cut(120)) }
            return res
        }
        if spec.outSchema != nil {
            guard case .object = final["structured_output"] else {
                res.error = "no structured_output in result"
                return res
            }
            res.data = final["structured_output"]
        }
        res.ok = true
        res.throttled = false
        return res
    }
}

// async main API
extension ClaudeCodeBackend {
    /// The turn blocks for minutes, so it runs on Blocking's pool, never on the cooperative pool. Cancelling the task stops it.
    public func run(_ spec: RunSpec, onSession: (@Sendable (String) -> Void)?) async throws -> RunResult {
        try await Blocking.cancellable { try self.run(spec, onSession: onSession) }
    }
}
