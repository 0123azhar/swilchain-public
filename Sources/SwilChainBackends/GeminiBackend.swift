// Google's locally authenticated Gemini CLI. A per-run system settings file injects only the host's tool servers without changing
// the user's ~/.gemini configuration; OAuth remains owned and cached by Gemini CLI. `gemini -p … --output-format stream-json` emits
// `init`, `message` (assistant text, joined), `tool_use`, `tool_result` (`status`), `error` and a final `result` (`status`, `stats`).
import Foundation
@_spi(Internal) import SwilChainCore

/// Runs Gemini CLI sessions and decodes their streamed results.
public struct GeminiBackend: SyncAgentBackend {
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
        guard !bin.isEmpty else { res.error = "gemini CLI not found"; return res }
        let model = spec.model ?? host.settings(name).models[spec.tier] ?? ""
        let tmp = Files.join(NSTemporaryDirectory(), "studio-gemini-\(randomHex(6))")
        try Files.mkdir(tmp)
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        var settings: JSON = [:]
        if let role = spec.mcpRole {
            let m = host.mcpCommand(role: role, project: spec.project, run: spec.workId, actor: "agent:\(spec.role)@\(name)")
            let server = try m.checkedServerName()
            var servers: JSON = [server: ["command": J(m.command), "args": J(m.args), "env": J(m.env), "trust": true]]
            for x in host.extraMCPServers() where x["id"].s != server {          // the host's own server keeps its name
                servers[x["id"].s] = try ServerSecrets(x).added(to: x["url"].s.isEmpty
                    ? ["command": x["command"], "args": x["args"], "env": x["env"], "trust": true]
                    : ["url": x["url"], "type": "http", "trust": true])
            }
            settings["mcpServers"] = servers
        }
        let settingsPath = Files.join(tmp, "settings.json")
        try Files.write(settingsPath, settings.dump())
        var prompt = (spec.system.isEmpty ? "" : spec.system + "\n\n") + spec.prompt
        if spec.outSchema != nil { prompt += "\n\nReturn only valid JSON matching this schema:\n" + spec.outSchema!.dump() }
        var cli = [bin, "-p", prompt, "--output-format", "stream-json", "--model", model, "--approval-mode", "yolo"]
        if let r = spec.resumeId { cli += ["--resume", r] }
        let args = ["/usr/bin/env", "GEMINI_CLI_SYSTEM_SETTINGS_PATH=\(settingsPath)"] + cli
        res.model = model
        let t0 = now()
        var final: JSON = [:], errors: [String] = [], open: [String: Int] = [:]
        let recorder = ProviderToolRecorder(spec.capture)
        let (code, why, err) = try host.stream(args, stdin: "", cwd: spec.cwd, timeoutS: spec.timeoutS, run: spec.workId) { line in
            guard let e = JSON.parse(line) else { return }
            switch e["type"].s {
            case "init":
                res.sessionId = e["session_id"].str ?? e["sessionId"].str
                if let s = res.sessionId { onSession?(s) }
            case "message": if e["role"].s == "assistant" { res.text += e["content"].s }
            case "tool_use":
                let id = e["tool_id"].s.isEmpty ? e["id"].s : e["tool_id"].s
                open[id] = res.tools.count; res.tools.append(["name": J(e["tool_name"].s), "start": .double(now())])
                recorder?.started(id: id, name: e["tool_name"].s)
            case "tool_result":
                let id = e["tool_id"].s.isEmpty ? e["id"].s : e["tool_id"].s
                if let i = open.removeValue(forKey: id) {
                    res.tools[i]["end"] = .double(now())
                    recorder?.ended(id: id, failed: e["status"].s == "error")
                    if e["status"].s == "error" {                // say why, as the other adapters do
                        res.tools[i]["error"] = .string(firstNonEmpty(e["error"]["message"].s, e["error"].str ?? "", e["output"].s, "error").cut(200))
                    }
                }
            case "error": errors.append(e["message"].s)
            case "result": final = e
            default: break
            }
        }
        res.durationS = round1(now() - t0)
        if why == "cancelled" { throw SwilError.cancelled }
        if res.text.isEmpty { res.text = final["response"].s }
        let stats = final["stats"]
        res.setUsage(input: stats["input_tokens"].optInt, cached: stats["cached"].optInt, output: stats["output_tokens"].optInt)
        res.inputHoldsCached = true
        // no result line (the CLI stopped early) or a result reporting an error is a failed run, never a success
        if code != 0 || !why.isEmpty || !errors.isEmpty || !final.truthy || final["status"].s == "error" {
            res.error = firstNonEmpty(why, errors.joined(separator: "; ").cut(400), final["error"]["message"].s.cut(400), err.tail(400), "exit \(code)")
            res.needsAuth = Backends.authRx.test(res.error) || Rx("sign in|login|oauth", ci: true).test(res.error)
            res.throttled = !res.needsAuth && Backends.throttleRx.test(res.error)
            if res.throttled { try host.observer.throttled(name, resetsAt: nil, res.error.cut(120)) }
            return res
        }
        if spec.outSchema != nil {
            guard let data = JSON.parse(res.text) else { res.error = "final message is not JSON"; return res }
            res.data = data
        }
        res.ok = true
        return res
    }
}

// async main API
extension GeminiBackend {
    /// The turn blocks for minutes, so it runs on Blocking's pool, never on the cooperative pool. Cancelling the task stops it.
    public func run(_ spec: RunSpec, onSession: (@Sendable (String) -> Void)?) async throws -> RunResult {
        try await Blocking.cancellable { try self.run(spec, onSession: onSession) }
    }
}
