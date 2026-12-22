// The one bridge between async code (agents, LLMs) and the synchronous, thread-based code everything else uses.
import Foundation
import os

/// Bridging sync code and async code. Nothing else may cross between them.
public enum Blocking: Sendable {
    /// The shared pool for sync work called from async code (concurrent; each call runs start to finish on one thread).
    public static let io = DispatchQueue(label: "swilchain.io", qos: .userInitiated, attributes: .concurrent)

    /// From async code: run sync work (a backend turn, a tool, a SQLite call) on `queue` and await it. Never block the cooperative pool.
    public static func run<T: Sendable>(on queue: DispatchQueue = io, _ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<T, any Error>) in
            queue.async { c.resume(with: Result { try work() }) }
        }
    }

    /// From a plain thread or queue only (A2A worker, CLI, MCP stdio): wait for async work. Asserts (debug) that no Swift task is current.
    @available(*, noasync, message: "Await the operation directly from a task")
    public static func wait<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) throws -> T {
        try wait(until: .distantFuture, work)!
    }

    /// `wait` with a deadline: work that is not done by then is cancelled and left to end by itself, and the answer is nil.
    @available(*, noasync, message: "Await the operation directly from a task")
    @_spi(Internal) public static func wait<T: Sendable>(until deadline: DispatchTime, _ work: @escaping @Sendable () async throws -> T) throws -> T? {
        assert(withUnsafeCurrentTask { $0 == nil }, "Blocking.wait called from a Swift task")
        let done = DispatchSemaphore(value: 0)                 // thread-bound: blocks the calling plain thread until the task ends
        let result = OSAllocatedUnfairLock<Result<T, any Error>?>(initialState: nil)
        let task = Task.detached {
            let r: Result<T, any Error>
            do { r = .success(try await work()) } catch { r = .failure(error) }
            result.withLock { $0 = r }
            done.signal()
        }
        guard done.wait(timeout: deadline) == .success else { task.cancel(); return nil }
        return try result.withLock { $0 }!.get()
    }
}
