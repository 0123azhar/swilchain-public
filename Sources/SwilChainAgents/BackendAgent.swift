// A generic async agent on one backend. Each turn runs inside one "agent" span and resumes the thread's backend session (from
// ConversationMemory) unless the input asks for a fresh start. A synchronous backend's turns run one at a time on `queue`, off the
// cooperative pool; an async backend's `run` is awaited. Cancelling a turn stops its CLI.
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

    /// One turn. The prompt is the input's text, then its `data` as JSON. A run that failed throws its error. A cancelled turn throws
    /// `CancellationError`: a CLI at work is ended, and a turn that waits for the one before it does not start. Neither adds anything to
    /// the memory.
    public func respond(_ input: AgentInput) async throws -> AgentOutput {
        // A backend run is opaque to capture: its turn, the boundary and the backend's own attempt records, nothing inside.
        // The run's reported usage is the turn's cost, recorded once on its end (a failed run spent tokens too).
        let cap = TurnCapture.begin(agent: name, thread: input.thread, depth: (AgentContext.current.get()?.depth ?? 0) + 1)
        var usage: CaptureUsage?
        do {
            let engine = backend.name, scope = cap?.backend(engine), asked = now()
            let r = try await run(input, asked: asked, capture: scope)
            if cap != nil { usage = CaptureUsage(r) }
            try Task.checkCancellation()               // a run that finished after the cancellation does not complete the turn
            guard r.ok else { throw SwilError.runtime(r.error.isEmpty ? "\(engine) run failed" : r.error) }
            if let m = memory {
                let question = input.text.trimmed.isEmpty ? input.data?.readable() ?? input.text : input.text      // data alone is remembered as its JSON
                try await m.append(input.thread, [ChatTurn(role: "user", text: question, at: asked), ChatTurn(role: "assistant", text: r.text, at: now())])
                try await m.setSession(input.thread, id: r.sessionId, backend: engine, at: now())
            }
            cap?.end(nil, usage: usage)
            return AgentOutput(text: r.text, data: r.data, sessionId: r.sessionId, engine: engine)
        } catch {
            cap?.end(error, usage: usage)
            throw error
        }
    }

    /// The backend run inside its "agent" span. Kept apart from the capture bookkeeping (`TurnCapture.backend` records the boundary
    /// first): Swift 6.1.2 crashed and Swift 6.3.3 hung compiling the function that held both.
    private func run(_ input: AgentInput, asked: Double, capture: CaptureScope?) async throws -> RunResult {
        var spec = base
        spec.prompt = [input.text, input.data?.readable() ?? ""].filter { !$0.isEmpty }.joined(separator: "\n\n")
        if let capture { spec.capture = capture }
        let engine = backend.name
        if !input.fresh, let m = memory { spec.resumeId = try await m.resumeId(input.thread, backend: engine, now: asked) }
        let backend = self.backend, tracer = self.tracer, name = self.name, run = spec
        let attrs = SpanAttributes(run: run.workId, scope: run.project, provider: engine, model: run.model)
        if let sync = backend as? any SyncAgentBackend, let tracer = tracer as? any SyncTracer {
            return try await Blocking.cancellable(on: queue) { try tracer.with("agent", name, attrs) { try sync.run(run, onSession: nil) } }
        }
        return try await tracer.with("agent", name, attrs) { try await backend.run(run, onSession: nil) }
    }
}
