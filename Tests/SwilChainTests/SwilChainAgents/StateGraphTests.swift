// StateGraph: resume at the unfinished node, failed-node rollback, edge checks, save before approval.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainStore
@_spi(Internal) import SwilChainTrace
@_spi(Internal) import SwilChainMemory
@_spi(Internal) import SwilChainAgents
import XCTest
import os

final class StateGraphTests: Base {
    struct Crash: Error {}

    func testGraphResumesAtTheStepThatDidNotFinish() async throws {
        let runs = OSAllocatedUnfairLock(initialState: [String]()), crash = OSAllocatedUnfairLock(initialState: true)
        var def = StateGraph.Definition()
        def.node("a") { s in runs.withLock { $0.append("a") }; s["a"] = 1; return "b" }
        def.node("b") { s in
            runs.withLock { $0.append("b") }
            if crash.withLock({ c in defer { c = false }; return c }) { throw Crash() }
            s["b"] = 2; return nil
        }
        def.edge("a", "b")
        def.edge("b", "")
        let cp = InMemoryCheckpointer(), g = StateGraph(def, checkpointer: cp)
        let first = { Checkpoint(next: "a", state: ["n": 0]) }
        do { _ = try await g.resume(thread: 1, initial: first, attrs: SpanAttributes()); XCTFail("finished") } catch {}
        let saved = await cp.load(1)
        XCTAssertEqual(saved?.next, "b")                                                 // saved after a, not after the crash
        let end = try await g.resume(thread: 1, initial: first, attrs: SpanAttributes())
        XCTAssertEqual(runs.withLock { $0 }, ["a", "b", "b"])                            // a never runs again
        XCTAssertEqual(end, ["n": 0, "a": 1, "b": 2])
        let done = await cp.load(1)
        XCTAssertEqual(done?.next, "")
    }

    func testAFailedNodesEditsAreNotSaved() async throws {
        let crash = OSAllocatedUnfairLock(initialState: true)
        var def = StateGraph.Definition()
        def.node("a") { s in s["a"] = 1; return "b" }
        def.node("b") { s in
            s["partial"] = true
            if crash.withLock({ c in defer { c = false }; return c }) { throw Crash() }
            return nil
        }
        def.edge("a", "b")
        def.edge("b", "")
        let cp = InMemoryCheckpointer(), g = StateGraph(def, checkpointer: cp)
        let first = { Checkpoint(next: "a", state: [:]) }
        do { _ = try await g.resume(thread: 1, initial: first, attrs: SpanAttributes()); XCTFail("finished") } catch {}
        let saved = await cp.load(1)
        XCTAssertEqual(saved?.next, "b")
        XCTAssertEqual(saved?.state, ["a": 1])                                           // the state before b, without b's edit
        let end = try await g.resume(thread: 1, initial: first, attrs: SpanAttributes())
        XCTAssertEqual(end, ["a": 1, "partial": true])
    }

    func testGraphChecksEdgesAndSavesOnlyBeforeApproval() async throws {
        let cp = InMemoryCheckpointer()
        let bad = StateGraph(nodes: ["a": { _ in "c" }], routes: ["a": ["b"]], checkpointer: cp)
        do { _ = try await bad.run(thread: 1, from: Checkpoint(next: "a", state: [:]), attrs: SpanAttributes()); XCTFail("ran") } catch {
            XCTAssertEqual("\(error)", "workflow route check: step a may not go to c")
        }
        do { _ = try await bad.run(thread: 1, from: Checkpoint(next: "x", state: [:]), attrs: SpanAttributes()); XCTFail("ran") } catch {
            XCTAssertEqual("\(error)", "unknown workflow step x")
        }
        let ask = StateGraph(nodes: ["a": { s in s["asked"] = true; throw SwilError.awaitingApproval("7") },
                                     "p": { s in s["paused"] = true; throw SwilError.paused }], routes: [:], checkpointer: cp)
        do { _ = try await ask.run(thread: 2, from: Checkpoint(next: "a", state: [:]), attrs: SpanAttributes()); XCTFail("ran") } catch {}
        let asked = await cp.load(2)
        XCTAssertEqual(asked?.state["asked"], true)                                      // the approval request is kept
        do { _ = try await ask.run(thread: 3, from: Checkpoint(next: "p", state: [:]), attrs: SpanAttributes()); XCTFail("ran") } catch {}
        let none = await cp.load(3)
        XCTAssertNil(none)                                                               // other suspensions rethrow without a save
    }
}
