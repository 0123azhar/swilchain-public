// RetryingBackend: which results it retries, its growing capped waits (slept in 1 s slices), and the totals it carries across
// attempts. The host supplies the limits; Studio's own tests cover its config, cancellation and activity log.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainBackends
import Foundation
import XCTest

final class RetryingBackendTests: XCTestCase {
    /// Inner backend with a fixed list of results, one per call (the last repeats).
    final class Scripted: SyncAgentBackend, @unchecked Sendable {
        let name = "scripted"
        var results: [RunResult]
        var calls = 0
        init(_ results: [RunResult]) { self.results = results }
        func run(_ spec: RunSpec, onSession: (@Sendable (String) -> Void)?) throws -> RunResult {
            defer { calls += 1 }
            onSession?("scripted-\(calls)")
            return results[min(calls, results.count - 1)]
        }
    }

    func result(_ ok: Bool, _ error: String = "", usage: JSON = [:], cost: Double? = nil, duration: Double = 0) -> RunResult {
        var r = RunResult(ok: ok, provider: "scripted", model: "m")
        r.error = error
        r.usage = usage
        r.costUsd = cost
        r.durationS = duration
        return r
    }

    func host(_ retry: (Int, Double, Double)) -> FakeHost {
        let h = FakeHost()
        h.settingsValue.retry = retry
        return h
    }

    func testTransientFailuresRepeatWithGrowingCappedWaitsAndSumTheirCost() throws {
        let h = host((3, 1.5, 2))
        let inner = Scripted([result(false, "API Error: socket hang up (ECONNRESET)", usage: ["input": 10, "cached": 0, "output": 5], cost: 0.01, duration: 1),
                              result(false, "503 service unavailable", usage: ["input": 20, "cached": 1, "output": 6], cost: 0.02, duration: 2),
                              result(false, "overloaded", duration: 0.5),
                              result(true, usage: ["input": 100, "cached": 0, "output": 50], cost: 0.1, duration: 3)])
        let sessions = Locked<[String]>([])
        let r = try RetryingBackend(inner, host: h).run(RunSpec(prompt: "p", cwd: "/tmp")) { sessions.v.append($0) }
        XCTAssertTrue(r.ok)
        XCTAssertEqual(inner.calls, 4)
        XCTAssertEqual(sessions.v, ["scripted-0", "scripted-1", "scripted-2", "scripted-3"])
        XCTAssertEqual(r.retries, ["API Error: socket hang up (ECONNRESET)", "503 service unavailable", "overloaded"])
        XCTAssertEqual(r.usage, ["input": 130, "cached": 1, "output": 61])                 // failed attempts still spent tokens
        XCTAssertEqual(try XCTUnwrap(r.costUsd), 0.13, accuracy: 1e-9)
        XCTAssertEqual(r.durationS, 6.5)
        XCTAssertEqual(h.slept, [1, 0.5, 1, 1, 1, 1])                                        // 1.5, then 3 and 6 capped at 2
    }

    func testGivesUpAfterItsAttemptsAndReportsEachRetry() throws {
        let h = host((2, 5, 60))
        let inner = Scripted([result(false, "fetch failed")])
        var spec = RunSpec(prompt: "p", cwd: "/tmp")
        spec.workId = 7
        let r = try RetryingBackend(inner, host: h).run(spec, onSession: nil)
        XCTAssertFalse(r.ok)
        XCTAssertEqual(inner.calls, 3)
        XCTAssertEqual(r.error, "fetch failed")
        XCTAssertEqual(r.retries, ["fetch failed", "fetch failed"])
        XCTAssertEqual(h.slept.reduce(0, +), 15)
        XCTAssertEqual(h.signals, ["activity ↻ scripted glitch (fetch failed); retry 1/2 in 5s", "activity ↻ scripted glitch (fetch failed); retry 2/2 in 10s"])
    }

    func testLimitsLoginsTimeoutsAndOtherFailuresReturnAtOnce() throws {
        var throttled = result(false, "rate limit 503"); throttled.throttled = true
        var auth = result(false, "network: not logged in"); auth.needsAuth = true
        let cases: [(String, RunResult)] = [("rate limit", throttled), ("login", auth), ("timeout", result(false, "timeout")),
                                            ("not transient", result(false, "final message is not JSON")), ("success", result(true))]
        for (label, first) in cases {
            let h = host((2, 5, 60)), inner = Scripted([first, result(true)])
            let got = try RetryingBackend(inner, host: h).run(RunSpec(prompt: "p", cwd: "/tmp"), onSession: nil)
            XCTAssertEqual(inner.calls, 1, label)
            XCTAssertEqual(got.ok, first.ok, label)
            XCTAssertEqual(got.error, first.error, label)
            XCTAssertEqual(got.retries, [], label)
            XCTAssertEqual(h.slept, [], label)
        }
        for attempts in [0, -1] {                                                            // no budget: the first result stands
            let inner = Scripted([result(false, "ECONNRESET")])
            XCTAssertEqual(try RetryingBackend(inner, host: host((attempts, 5, 60))).run(RunSpec(prompt: "p", cwd: "/tmp"), onSession: nil).error, "ECONNRESET")
            XCTAssertEqual(inner.calls, 1, "attempts \(attempts)")
        }
    }

    func testTransientClassifier() {
        for e in ["ECONNRESET", "connection refused", "fetch failed", "529 overloaded", "Bad Gateway", "stream disconnected", "please try again"] {
            XCTAssertTrue(Backends.transient(result(false, e)), e)
        }
        for e in ["", "timeout", "exit 1", "final message is not JSON", "no structured_output in result"] {
            XCTAssertFalse(Backends.transient(result(false, e)), e)
        }
        XCTAssertFalse(Backends.transient(result(true, "ECONNRESET")))
    }
}
