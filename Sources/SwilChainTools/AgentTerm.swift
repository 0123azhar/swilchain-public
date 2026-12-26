// Terminal sessions for agents on a pty, each command in the sandbox, and the term_* tools over them.
#if os(macOS)  // git, grep, a terminal and the sandbox are programs, and iOS lets no app start one
@_spi(Internal) import SwilChainCore
import Foundation

/// Terminal sessions an agent runs through a host app: each command gets its own pty and screen model, so progress bars and
/// colours collapse to the text a person would see. Commands that outlive their wait stay as sessions to read, type into or stop.
public actor AgentTerm {
    private struct Session: Sendable {
        let id: Int, command: String, started = now()
        let view: View, pty: Pty
    }

    private actor View {
        let screen = TermScreen(cols: 200, rows: 50), redactor: Redactor
        private var mark = 0, code: Int32?
        private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]

        init(_ redactor: Redactor) {
            self.redactor = redactor
            screen.maxScrollback = 20_000
        }

        func feed(_ bytes: [UInt8]) { screen.feed(bytes) }

        func finish(_ code: Int32) {
            self.code = code
            for waiter in waiters.values { waiter.resume() }
            waiters.removeAll()
        }

        private func wake(_ id: UUID) { waiters.removeValue(forKey: id)?.resume() }

        func wait(_ seconds: Double) async {
            guard seconds > 0, code == nil, !Task.isCancelled else { return }
            let id = UUID()
            let timer = Task {
                do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                wake(id)
            }
            defer { timer.cancel() }
            await withTaskCancellationHandler {
                await withCheckedContinuation { waiters[id] = $0 }
            } onCancel: { Task { await self.wake(id) } }
        }

        /// The output since the last call without its secrets, in at most `limit` lines. A secret can go on in the next row, or begin in a
        /// line that is left out, so each line is searched as a whole and all of them before any is dropped.
        func take(_ limit: Int) -> (String, Int32?) {
            let sc = screen, base = sc.dropped               // `mark` counts all output; rows dropped from the scrollback shift the screen's
            var rows: [String] = [], line: [String] = []
            for i in min(max(0, mark - base), sc.totalRows)..<sc.totalRows {
                line.append(sc.text(row: i))
                if i + 1 < sc.totalRows, let last = sc.row(i).last, last.ch != " " || last.flags & TermCell.wideTail != 0 { continue }   // full: it goes on
                let whole = line.joined(), clean = line.count > 1 ? redactor.redact(whole) : whole
                rows += clean == whole ? line : Self.piece.all(clean).map { $0[0] }
                line = []
            }
            while rows.last == "" { rows.removeLast() }
            rows = redactor.redact(rows.joined(separator: "\n")).components(separatedBy: "\n")
            mark = max(mark, base + sc.scrollback.count + (code == nil ? sc.y : sc.rows))
            let n = max(5, min(limit, 200)), head = min(5, n - 5)   // the first lines for context, but never fewer than 5 of the last
            if rows.count > n { rows = rows.prefix(head) + ["… \(rows.count - n) lines omitted …"] + rows.suffix(n - head) }
            return (rows.joined(separator: "\n"), code)
        }

        private static let piece = Rx(".{1,200}")
    }

    @_spi(Internal) public static let maxSessions = 4
    let root: String, sandbox: Sandbox, redactor: Redactor
    /// Where a person watches the commands (the host's activity log for the run), if anywhere.
    let onLog: (@Sendable (String) -> Void)?
    /// Where every session's pty delivers its output, in order.
    private let delivery = DispatchQueue(label: "studio.agentterm")
    private var sessions: [Int: Session] = [:], nextId = 1

    /// Creates a terminal for a workspace with per-command sandboxing and output redaction.
    public init(root: String, sandbox: Sandbox = Sandbox(), redactor: Redactor = .standard, log: (@Sendable (String) -> Void)? = nil) {
        self.root = root
        self.sandbox = sandbox
        self.redactor = redactor
        onLog = log
    }
    deinit { for s in sessions.values { s.pty.close() } }

    static let secretKey = Rx("TOKEN|SECRET|PASSWORD|PASSWD|CREDENTIAL|API_?KEY|PRIVATE_KEY|^(CLAUDE|ANTHROPIC|OPENAI|CODEX|GEMINI|GOOGLE|STUDIO)_", ci: true)

    @_spi(Internal) public static func environment() -> [String: String] {
        var e = SwilChainCore.environment().filter { !secretKey.test($0.key) }
        let path = (e["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":").map(String.init)
        e["PATH"] = (path + ["/opt/homebrew/bin", "/usr/local/bin"].filter { !path.contains($0) }).joined(separator: ":")
        e["TERM"] = "xterm-256color"; e["NO_COLOR"] = "1"; e["PAGER"] = "cat"; e["GIT_PAGER"] = "cat"; e["GIT_TERMINAL_PROMPT"] = "0"
        if e["LANG"] == nil, e["LC_ALL"] == nil { e["LANG"] = "en_US.UTF-8" }
        return e
    }

    private func log(_ text: String) { onLog?(text) }

    private func report(_ s: Session, waited: Double, lines: Int) async -> String {
        await s.view.wait(max(0, min(waited, 600)))
        let (out, status) = await s.view.take(lines)
        guard let code = status else {
            return "OK: still running as session \(s.id) after \(Int(now() - s.started))s. term_read waits for more output, term_write types into it, term_stop ends it."
                + (out.isEmpty ? "" : "\n" + out)
        }
        let first = sessions.removeValue(forKey: s.id) != nil   // another read waiting on the same exit has already logged it
        let hint = out.contains("sandbox_apply: Operation not permitted") ? "\n(hint: this command starts its own sandbox; swift needs --disable-sandbox here)" : ""
        if first { log("🖥 exit \(code) · \(Int(now() - s.started))s" + (code == 0 ? "" : "\n" + out.lines.suffix(8).joined(separator: "\n"))) }
        return "\(code == 0 ? "OK" : "FAIL"): exit \(code)" + (out.isEmpty ? "" : "\n" + out) + hint
    }

    /// Run a shell command in the app's folder and wait up to `wait` seconds for it to finish. A caller cancelled before the
    /// launch starts nothing. Cancelled during the wait, the wait ends at once and the command stays a session to read or stop.
    public func run(_ command: String, wait: Double = 60, lines: Int = 40) async -> String {
        let cmd = command.trimmed
        if cmd.isEmpty { return "FAIL: empty command" }
        if Task.isCancelled { return "FAIL: cancelled; the command was not started" }
        if sessions.count >= Self.maxSessions { return "FAIL: \(Self.maxSessions) sessions are already running; term_stop one first" }
        let id = nextId
        nextId += 1
        let view = View(redactor)
        guard let pty = Pty(sandbox.shell(cmd, root: root), cwd: root, env: Self.environment(), cols: 200, rows: 50, queue: delivery,
                            onData: { data in try! Blocking.wait { await view.feed(data) } },
                            onExit: { code in Task { await view.finish(code) } }) else {
            return "FAIL: could not start a terminal"
        }
        view.screen.onReply = { [weak pty] in pty?.write($0) }
        let s = Session(id: id, command: cmd, view: view, pty: pty)
        sessions[id] = s
        log("🖥 $ \(cmd.replacingOccurrences(of: "\n", with: " ⏎ ").cut(300))")
        return await report(s, waited: wait, lines: lines)
    }

    private func missing(_ id: Int) -> String {
        let open = sessions.keys.sorted()
        return "FAIL: no session \(id)" + (open.isEmpty ? " (none are running)" : "; running: \(open.map(String.init).joined(separator: ", "))")
    }

    /// Collects up to the requested lines from a session, waiting up to the supplied seconds.
    public func read(_ id: Int, wait: Double = 30, lines: Int = 40) async -> String {
        guard let s = sessions[id] else { return missing(id) }
        return await report(s, waited: wait, lines: lines)
    }

    /// Type into a running session. `text` is sent as typed; "\n" presses Return, and `keys` names like ctrl-c, enter, up are translated.
    public func write(_ id: Int, _ text: String, key: String = "", wait: Double = 2, lines: Int = 40) async -> String {
        guard let s = sessions[id] else { return missing(id) }
        var bytes = text.replacingOccurrences(of: "\n", with: "\r")
        if !key.isEmpty {
            guard let k = Self.key(key) else { return "FAIL: unknown key '\(key)' (enter, tab, escape, up, down, left, right, backspace, ctrl-<letter>)" }
            bytes += k
        }
        s.pty.write(bytes)
        return await report(s, waited: wait, lines: lines)
    }

    @_spi(Internal) public static func key(_ name: String) -> String? {
        let n = name.lowercased().trimmed
        if let k = ["enter": "\r", "return": "\r", "tab": "\t", "escape": "\u{1B}", "esc": "\u{1B}", "backspace": "\u{7F}", "space": " ",
                    "up": "\u{1B}[A", "down": "\u{1B}[B", "right": "\u{1B}[C", "left": "\u{1B}[D"][n] { return k }
        if n.hasPrefix("ctrl-") || n.hasPrefix("ctrl+"), n.count == 6, let c = n.last?.asciiValue, c >= 97, c <= 122 {
            return String(UnicodeScalar(c - 96))
        }
        return nil
    }

    /// Stops the identified terminal session and reports its status.
    public func stop(_ id: Int) async -> String {
        guard let s = sessions[id] else { return missing(id) }
        s.pty.close()
        await s.view.wait(3)
        let out = await s.view.take(10).0
        sessions.removeValue(forKey: id)
        log("🖥 stopped session \(id)")
        return "OK: stopped session \(id)" + (out.isEmpty ? "" : "\n" + out)
    }

    /// Returns a summary of the active terminal sessions.
    public func list() -> String {
        let all = sessions.values.sorted { $0.id < $1.id }
        return all.isEmpty ? "OK: no sessions running"
            : "OK: \(all.count) running\n" + all.map { "\($0.id): \($0.command.cut(80)) (\(Int(now() - $0.started))s)" }.joined(separator: "\n")
    }
    /// term_run, term_read, term_write and term_stop over the terminal `term` returns (called on first use, so it can be lazy).
    /// The tools are synchronous: they run on plain threads (MCP stdio, an agent's tool hop) and wait for the terminal there.
    public static func tools(_ term: @escaping @Sendable () -> AgentTerm) -> [FunctionTool] {
        typealias P = ToolParam
        return [
            FunctionTool(name: "term_run", desc: "Run a shell command (zsh) in the app's folder in Studio's terminal. Sandboxed: writes only inside the app folder, "
                 + "no git commits, network off unless the owner enabled it. Waits wait_s (default 60, max 600); a command still running is kept as a "
                 + "session for term_read/term_write/term_stop. Output is the last `lines` lines (default 40).",
                 params: [.s("command"), .i("wait_s", 0...600), .i("lines", 5...200)]) { a in
                let t = term()
                return try Blocking.wait { await t.run(a["command"].s, wait: Double(a["wait_s"].optInt ?? 60), lines: a["lines"].optInt ?? 40) }
            },
            FunctionTool(name: "term_read", desc: "Wait up to wait_s (default 30) for a running session and return its new output; without session, list the running ones.",
                 params: [.i("session", ToolDispatch.anyInt), .i("wait_s", 0...600), .i("lines", 5...200)]) { a in
                let t = term()
                guard let id = a["session"].optInt else { return try Blocking.wait { await t.list() } }
                return try Blocking.wait { await t.read(id, wait: Double(a["wait_s"].optInt ?? 30), lines: a["lines"].optInt ?? 40) }
            },
            FunctionTool(name: "term_write", desc: "Type into a running session: text is sent as typed (\\n presses Return); key sends one of enter, tab, escape, "
                 + "up, down, left, right, backspace, ctrl-c (any ctrl-letter). Returns the new output.",
                 params: [P(name: "session", type: "integer", range: ToolDispatch.anyInt), .s("text", required: false), .s("key", required: false)]) { a in
                let t = term()
                return try Blocking.wait { await t.write(a["session"].int, a["text"].s, key: a["key"].s) }
            },
            FunctionTool(name: "term_stop", desc: "Stop a running terminal session.", params: [P(name: "session", type: "integer", range: ToolDispatch.anyInt)]) { a in
                let t = term()
                return try Blocking.wait { await t.stop(a["session"].int) }
            },
        ]
    }

    /// The term_* tools over this terminal: the same tools and descriptions as ``tools(_:)``.
    public nonisolated var tools: [FunctionTool] { Self.tools { self } }
}
#endif
