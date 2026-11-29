// Tracing and checkpoint seams. Today's Spans (spans table) and Workflow (wf table) are the first implementations.
import Foundation

/// Identifiers that associate a span with a run, provider or external record.
public struct SpanAttributes: Sendable {
    /// Run identifier for correlating nested operations.
    public var run: Int?
    /// Application namespace containing the operation.
    public var scope: String?
    /// Backend associated with the operation.
    public var provider: String?
    /// Model requested for this operation.
    public var model: String?
    /// Optional application-defined reference.
    public var ref: String?

    /// Associates tracing metadata with an operation.
    public init(run: Int? = nil, scope: String? = nil, provider: String? = nil, model: String? = nil, ref: String? = nil) {
        self.run = run
        self.scope = scope
        self.provider = provider
        self.model = model
        self.ref = ref
    }
}

/// Outcome and usage recorded when closing a span.
public struct SpanEnd: Sendable {
    /// Whether the operation succeeded or suspended normally.
    public var ok: Bool
    /// Failure or suspension details.
    public var error = ""
    /// Provider-reported token or resource counters.
    public var usage: JSON = [:]
    /// Cost in US dollars, when available.
    public var costUsd: Double?
    /// Backend that performed the operation.
    public var provider: String?
    /// Model that performed the operation.
    public var model: String?
    /// Explicit end time in Unix seconds, or nil to use the current time.
    public var ended: Double?

    /// Creates a span outcome with optional usage and timing information.
    public init(ok: Bool, error: String = "", usage: JSON = [:], costUsd: Double? = nil, provider: String? = nil, model: String? = nil,
                ended: Double? = nil) {
        self.ok = ok
        self.error = error
        self.usage = usage
        self.costUsd = costUsd
        self.provider = provider
        self.model = model
        self.ended = ended
    }
}

/// Records timing and outcome for nested units of work.
public protocol Tracer: Sendable {
    /// Opens a span under the supplied parent and returns its identifier.
    func openSpan(_ kind: String, _ name: String, _ attrs: SpanAttributes, parent: Int?, started: Double?) async -> Int
    /// Finishes the identified span with its outcome.
    func closeSpan(_ id: Int, _ end: SpanEnd) async
}

/// Records spans and maintains a parent stack on the calling thread.
public protocol SyncTracer: Tracer {
    /// Parent: `parent`, else the innermost open span on this thread, else the run's newest open step/work span. 0 = not recorded.
    @discardableResult func open(_ kind: String, _ name: String, _ attrs: SpanAttributes, parent: Int?, started: Double?) -> Int
    /// Finishes a span on the calling thread.
    func close(_ id: Int, _ end: SpanEnd)
    /// Makes the span the current parent on this thread.
    func push(_ id: Int)
    /// Restores the previous parent on this thread.
    func pop()
    /// Innermost open span on this thread.
    var current: Int? { get }
}

extension SyncTracer {
    /// Opens a synchronous span off the cooperative executor.
    public func openSpan(_ kind: String, _ name: String, _ attrs: SpanAttributes, parent: Int?, started: Double?) async -> Int {
        try! await Blocking.run { self.open(kind, name, attrs, parent: parent, started: started) }
    }

    /// Closes a synchronous span off the cooperative executor.
    public func closeSpan(_ id: Int, _ end: SpanEnd) async {
        try! await Blocking.run { self.close(id, end) }
    }

    /// Run `body` inside a span that becomes the parent of spans opened meanwhile. Suspensions (approval, quota, pause) close
    /// it ok with a "waiting: " note, so they are not counted as failures and the resumed step is not counted as a retry.
    public func with<T>(_ kind: String, _ name: String, _ attrs: SpanAttributes, _ body: () throws -> T) rethrows -> T {
        let id = open(kind, name, attrs, parent: nil, started: nil)
        push(id)
        defer { pop() }
        do {
            let r = try body()
            close(id, SpanEnd(ok: true))
            return r
        } catch {
            let waiting = (error as? SwilError)?.isSuspension ?? false
            close(id, SpanEnd(ok: waiting, error: (waiting ? "waiting: " : "") + "\(error)"))
            throw error
        }
    }
}

/// The span that async code runs inside (the sync span stack is per thread and cannot follow a task across threads).
public enum SpanContext: Sendable {
    /// Innermost span inherited by child tasks, or nil outside a traced operation.
    public static let current = TaskLocal<Int?>(wrappedValue: nil)
}

extension Tracer {
    /// Async `with`: the parent is `SpanContext.current` (else the tracer's own fallback); open and close run via Blocking.run and
    /// the body runs with `SpanContext.current` = the new span. Suspensions close it ok with a "waiting: " note, as in the sync `with`.
    public func with<T: Sendable>(_ kind: String, _ name: String, _ attrs: SpanAttributes,
                                  _ body: @Sendable () async throws -> T) async throws -> T {
        let parent = SpanContext.current.get()
        let id = await openSpan(kind, name, attrs, parent: parent, started: nil)
        let r: T
        do {
            r = try await SpanContext.current.withValue(id) { try await body() }
        } catch {
            let waiting = (error as? SwilError)?.isSuspension ?? false
            let end = SpanEnd(ok: waiting, error: (waiting ? "waiting: " : "") + "\(error)")
            await closeSpan(id, end)
            throw error
        }
        await closeSpan(id, SpanEnd(ok: true))
        return r
    }
}

/// The default tracer: records nothing. `open` returns 0 ("not recorded"), which `close` ignores.
public struct NoopTracer: SyncTracer {
    /// Creates a tracer that discards all spans.
    public init() {}
    /// Always returns zero, without leaving the calling task.
    public func openSpan(_ kind: String, _ name: String, _ attrs: SpanAttributes, parent: Int?, started: Double?) async -> Int { 0 }
    /// Discards the span outcome, without leaving the calling task.
    public func closeSpan(_ id: Int, _ end: SpanEnd) async {}
    /// Always returns zero, the unrecorded span identifier.
    @discardableResult public func open(_ kind: String, _ name: String, _ attrs: SpanAttributes, parent: Int?, started: Double?) -> Int { 0 }
    /// Discards the span outcome.
    public func close(_ id: Int, _ end: SpanEnd) {}
    /// Ignores the requested parent.
    public func push(_ id: Int) {}
    /// Leaves the empty parent stack unchanged.
    public func pop() {}
    /// Always nil because this tracer holds no spans.
    public var current: Int? { nil }
}

/// A graph's saved position: the next step ("" = finished) and the state after the last step.
public struct Checkpoint: Sendable {
    /// Name of the next step, or an empty string for a completed graph.
    public var next: String
    /// State produced by the most recently checkpointed step.
    public var state: JSON

    /// Captures the next step and its input state.
    public init(next: String, state: JSON) {
        self.next = next
        self.state = state
    }
}

/// Persists workflow progress by thread identifier.
public protocol Checkpointer: Sendable {
    /// Loads the last checkpoint, or nil for a new thread.
    func load(_ thread: Int) async throws -> Checkpoint?
    /// Stores the position and state to resume for this thread.
    func save(_ thread: Int, _ checkpoint: Checkpoint) async throws
}

/// Loads and saves graph state on the calling thread.
public protocol SyncCheckpointer: Checkpointer {
    /// Loads the thread's checkpoint on the calling thread.
    func load(_ thread: Int) throws -> Checkpoint?
    /// Saves the thread's checkpoint on the calling thread.
    func save(_ thread: Int, _ checkpoint: Checkpoint) throws
}
