// A checkpointed state graph: named nodes that read and update one JSON state and name the next node, edges that say which
// next nodes each node may name, and a Checkpointer that saves the position after every step, so a run that crashed or
// stopped resumes at the node that did not finish. Each step runs inside a "step" span of the injected Tracer.
// The synchronous run takes sync nodes and a SyncCheckpointer; the async run takes both kinds of node and any Checkpointer.
import Foundation
import os
@_spi(Internal) import SwilChainCore

/// Runs named steps against JSON state and checkpoints progress between steps.
public final class StateGraph: Sendable {
    /// A node: reads and updates the run state and returns the next node's name (nil or "" = finish).
    public typealias Node = @Sendable (inout JSON) throws -> String?
    /// An async node (an agent turn, a remote call). Only the async `run` can take it.
    public typealias AsyncNode = @Sendable (inout JSON) async throws -> String?

    /// A graph's nodes and edges, built with `node(_:_:)`, `asyncNode(_:_:)` and `edge(_:_:)` or given whole.
    public struct Definition: Sendable {
        /// Synchronous step implementations indexed by name.
        public var nodes: [String: Node]
        /// Async nodes; one replaces a sync node of the same name.
        public var asyncNodes: [String: AsyncNode]
        /// Allowed next nodes per node ("" = finish). A node without an entry may go anywhere.
        public var edges: [String: Set<String>]

        /// Declares steps and their permitted transitions.
        public init(nodes: [String: Node] = [:], asyncNodes: [String: AsyncNode] = [:], edges: [String: Set<String>] = [:]) {
            self.nodes = nodes
            self.asyncNodes = asyncNodes
            self.edges = edges
        }

        /// Registers a synchronous step under the supplied name.
        public mutating func node(_ name: String, _ run: @escaping Node) { nodes[name] = run }
        /// Registers a suspending step under the supplied name.
        public mutating func asyncNode(_ name: String, _ run: @escaping AsyncNode) { asyncNodes[name] = run }
        /// Allow `from` to go to each of `to` ("" = finish).
        public mutating func edge(_ from: String, _ to: String...) { edges[from, default: []].formUnion(to) }
    }

    enum Step: Sendable {
        case sync(Node)
        case async(AsyncNode)
    }

    let steps: [String: Step]
    let routes: [String: Set<String>]
    let checkpointer: any Checkpointer
    let tracer: any Tracer

    /// `routes` are the edges: a node that names a next node outside its set stops the run instead of taking a wrong path.
    /// The synchronous `start`/`run`/`resume` need a SyncCheckpointer and sync nodes.
    public init(nodes: [String: Node], asyncNodes: [String: AsyncNode] = [:], routes: [String: Set<String>],
                checkpointer: any Checkpointer, tracer: any Tracer = NoopTracer()) {
        self.steps = nodes.mapValues { Step.sync($0) }.merging(asyncNodes.mapValues { Step.async($0) }) { $1 }
        self.routes = routes
        self.checkpointer = checkpointer
        self.tracer = tracer
    }

    /// Builds an executable graph with the given persistence and tracing services.
    public convenience init(_ definition: Definition, checkpointer: any Checkpointer, tracer: any Tracer = NoopTracer()) {
        self.init(nodes: definition.nodes, asyncNodes: definition.asyncNodes, routes: definition.edges, checkpointer: checkpointer, tracer: tracer)
    }

    /// Where `thread` stands: its saved checkpoint, else `initial()`, which is saved before anything runs. A saved state that
    /// is unreadable is replaced by the initial state at the saved position.
    public func start(thread: Int, initial: () throws -> Checkpoint) throws -> Checkpoint {
        let cp = try syncCheckpointer()
        if let saved = try cp.load(thread) {
            return saved.state.isNull ? Checkpoint(next: saved.next, state: try initial().state) : saved
        }
        let first = try initial()
        try cp.save(thread, first)
        return first
    }

    /// Run from `start` until a node finishes the run, and return the final state. The position is saved after every step,
    /// so a finished step never runs again. A step that throws `.awaitingApproval` is saved first (its state may hold the
    /// request), then the error is rethrown; any other error rethrows without a save, so the step runs again on resume.
    /// A save that throws ends the run with its error, so the step it would have saved also runs again. A step therefore
    /// replays whenever it did not finish and get saved (it threw, the run was cancelled or the process stopped while it ran,
    /// or its save failed), from its start: a node whose work reaches outside the state (sends a message, charges a card)
    /// must make that work idempotent. This run has no task to cancel; a node stops it by throwing.
    public func run(thread: Int, from start: Checkpoint, attrs: SpanAttributes) throws -> JSON {
        let cp = try syncCheckpointer()
        guard let tracer = tracer as? any SyncTracer else { throw SwilError.runtime("workflow tracer is async: run the graph with await") }
        var state = start.state, next = start.next
        while !next.isEmpty {
            guard let step = steps[next] else { throw SwilError.runtime("unknown workflow step \(next)") }
            guard case .sync(let node) = step else { throw SwilError.runtime("workflow step \(next) is async: run the graph with await") }
            do {
                let cur = next
                let to = try tracer.with("step", cur, attrs) { try node(&state) } ?? ""
                if let ok = routes[next], !ok.contains(to) {
                    throw SwilError.runtime("workflow route check: step \(next) may not go to \(to.isEmpty ? "finish" : to)")
                }
                next = to
            } catch SwilError.awaitingApproval(let id) {
                try cp.save(thread, Checkpoint(next: next, state: state))
                throw SwilError.awaitingApproval(id)
            }
            try cp.save(thread, Checkpoint(next: next, state: state))
        }
        return state
    }

    /// `start` then `run`: a new thread begins at `initial()`, a known one resumes where it stopped.
    public func resume(thread: Int, initial: () throws -> Checkpoint, attrs: SpanAttributes) throws -> JSON {
        try run(thread: thread, from: start(thread: thread, initial: initial), attrs: attrs)
    }

    func syncCheckpointer() throws -> any SyncCheckpointer {
        guard let cp = checkpointer as? any SyncCheckpointer else {
            throw SwilError.runtime("workflow checkpointer is async: run the graph with await")
        }
        return cp
    }
}

// async main API
extension StateGraph {
    /// Async `start`: the same rule as the synchronous one, over any Checkpointer.
    public func start(thread: Int, initial: () throws -> Checkpoint) async throws -> Checkpoint {
        if let saved = try await checkpointer.load(thread) {
            return saved.state.isNull ? Checkpoint(next: saved.next, state: try initial().state) : saved
        }
        let first = try initial()
        try await checkpointer.save(thread, first)
        return first
    }

    /// Async `run`: the same saves, routes and errors as the synchronous one. Sync nodes run via Blocking.run, inside the step span.
    /// A cancelled run starts no more steps: the step in progress runs on, its checkpoint is saved if it finishes, and the run
    /// then throws `CancellationError`. A node that throws when it sees the cancellation (an agent turn does) is not saved and
    /// runs again on resume. Sync nodes cannot see the cancellation, so a cycle of them also ends at the next step.
    public func run(thread: Int, from start: Checkpoint, attrs: SpanAttributes) async throws -> JSON {
        var state = start.state, next = start.next
        while !next.isEmpty {
            try Task.checkCancellation()                   // checked before each step, after the previous one was saved
            guard let step = steps[next] else { throw SwilError.runtime("unknown workflow step \(next)") }
            let cell = OSAllocatedUnfairLock(initialState: state)
            do {
                let cur = next
                let to = try await tracer.with("step", cur, attrs) { try await self.perform(step, cell) } ?? ""
                if let ok = routes[next], !ok.contains(to) {
                    throw SwilError.runtime("workflow route check: step \(next) may not go to \(to.isEmpty ? "finish" : to)")
                }
                next = to
            } catch SwilError.awaitingApproval(let id) {
                state = cell.withLock { $0 }
                try await checkpointer.save(thread, Checkpoint(next: next, state: state))
                throw SwilError.awaitingApproval(id)
            }
            state = cell.withLock { $0 }
            try await checkpointer.save(thread, Checkpoint(next: next, state: state))
        }
        return state
    }

    /// Async `start` then `run`.
    public func resume(thread: Int, initial: () throws -> Checkpoint, attrs: SpanAttributes) async throws -> JSON {
        try await run(thread: thread, from: start(thread: thread, initial: initial), attrs: attrs)
    }

    /// One step on the state in `cell`; the state a node leaves (also when it throws) is written back to `cell`.
    func perform(_ step: Step, _ cell: OSAllocatedUnfairLock<JSON>) async throws -> String? {
        switch step {
        case .async(let node):
            var s = cell.withLock { $0 }
            defer { let out = s; cell.withLock { $0 = out } }
            return try await node(&s)
        case .sync(let node):
            let span = SpanContext.current.get(), tracer = self.tracer as? any SyncTracer
            return try await Blocking.run {
                if let id = span { tracer?.push(id) }
                defer { if span != nil { tracer?.pop() } }
                var s = cell.withLock { $0 }
                defer { let out = s; cell.withLock { $0 = out } }
                return try node(&s)
            }
        }
    }
}

/// A Checkpointer in memory (tests, short-lived graphs).
public actor InMemoryCheckpointer: Checkpointer {
    private var saved: [Int: Checkpoint] = [:]

    /// Starts with no saved checkpoints.
    public init() {}

    public func load(_ thread: Int) -> Checkpoint? { saved[thread] }
    public func save(_ thread: Int, _ checkpoint: Checkpoint) { saved[thread] = checkpoint }
}
