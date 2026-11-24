// Retries one agent call with growing waits when it failed for a transient reason. Rate limits and login errors are returned
// unchanged so the caller can switch backend or ask the owner. Limits come from `BackendSettings.retry`, read per run.
import Foundation
@_spi(Internal) import SwilChainCore

/// Repeats transient backend failures within the host's configured retry budget.
public struct RetryingBackend: SyncAgentBackend {
    let inner: any SyncAgentBackend
    let host: any BackendHost
    public var name: String { inner.name }
    /// Wraps a synchronous backend using the host's retry policy and clock delays.
    public init(_ inner: any SyncAgentBackend, host: any BackendHost) {
        self.inner = inner
        self.host = host
    }

    public func run(_ spec: RunSpec, onSession: (@Sendable (String) -> Void)?) throws -> RunResult {
        let c = host.settings(name).retry
        let attempts = max(0, c.attempts), base = c.baseS, cap = c.maxS
        var res = try inner.run(spec, onSession: onSession)
        var n = 0
        while n < attempts, Backends.transient(res) {
            n += 1
            let wait = min(cap, base * pow(2, Double(n - 1)))
            if let w = spec.workId { host.activity(w, "↻ \(name) glitch (\(res.error.cut(80))); retry \(n)/\(attempts) in \(Int(wait))s") }
            var left = wait
            while left > 0 {                                   // stay responsive to cancellation while waiting
                if try host.isCancelled(spec.workId) { throw SwilError.cancelled }
                let d = min(1, left)
                host.sleep(d)
                left -= d
            }
            let prev = res
            res = try inner.run(spec, onSession: onSession)
            res.durationS = round1(res.durationS + prev.durationS)
            res.retries = prev.retries + [prev.error]
            for k in ["input", "cached", "output"] where prev.usage[k].optInt != nil {      // failed attempts still spent tokens
                res.usage[k] = .int(res.usage[k].int + prev.usage[k].int)
            }
            if let c = prev.costUsd { res.costUsd = (res.costUsd ?? 0) + c }
        }
        return res
    }
}

// async main API
extension RetryingBackend {
    /// The turn blocks for minutes, so it runs on Blocking's pool, never on the cooperative pool.
    public func run(_ spec: RunSpec, onSession: (@Sendable (String) -> Void)?) async throws -> RunResult {
        try await Blocking.run { try self.run(spec, onSession: onSession) }
    }
}
