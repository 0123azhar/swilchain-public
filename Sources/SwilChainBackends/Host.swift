// What a CLI agent backend needs from the app that hosts it (studio/FRAMEWORK.md, step 4). Backends read no global config: binaries,
// settings, the tool server command, cancellation, the activity log, the process runner and usage readings all come from the host,
// read on every run so owner edits take effect at once.
import Foundation
@_spi(Internal) import SwilChainCore

/// Per-backend settings, read by the host for each run.
public struct BackendSettings: Sendable {
    /// Model identifiers keyed by cost tier.
    public var models: [String: String]
    /// Reasoning effort overrides keyed by cost tier.
    public var efforts: [String: String]
    /// Codex features disabled for every invocation.
    public var featuresOff: [String]
    /// Retry count and initial and maximum backoff intervals in seconds.
    public var retry: (attempts: Int, baseS: Double, maxS: Double)
    /// Usage pool reported by the simulated backend.
    public var pool: String

    /// Supplies model selection, retry policy and provider-specific settings for a run.
    public init(models: [String: String] = [:], efforts: [String: String] = [:], featuresOff: [String] = [],
                retry: (attempts: Int, baseS: Double, maxS: Double) = (2, 5, 60), pool: String = "") {
        self.models = models
        self.efforts = efforts
        self.featuresOff = featuresOff
        self.retry = retry
        self.pool = pool
    }
}

/// Hook for usage and limit signals the backends see while they run.
public protocol RunObserver: AnyObject, Sendable {
    /// A Claude `rate_limit_event`. True when the limit is reached.
    func rateLimit(_ backend: String, _ info: JSON) throws -> Bool
    /// The run hit a usage limit (message only, or a reported reset time).
    func throttled(_ backend: String, resetsAt: Double?, _ why: String) throws
    /// Codex: the provider-reported usage reading after every run, if any.
    func afterRun(_ backend: String) throws -> JSON?
    /// A simulated backend is about to run on `pool`.
    func simulatedPool(_ pool: String, backend: String)
    /// A simulated usage reading for `pool`.
    func simulatedReading(_ pool: String, usedPct: Double, resetsAt: Double, note: String) throws
}

/// A tool server a CLI agent is launched with.
public struct MCPLaunch: Sendable {
    /// Executable used to start the tool server.
    public var command: String
    /// Arguments passed to the executable in order.
    public var args: [String]
    /// Environment entries supplied to the server process.
    public var env: [String: String]
    /// The name every CLI registers this server under, default ``defaultServerName``.
    ///
    /// Models see it in qualified tool names (`mcp__<name>__<tool>`), Claude Code's `--allowedTools` and Codex's `mcp_servers.<name>`
    /// keys use it, and recorded tool names keep it. Use 1–32 lowercase letters, digits and hyphens, starting with a letter or
    /// digit: a run with any other name throws before the CLI starts. An extra server with the same id is left out, so the host's
    /// own server always keeps this name. Pass the same name as `hostServer` to ``CLIStream/run(_:stdin:cwd:timeoutS:env:hostServer:activity:isCancelled:onLine:)``
    /// and ``StreamSummary/line(_:hostServer:)`` so activity lines show the host's tools without the prefix.
    public var serverName: String
    /// The server name used when a host does not choose one: `studio`.
    public static let defaultServerName = "studio"

    /// Describes a stdio tool server launch, registered as ``defaultServerName``.
    public init(command: String, args: [String], env: [String: String]) {
        self.init(command: command, args: args, env: env, serverName: MCPLaunch.defaultServerName)
    }

    /// Describes a stdio tool server launch, registered as `serverName`.
    public init(command: String, args: [String], env: [String: String], serverName: String) {
        self.command = command
        self.args = args
        self.env = env
        self.serverName = serverName
    }

    /// `serverName`, or an error naming it when a CLI configuration key or a qualified tool name could not carry it intact
    /// (Codex reads dots as TOML key separators; Claude Code splits tool names on `__`).
    func checkedServerName() throws -> String {
        guard Self.serverNameRx.test(serverName) else {
            throw SwilError.value("invalid MCP server name \(J(serverName).dump()): use 1-32 lowercase letters, digits and hyphens")
        }
        return serverName
    }
    static let serverNameRx = Rx(#"\A[a-z0-9][a-z0-9-]{0,31}\z"#)
}

/// What an extra tool server gets in secret. The host puts the values into the environment of the CLI; only their names are written into its
/// arguments and settings, because every process of the Mac can read arguments.
struct ServerSecrets {
    let env: [String], headers: [(header: String, name: String)]

    init(_ x: JSON) throws {
        env = x["envFrom"].arr.map(\.s)
        headers = x["headersFrom"].obj.sorted { $0.key < $1.key }.map { ($0.key, $0.value.s) }
        guard (env + headers.map(\.name)).allSatisfy({ Self.nameRx.test($0) }) else {
            throw SwilError.value("MCP server \(x["id"].dump()): envFrom and headersFrom take names of environment variables, not values")
        }
    }
    static let nameRx = Rx(#"\A[A-Za-z_][A-Za-z0-9_]*\z"#)

    /// `entry` with references that Claude Code and Gemini CLI replace by the values when they start the server.
    func added(to entry: JSON) -> JSON {
        var e = entry
        for n in env where e["url"].s.isEmpty { e["env"][n] = J("${\(n)}") }
        for h in headers where !e["url"].s.isEmpty { e["headers"][h.header] = J("${\(h.name)}") }
        return e
    }
}

/// Supplies live settings, process execution and observations to CLI backends.
public protocol BackendHost: AnyObject, Sendable {
    /// Path of the CLI for `backend`, "" when it is not installed.
    func binary(_ backend: String) -> String
    /// Reads the current policy for a named backend.
    func settings(_ backend: String) -> BackendSettings
    /// The CLI's own built-in capabilities (read, write, web) this run keeps.
    func nativeTools(_ spec: RunSpec) -> Set<String>
    /// How the CLI launches the host's tool server for `role`.
    func mcpCommand(role: String, project: String, run: Int?, actor: String) -> MCPLaunch
    /// Further tool servers: {id, url, headersFrom} (HTTP) or {id, command, args, env, envFrom} (stdio). `env` can be read by every process of the
    /// Mac. A secret goes into the environment of the CLI's process (`stream`) and is named here: `envFrom` lists variables that the server gets,
    /// `headersFrom` says for a header which variable holds its whole value.
    func extraMCPServers() -> [JSON]
    /// Returns whether the identified run should stop.
    func isCancelled(_ run: Int?) throws -> Bool
    /// Records one human-readable activity line for a run.
    func activity(_ run: Int, _ line: String)
    /// Recipient of usage and rate-limit signals.
    var observer: any RunObserver { get }
    /// Run a CLI and feed its output lines to `onLine` (normally `CLIStream.run`). Returns (exit code, why it stopped, stderr tail).
    func stream(_ args: [String], stdin: String, cwd: String, timeoutS: Double, run: Int?,
                onLine: (String) throws -> Void) throws -> (code: Int32, why: String, err: String)
    /// Waits for the retry backoff interval, in seconds.
    func sleep(_ seconds: Double)
}

/// Error classes shared by the backends.
@_spi(Internal) public enum Backends: Sendable {
    static let throttleRx = Rx("usage limit|rate limit|rate_limit|limit reached|too many requests|quota", ci: true)
    static let authRx = Rx("not logged in|please run /login|authentication|unauthorized|401|login required|sign in", ci: true)

    /// Brief network/CLI glitches worth repeating one call for (not limits, logins, timeouts or bad output).
    static let transientRx = Rx("ECONNRESET|ECONNREFUSED|ETIMEDOUT|EAI_AGAIN|ENOTFOUND|socket hang up|network|connection (reset|refused|closed|error)|"
                                       + "fetch failed|overloaded|529|502|503|504|bad gateway|service unavailable|internal server error|stream (error|disconnected)|"
                                       + "temporarily unavailable|try again", ci: true)

    @_spi(Internal) public static func transient(_ r: RunResult) -> Bool {
        !r.ok && !r.throttled && !r.needsAuth && r.error != "timeout" && transientRx.test(r.error)
    }
}

extension SyncAgentBackend {
    /// Async entry point: runs the synchronous turn on `queue`, off the cooperative pool. Cancelling the task stops it: a turn that
    /// waits for the queue does not start, and a CLI that the host runs through `CLIStream.run` is ended.
    public func run(_ spec: RunSpec, queue: DispatchQueue, onSession: (@Sendable (String) -> Void)? = nil) async throws -> RunResult {
        try await Blocking.cancellable(on: queue) { try self.run(spec, onSession: onSession) }
    }
}
