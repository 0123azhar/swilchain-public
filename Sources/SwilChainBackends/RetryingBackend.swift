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
        let rec = AttemptCapture(spec.capture, backend: name, budget: attempts + 1)
        var res = try rec.attempt(1, enabledBy: nil) { try inner.run($0.map { var s = spec; s.capture = $0; return s } ?? spec, onSession: onSession) }
        var n = 0
        while n < attempts, Backends.transient(res.result) {
            n += 1
            let wait = min(cap, base * pow(2, Double(n - 1)))
            let decision = rec.retry(after: res.ended, attempt: n, waitS: wait)
            if let w = spec.workId { host.activity(w, "↻ \(name) glitch (\(res.result.error.cut(80))); retry \(n)/\(attempts) in \(Int(wait))s") }
            var left = wait
            while left > 0 {                                   // stay responsive to cancellation while waiting
                if try host.isCancelled(spec.workId) || Blocking.isCancelled() { rec.cancelled(after: decision); throw SwilError.cancelled }
                let d = min(1, left)
                host.sleep(d)
                left -= d
            }
            let prev = res.result
            res = try rec.attempt(n + 1, enabledBy: decision) { try inner.run($0.map { var s = spec; s.capture = $0; return s } ?? spec, onSession: onSession) }
            res.result.durationS = round1(res.result.durationS + prev.durationS)
            res.result.retries = prev.retries + [prev.error]
            for k in ["input", "cached", "output"] where prev.usage[k].optInt != nil {      // failed attempts still spent tokens
                res.result.usage[k] = .int(res.result.usage[k].int + prev.usage[k].int)
            }
            if let c = prev.costUsd { res.result.costUsd = (res.result.costUsd ?? 0) + c }
            res.result.usageUnreported.formIntersection(prev.usageUnreported)      // reported by any attempt counts as reported
        }
        if Backends.transient(res.result) { rec.exhausted(after: res.ended, attempt: n + 1) }
        return res.result
    }
}

/// What a capture records of one wrapped backend run: each attempt, each decision to repeat it, and cancellation while waiting.
/// Does nothing without an active capture.
struct AttemptCapture {
    let scope: CaptureScope?
    let backend: String
    let budget: Int

    init(_ scope: CaptureScope?, backend: String, budget: Int) {
        self.scope = scope?.session.isActive == true ? scope : nil
        self.backend = backend
        self.budget = budget
    }

    /// One attempt: its start, the inner run under the attempt's scope, and its end with this attempt's own usage.
    func attempt(_ n: Int, enabledBy: CaptureEventID?, _ run: (CaptureScope?) throws -> RunResult) throws -> (result: RunResult, ended: CaptureEventID?) {
        guard let scope else { return (try run(nil), nil) }
        let s = scope.session
        var links = scope.parent.map { [CaptureLink(.partOf, $0)] } ?? []
        if let enabledBy { links.append(CaptureLink(.enabledBy, enabledBy)) }
        let started = s.record(.backendStarted, turn: scope.turn, links: links, root: scope.parent == nil && n == 1) {
            $0.name = s.name(backend, "backend")
            $0.attempt = n
            $0.budget = budget
        }
        let r: RunResult
        do { r = try run(scope.child(started)) } catch {
            s.record(.backendEnded, turn: scope.turn, links: [CaptureLink(.endOf, started)]) {
                $0.attempt = n
                $0.outcome = CaptureCode.of(error) == .cancelled ? .cancelled : .failed
                $0.reason = CaptureCode.of(error)
                $0.durationNs = s.since(started)
            }
            throw error
        }
        let ended = s.record(.backendEnded, turn: scope.turn, links: [CaptureLink(.endOf, started)]) {
            $0.attempt = n
            $0.outcome = r.ok ? .ok : Backends.transient(r) ? .retryable : .failed
            if !r.ok { $0.reason = Backends.transient(r) ? .transient : r.throttled ? CaptureCode(rawValue: "throttled") : r.needsAuth ? CaptureCode(rawValue: "needsAuth") : .failed }
            $0.durationNs = s.since(started)
            $0.model = r.model.isEmpty ? nil : s.name(r.model, "model")
            $0.usage = CaptureUsage(r)
        }
        return (r, ended)
    }

    /// The decision to repeat the run after attempt `attempt` failed transiently.
    func retry(after failed: CaptureEventID?, attempt: Int, waitS: Double) -> CaptureEventID? {
        decision(after: failed, attempt: attempt, retry: true, waitS: waitS)
    }

    /// The decline once the host's retries are used up.
    func exhausted(after failed: CaptureEventID?, attempt: Int) { _ = decision(after: failed, attempt: attempt, retry: false, waitS: 0) }

    func decision(after failed: CaptureEventID?, attempt: Int, retry: Bool, waitS: Double) -> CaptureEventID? {
        guard let scope else { return nil }
        let s = scope.session
        return s.record(.backendRetry, turn: scope.turn, links: failed.map { [CaptureLink(.decidedAfter, $0)] } ?? []) {
            $0.attempt = attempt
            $0.budget = budget
            $0.source = "RetryingBackend"
            $0.requested = retry ? .retry : .decline
            $0.effective = retry ? .retry : .decline
            $0.reason = retry ? .transient : CaptureCode(rawValue: "budgetExhausted")
            if retry { $0.delayNs = UInt64(max(0, waitS) * 1_000_000_000) }
        }
    }

    /// The host cancelled the run while it waited to repeat it.
    func cancelled(after decision: CaptureEventID?) {
        guard let scope else { return }
        scope.session.record(.backendCancelled, turn: scope.turn, links: decision.map { [CaptureLink(.decidedAfter, $0)] } ?? []) {
            $0.outcome = .cancelled
            $0.reason = .cancelled
        }
    }
}

// async main API
extension RetryingBackend {
    /// The turn blocks for minutes, so it runs on Blocking's pool, never on the cooperative pool. Cancelling the task stops it.
    public func run(_ spec: RunSpec, onSession: (@Sendable (String) -> Void)?) async throws -> RunResult {
        try await Blocking.cancellable { try self.run(spec, onSession: onSession) }
    }
}
