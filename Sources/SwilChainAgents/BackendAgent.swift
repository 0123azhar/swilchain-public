// A generic async agent on one backend. Each turn runs inside one "agent" span and resumes the thread's backend session (from
// ConversationMemory) unless the input asks for a fresh start. A synchronous backend's turns run one at a time on `queue`, off the
// cooperative pool; an async backend's `run` is awaited.
import Foundation
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainBackends

/// Runs agent turns through a CLI backend with optional conversation memory.
public actor BackendAgent: Agent {
    public nonisolated let name: String
    let backend: any AgentBackend
    let base: RunSpec
    let memory: (any ConversationMemory)?
    let tracer: any Tracer
    let queue: DispatchQueue

    /// Uses the base run specification as a template for incoming turns.
    public init(name: String, backend: any AgentBackend, base: RunSpec, memory: (any ConversationMemory)? = nil,
                tracer: any Tracer = NoopTracer(), queue: DispatchQueue = DispatchQueue(label: "swilchain.backend-agent")) {
        self.name = name
        self.backend = backend
        self.base = base
        self.memory = memory
        self.tracer = tracer
        self.queue = queue
    }

    public func respond(_ input: AgentInput) async throws -> AgentOutput {
        // A backend run is opaque to capture: its turn, the boundary and the backend's own attempt records, nothing inside.
        // The run's reported usage is the turn's cost, recorded once on its end (a failed run spent tokens too).
        let cap = TurnCapture.begin(agent: name, thread: input.thread, depth: (AgentContext.current.get()?.depth ?? 0) + 1)
        var usage: CaptureUsage?
        do {
            let out = try await turn(input, cap, &usage)
            cap?.end(nil, usage: usage)
            return out
        } catch {
            cap?.end(error, usage: usage)
            throw error
        }
    }

    private func turn(_ input: AgentInput, _ cap: TurnCapture?, _ usage: inout CaptureUsage?) async throws -> AgentOutput {
        var spec = base
        spec.prompt = input.text
        if let cap {
            let boundary = cap.record(.opaqueBoundary, [CaptureLink(.partOf, cap.turn)]) { $0.reason = CaptureCode(rawValue: "backend"); $0.name = cap.name(backend.name, "backend") }
            spec.capture = cap.session.scope.child(boundary, turn: cap.turn)
        }
        let asked = now(), engine = backend.name
        if !input.fresh, let m = memory { spec.resumeId = try await m.resumeId(input.thread, backend: engine, now: asked) }
        let backend = self.backend, tracer = self.tracer, name = self.name, run = spec
        let attrs = SpanAttributes(run: run.workId, scope: run.project, provider: engine, model: run.model)
        let r: RunResult
        if let sync = backend as? any SyncAgentBackend, let tracer = tracer as? any SyncTracer {
            r = try await Blocking.run(on: queue) { try tracer.with("agent", name, attrs) { try sync.run(run, onSession: nil) } }
        } else {
            r = try await tracer.with("agent", name, attrs) { try await backend.run(run, onSession: nil) }
        }
        if cap != nil { usage = CaptureUsage(r) }
        guard r.ok else { throw SwilError.runtime(r.error.isEmpty ? "\(engine) run failed" : r.error) }
        if let m = memory {
            try await m.append(input.thread, [ChatTurn(role: "user", text: input.text, at: asked), ChatTurn(role: "assistant", text: r.text, at: now())])
            try await m.setSession(input.thread, id: r.sessionId, backend: engine, at: now())
        }
        return AgentOutput(text: r.text, data: r.data, sessionId: r.sessionId, engine: engine)
    }
}
