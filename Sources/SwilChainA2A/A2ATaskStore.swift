// A2A task stores: the server's tasks as one JSON value {tasks: {id: task}, context: contextId of the agent conversation, client: the
// client of that conversation}. A task is {id, context, client, state, created, at, user: {id, text, data}, reply?}.
// Every write prunes first, so retention cannot be skipped.
import Foundation
@_spi(Internal) import SwilChainCore

/// How long tasks live. Unfinished tasks are never pruned.
public struct A2ARetention: Sendable {
    /// Maximum retained task count and retention interval in seconds.
    public var maxTasks: Int, keepFor: Double
    /// Sets how many tasks to retain and for how long.
    public init(maxTasks: Int = 100, keepFor: Double = 7 * 86400) {
        self.maxTasks = maxTasks
        self.keepFor = keepFor
    }

    /// Finished tasks go after `keepFor` seconds; past `maxTasks` the oldest finished ones go first.
    public func prune(_ s: inout JSON, now t: Double) {
        let terminal = A2AServer.terminal
        var tasks = s["tasks"].obj.filter { !terminal.contains($0.value["state"].s) || $0.value["at"].dbl > t - keepFor }
        let old = tasks.filter { terminal.contains($0.value["state"].s) }.sorted { $0.value["at"].dbl < $1.value["at"].dbl }
        for (id, _) in old.prefix(max(0, tasks.count - maxTasks)) { tasks[id] = nil }
        s["tasks"] = .object(tasks)
    }
}

/// Serializes access to the server's JSON task and context records.
public protocol A2ATaskStore: AnyObject, Sendable {
    /// Policy applied when pruning stored tasks.
    var retention: A2ARetention { get }
    /// The whole store; `[:]` when empty.
    func load() async -> JSON
    /// Read, prune, change and write as one step (requests and the turn consumer both write).
    /// There is no failure result: a store that cannot save answers as if it had (see `KVTaskStore`).
    @discardableResult
    func mutate<T: Sendable>(_ f: @escaping @Sendable (inout JSON) -> T) async -> T
}

/// Runs each read-modify-write without suspension on an executor for blocking store I/O.
///
/// Best effort: a backing-store error is not reported. `load()` answers `[:]` when the value cannot be read. `mutate`
/// answers as if its change had been saved: it applies the change to an empty store when the value cannot be read, and
/// the change is lost when it cannot be written. So `A2AServer` can acknowledge a task it never saved, which a later
/// GetTask answers with task not found and whose turn never runs. A task whose turn start or end was not saved stays
/// `submitted` or `working`, and counts toward `maxWaiting`, until the next `recover()`, although its agent may have
/// answered. `InMemoryTaskStore` cannot fail but keeps nothing across a restart.
public actor KVTaskStore: A2ATaskStore {
    private let store: any SyncKeyValueStore, key: String
    public let retention: A2ARetention
    private let executor = DispatchSerialQueue(label: "swilchain.a2a.store")
    /// Serializes blocking storage operations on a dedicated executor.
    public nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }

    /// Persists the server's task records under one key.
    public init(store: any SyncKeyValueStore, key: String = "a2a", retention: A2ARetention = .init()) {
        self.store = store
        self.key = key
        self.retention = retention
    }

    public func load() -> JSON { (try? store.get(key)).flatMap { $0.isNull ? nil : $0 } ?? [:] }

    @discardableResult
    public func mutate<T: Sendable>(_ f: @escaping @Sendable (inout JSON) -> T) -> T {
        var result: T?
        try? store.update(key) { s in
            if s.isNull { s = [:] }
            retention.prune(&s, now: now())
            result = .some(f(&s))
        }
        if let result { return result }
        // Preserve this store's best-effort contract when its backing store cannot be opened.
        var empty: JSON = [:]
        retention.prune(&empty, now: now())
        return f(&empty)
    }
}

/// Tasks in memory (tests, short-lived servers).
public actor InMemoryTaskStore: A2ATaskStore {
    public nonisolated let retention: A2ARetention
    private var value: JSON = [:]

    /// Creates an empty process-local task store.
    public init(retention: A2ARetention = .init()) { self.retention = retention }

    public func load() -> JSON { value }

    @discardableResult
    public func mutate<T: Sendable>(_ f: @escaping @Sendable (inout JSON) -> T) -> T {
        retention.prune(&value, now: now())
        return f(&value)
    }
}

/// Blocking.run for work that cannot throw (Blocking rethrows only the work's own errors).
func offPool<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T { try! await Blocking.run(work) }

/// Blocking.wait for async work that cannot throw. From a plain thread only.
@available(*, noasync)
func waitFor<T: Sendable>(_ work: @escaping @Sendable () async -> T) -> T { try! Blocking.wait(work) }
