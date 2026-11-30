// FairScheduler: one job per group, within the parallel bound.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainStore
@_spi(Internal) import SwilChainTrace
@_spi(Internal) import SwilChainMemory
@_spi(Internal) import SwilChainAgents
import XCTest
import os

final class FairSchedulerTests: Base {
    func testFairSchedulerTakesOnePerGroupWithinTheBound() throws {
        let s = FairScheduler(maxParallel: 2, threadPrefix: "test-job-")
        let jobs = [Job(id: 1, group: "p"), Job(id: 2, group: "p"), Job(id: 3, group: "q"), Job(id: 4, group: "r")]
        XCTAssertEqual(try Blocking.wait { await s.pick(3, from: jobs) { _ in true } }.map(\.id), [1, 3, 4])
        XCTAssertEqual(try Blocking.wait { await s.pick(3, from: jobs) { $0.id != 1 } }.map(\.id), [2, 3, 4])        // a refused claim skips the job
        let gate = DispatchSemaphore(value: 0), ran = OSAllocatedUnfairLock(initialState: [String]())
        let started = try Blocking.wait { try await s.tick({ _ in jobs }, claim: { _ in true }, starting: { _ in }) { j in
            gate.wait()
            let name = Thread.current.name ?? ""
            ran.withLock { $0.append(name) }
        } }
        XCTAssertEqual(started.map(\.id), [1, 3])                                        // bounded at 2
        XCTAssertEqual(try Blocking.wait { await s.pick(3, from: jobs) { _ in true } }.map(\.id), [4])               // running groups wait
        XCTAssertEqual(try Blocking.wait { await s.reap() }, 0)
        gate.signal(); gate.signal()
        try Blocking.wait { await s.waitAll() }
        XCTAssertEqual(ran.withLock { $0 }.sorted(), ["test-job-1", "test-job-3"])
        XCTAssertEqual(try Blocking.wait { await s.reap() }, 2)
    }

    // The ordering behind the Thread Sanitizer reports of 2026-11-30: waitAll runs on one worker thread of the scheduler's
    // queue, and a job that ends then hops back to complete on another worker thread. Repeated so it occurs on every run.
    // The accesses are serialized by the queue, but TSan sees no ordering between jobs on a DispatchSerialQueue executor;
    // .github/tsan-suppressions.txt covers FairScheduler for that reason.
    func testWaitAllReturnsAfterEachRoundOfJobsHasFinished() throws {
        let s = FairScheduler(maxParallel: 2, threadPrefix: "round-job-")
        for round in 0..<400 {
            let gate = DispatchSemaphore(value: 0), finished = Locked(0)
            let jobs = [Job(id: 2 * round, group: "a"), Job(id: 2 * round + 1, group: "b")]
            let started = try Blocking.wait { try await s.tick({ _ in jobs }, claim: { _ in true }, starting: { _ in }) { _ in
                _ = gate.wait(timeout: .now() + 5)
                finished.withValue { $0 += 1 }
            } }
            XCTAssertEqual(started, jobs, "round \(round)")
            gate.signal(); gate.signal()
            try Blocking.wait { await s.waitAll() }
            XCTAssertEqual(finished.v, 2, "round \(round): waitAll returned before its jobs finished")
            XCTAssertEqual(try Blocking.wait { await s.busy }, [:], "round \(round)")
        }
    }
}
