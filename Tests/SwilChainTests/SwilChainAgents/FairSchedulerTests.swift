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
}
