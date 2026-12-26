// Runs an agent CLI line by line, and turns its stream-json lines into short readable activity lines.
import Foundation
@_spi(Internal) import SwilChainCore

/// Launches a provider CLI and delivers its output to a host line by line.
public enum CLIStream: Sendable {
    /// The child environment: no parent-agent markers, and no separately billed API keys unless paid API use is authorized.
    public static func childEnv(paidAPIAuthorized: Bool, base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var e = base
        var drop = ["CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT", "CLAUDE_CODE_SSE_PORT"]
        if !paidAPIAuthorized {                                 // never fall through to separately billed API keys
            drop += ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "OPENAI_API_KEY", "CODEX_API_KEY"]
            drop += ["GEMINI_API_KEY", "GOOGLE_API_KEY", "GOOGLE_APPLICATION_CREDENTIALS"]
        }
        for k in drop { e.removeValue(forKey: k) }
        return e
    }

    #if os(macOS)  // iOS lets no app start another program: a host there reaches a CLI its own way in `BackendHost.stream`
    /// Run a CLI, feed lines to onLine, enforce the timeout and honour cancellation, by `isCancelled` or of the task that awaits the
    /// backend's turn. Returns (code, why, stderr tail).
    /// `activity` (when given) gets a start line and a readable line per stream event, which shows the tools of the
    /// ``MCPLaunch/defaultServerName`` server without their server prefix.
    public static func run(_ args: [String], stdin: String, cwd: String, timeoutS: Double, env: [String: String],
                           activity: ((String) -> Void)?, isCancelled: () throws -> Bool,
                           onLine: (String) throws -> Void) throws -> (code: Int32, why: String, err: String) {
        try run(args, stdin: stdin, cwd: cwd, timeoutS: timeoutS, env: env, hostServer: MCPLaunch.defaultServerName,
                activity: activity, isCancelled: isCancelled, onLine: onLine)
    }

    /// Run a CLI, feed lines to onLine, enforce the timeout and honour cancellation, by `isCancelled` or of the task that awaits the
    /// backend's turn. Returns (code, why, stderr tail).
    /// `activity` (when given) gets a start line and a readable line per stream event, which shows the tools of `hostServer`
    /// (the host's ``MCPLaunch/serverName``) without their server prefix.
    public static func run(_ args: [String], stdin: String, cwd: String, timeoutS: Double, env: [String: String],
                           hostServer: String, activity: ((String) -> Void)?, isCancelled: () throws -> Bool,
                           onLine: (String) throws -> Void) throws -> (code: Int32, why: String, err: String) {
        if Blocking.isCancelled() { return (-SIGTERM, "cancelled", "") }
        guard let p = LineProc(args, cwd: cwd, env: env) else { return (127, "", "cannot launch \(args.first ?? "")") }
        // Off this thread: a CLI that never reads a > 64 KB prompt would otherwise block before the deadline loop starts.
        Thread.detachNewThread { p.write(stdin); p.closeInput() }
        activity?("▶︎ started \((args.first as NSString?)?.lastPathComponent ?? "")")
        let deadline = now() + timeoutS
        var why = "", waited = false, closed: Double?, ended: Double?, left: Int?
        defer { if !waited { p.terminate(); _ = p.wait(timeout: 15) } }   // a throwing line handler must not leave the CLI running
        loop: while true {
            switch p.next(timeout: 1) {
            case .eof:                                         // it has closed its output, and gets 15 seconds to end
                closed = closed ?? now()
                if !p.isRunning || now() > closed! + 15 { break loop }
                usleep(20_000)
            case .line(let l):
                if let log = activity, let a = StreamSummary.line(l, hostServer: hostServer) { log(a) }
                try onLine(l)
                left = left.map { $0 - 1 }
            case .timeout: break
            }
            // It has ended, so its time cannot run out any more. A program that it left can keep its output open, and even write to it:
            // the turn takes the lines that came within 5 seconds.
            if !p.isRunning {
                ended = ended ?? now()
                if left == nil, now() > ended! + 5 { left = p.waiting }
                if let left, left <= 0 { break }
            }
            if ended == nil, now() > deadline { why = "timeout" } else if try isCancelled() || Blocking.isCancelled() { why = "cancelled" }
            if !why.isEmpty {
                p.terminate()
                break
            }
        }
        waited = true
        let code = p.wait(timeout: why.isEmpty ? 0 : 15)
        return (code, why, p.stderrTail.tail(1500))
    }
    #endif
}

/// Extracts human-readable activity from provider stream events.
public enum StreamSummary: Sendable {
    /// Turn one stream-json line (Claude or Codex, and Gemini's `result` and `error`) into a short readable line, or nil to skip it.
    /// Tools of the ``MCPLaunch/defaultServerName`` server show by tool name alone; other servers' tools keep their server.
    public static func line(_ line: String) -> String? { self.line(line, hostServer: MCPLaunch.defaultServerName) }

    /// Turn one stream-json line (Claude or Codex, and Gemini's `result` and `error`) into a short readable line, or nil to skip it.
    /// Tools of `hostServer` (the host's ``MCPLaunch/serverName``) show by tool name alone; other servers' tools keep their server.
    public static func line(_ line: String, hostServer: String) -> String? {
        guard let m = JSON.parse(line) else { return nil }
        func clip(_ s: String) -> String { s.trimmed.replacingOccurrences(of: "\n", with: " ").cut(300) }
        switch m["type"].s {
        case "assistant":                                       // Claude
            var out: [String] = []
            for c in m["message"]["content"].arr {
                switch c["type"].s {
                case "text": if !c["text"].s.trimmed.isEmpty { out.append("💬 " + clip(c["text"].s)) }
                case "thinking": if !c["thinking"].s.trimmed.isEmpty { out.append("💭 " + clip(c["thinking"].s)) }
                case "tool_use":
                    let i = c["input"]
                    let arg = firstNonEmpty(i["file_path"].s, i["path"].s, i["command"].s, i["pattern"].s, i["query"].s, i["url"].s, i["description"].s, i["device"].s, i["platform"].s)
                    let name = c["name"].s, own = "mcp__\(hostServer)__"
                    out.append("🔧 \(name.hasPrefix(own) ? String(name.dropFirst(own.count)) : name) \(clip(arg))")
                default: break
                }
            }
            return out.isEmpty ? nil : out.joined(separator: "\n")
        case "result":                                          // Claude `is_error`, Gemini `status`
            if m["is_error"].truthy { return "❌ " + clip(m["result"].description) }
            return m["status"].s == "error" ? "❌ " + clip(firstNonEmpty(m["error"]["message"].s, "error")) : "✅ finished"
        case "item.started", "item.completed":                  // Codex
            let it = m["item"], done = m["type"].s == "item.completed"
            switch it["type"].s {
            case "agent_message": return done ? "💬 " + clip(it["text"].s) : nil
            case "reasoning": return done ? "💭 " + clip(it["text"].s) : nil
            case "command_execution": return done ? nil : "🔧 $ " + clip(it["command"].s)
            case "file_change": return done ? "✏️ " + it["changes"].arr.map { $0["path"].s }.joined(separator: ", ") : nil
            case "mcp_tool_call":
                let i = it["arguments"]
                let arg = firstNonEmpty(i["path"].s, i["command"].s, i["pattern"].s, i["query"].s, i["url"].s, i["device"].s, i["platform"].s)
                return done ? nil : "🔧 \(it["server"].s == hostServer ? "" : it["server"].s + ".")\(it["tool"].s) \(clip(arg))"
            case "web_search": return done ? nil : "🔎 " + clip(it["query"].s)
            default: return nil
            }
        case "turn.failed", "error": return "❌ " + clip(m["error"]["message"].str ?? m["message"].s)
        default: return nil
        }
    }
}
