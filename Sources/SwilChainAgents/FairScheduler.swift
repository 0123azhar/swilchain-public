// A fair, bounded job scheduler: at most `maxParallel` jobs run at once, each on its own thread, and one pick takes at most
// one job per group (a project, a tenant) and none from a group that is already running. The caller supplies runnable jobs
// best first (for example, least recently served group first) and a claim (a lease) that may refuse a job for this round.
import Foundation
@_spi(Internal) import SwilChainCore

/// A schedulable unit of work belonging to a fairness group.
public struct Job: Sendable, Equatable {
    /// Identifier used to track a running job.
    public var id: Int
    /// Jobs with this key share scheduling priority.
    public var group: String

    /// Associates a job identifier with its fairness group.
    public init(id: Int, group: String) {
        self.id = id
        self.group = group
    }
}

/// Runs a bounded number of jobs and balances selections across groups.
public actor FairScheduler {
    /// Maximum number of concurrently running jobs.
    public let maxParallel: Int
    let threadPrefix: String
    let stackSize: Int
    /// Active job identifiers mapped to their groups.
    public private(set) var busy: [Int: String] = [:]
    private var finished = Set<Int>()
    private var waiters: [CheckedContinuation<Void, Never>] = []
    // Lease callbacks can perform synchronous I/O. A tick executes atomically on this executor.
    private let executor = DispatchSerialQueue(label: "swilchain.scheduler")
    /// Executor that serializes scheduling decisions.
    public nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }

    /// Threads are named `<threadPrefix><job id>` and get `stackSize` bytes of stack.
    public init(maxParallel: Int, threadPrefix: String = "swilchain-job-", stackSize: Int = 4 << 20) {
        self.maxParallel = maxParallel
        self.threadPrefix = threadPrefix
        self.stackSize = stackSize
    }

    /// Forget jobs that finished since the last call and return the free slots.
    public func reap() -> Int {
        for id in finished { busy.removeValue(forKey: id) }
        finished.removeAll()
        return maxParallel - busy.count
    }

    /// At most `n` of `candidates`, in their order: one per group, none running and none of a running group, each one
    /// claimed (a refused claim skips the job this round). Claims are tried in order and only for jobs that pass the rest.
    public func pick(_ n: Int, from candidates: [Job], claim: @Sendable (Job) throws -> Bool) rethrows -> [Job] {
        if n <= 0 { return [] }
        var out: [Job] = [], seen = Set<String>()
        for j in candidates {
            if seen.contains(j.group) || busy[j.id] != nil || busy.values.contains(j.group) { continue }
            if !(try claim(j)) { continue }
            seen.insert(j.group)
            out.append(j)
            if out.count >= n { break }
        }
        return out
    }

    /// Run `body` for `job` on its own thread; the job counts as running until `body` returns.
    public func start(_ job: Job, _ body: @escaping @Sendable () -> Void) {
        busy[job.id] = job.group
        let t = Thread { [self] in
            body()
            Task { await self.completed(job.id) }
        }
        t.name = "\(threadPrefix)\(job.id)"
        t.stackSize = stackSize
        t.start()
    }

    /// One round: reap, pick up to the free slots, then for each picked job call `starting` (on this thread; a throw stops the
    /// round, jobs already started keep running) and start `body`. Returns the jobs started.
    ///
    /// Every picked job is claimed before the first `starting`. When `starting` throws, that job and the picked jobs after it
    /// are claimed but not started, and the error replaces the result: ``busy`` lists the jobs that did start, and the caller
    /// releases or lets expire the claims of the others.
    @discardableResult
    public func tick(_ candidates: @Sendable (Int) throws -> [Job], claim: @Sendable (Job) throws -> Bool, starting: @Sendable (Job) throws -> Void,
                     _ body: @escaping @Sendable (Job) -> Void) throws -> [Job] {
        let free = reap()
        var started: [Job] = []
        for j in try pick(free, from: free > 0 ? candidates(free) : [], claim: claim) {
            try starting(j)
            start(j) { body(j) }
            started.append(j)
        }
        return started
    }

    private func completed(_ id: Int) {
        finished.insert(id)
        if !waiters.isEmpty && finished.count == busy.count {
            _ = reap()
            let pending = waiters
            waiters.removeAll()
            for waiter in pending { waiter.resume() }
        }
    }

    /// Suspends until no job is running, and returns at once when none is. A job started while it waits, before the running
    /// ones have all finished, is waited for too, so stop starting jobs before waiting for them. Cancellation does not end the wait.
    public func waitAll() async {
        if finished.count == busy.count { _ = reap(); return }
        await withCheckedContinuation { waiters.append($0) }
    }
}
