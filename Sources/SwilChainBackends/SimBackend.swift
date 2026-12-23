// Scripted backend for tests and controlled fault injection. Uses no quota. Behaviour comes from the store key `sim` ->
// {backend name: {throttle_until, fail_times, fail_msg, delay_s, data: {node: {...}}, used_pct}}.
import Foundation
@_spi(Internal) import SwilChainCore

/// Simulates provider runs from a key-value store for offline development and testing.
public struct SimBackend: SyncAgentBackend {
    public let name: String
    let host: any BackendHost
    let store: any SyncKeyValueStore
    /// Host-specific shaping of the structured output after the script is applied.
    let shape: (@Sendable (RunSpec, inout JSON) -> Void)?
    /// Creates a simulator with an optional transform for schema-generated answers.
    public init(name: String, host: any BackendHost, store: any SyncKeyValueStore, shape: (@Sendable (RunSpec, inout JSON) -> Void)? = nil) {
        self.name = name
        self.host = host
        self.store = store
        self.shape = shape
    }

    /// Smallest value that satisfies a strict JSON schema.
    @_spi(Internal) public static func fill(_ schema: JSON) -> JSON {
        if let e = schema["enum"].arr.first { return e }
        switch schema["type"].s {
        case "object": return .object(schema["properties"].obj.mapValues(fill))
        case "array": return []
        case "boolean": return true
        case "integer", "number": return 0
        default: return "simulated"
        }
    }

    public func run(_ spec: RunSpec, onSession: (@Sendable (String) -> Void)?) throws -> RunResult {
        var s = try store.get("sim")
        var me = s[name]
        let pool = host.settings(name).pool
        host.observer.simulatedPool(pool, backend: name)
        let sid = spec.resumeId ?? "sim-\(randomHex(4))"
        onSession?(sid)
        var res = RunResult(ok: false, provider: name, model: "sim", sessionId: sid)
        if me["throttle_until"].dbl > now() {
            try host.observer.simulatedReading(pool, usedPct: 100, resetsAt: me["throttle_until"].dbl, note: "simulated throttle")
            try host.observer.throttled(name, resetsAt: me["throttle_until"].dbl, "simulated throttle")
            res.throttled = true
            res.resetsAt = me["throttle_until"].dbl
            res.error = "simulated usage limit"
            return res
        }
        let end = now() + me["delay_s"].dbl
        while now() < end {
            if try host.isCancelled(spec.workId) || Blocking.isCancelled() { throw SwilError.cancelled }
            usleep(50_000)
        }
        if me["fail_times"].int > 0 {
            me["fail_times"] = .int(me["fail_times"].int - 1)
            s[name] = me
            try store.set("sim", s)
            res.error = me["fail_msg"].str ?? "simulated provider failure"
            return res
        }
        if let schema = spec.outSchema {
            var data = Self.fill(schema)
            for (k, v) in me["data"][spec.node].obj { data[k] = v }
            shape?(spec, &data)
            res.data = data
        }
        if spec.tools.contains("write"), me["data"][spec.node]["files_changed"] != .array([]) {   // [] = the run changes nothing
            let f = Files.join(spec.cwd, "docs", "sim", "\(spec.node.isEmpty ? "node" : spec.node).md")
            try Files.write(f, (Files.read(f) ?? "") + "- \(spec.node) by \(name) for work \(spec.workId.map(String.init) ?? "None")\n")
        }
        try host.observer.simulatedReading(pool, usedPct: me["used_pct"].optDbl ?? 5, resetsAt: now() + 3600, note: "simulated")
        res.ok = true
        // The scripted tool call, paired by its id like a provider's; a script names no response, so its issuer stays unknown.
        let recorder = ProviderToolRecorder(spec.capture), call = "\(sid)-tool"
        recorder?.started(id: call, name: "sim_tool")
        res.tools = [["name": "sim_tool", "start": .double(now()), "end": .double(now())]]
        recorder?.ended(id: call, failed: false)
        res.text = "simulated"
        res.usage = ["input": 100, "output": 50, "cached": 0]
        res.costUsd = 0
        res.durationS = me["delay_s"].dbl
        return res
    }
}

// async main API
extension SimBackend {
    /// The turn blocks for minutes, so it runs on Blocking's pool, never on the cooperative pool. Cancelling the task stops it.
    public func run(_ spec: RunSpec, onSession: (@Sendable (String) -> Void)?) async throws -> RunResult {
        try await Blocking.cancellable { try self.run(spec, onSession: onSession) }
    }
}
