// SQLiteCheckpointer and SQLiteTracer on one database with only their own DDL (a store contract).
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainStore
@_spi(Internal) import SwilChainTrace
@_spi(Internal) import SwilChainMemory
@_spi(Internal) import SwilChainAgents
import XCTest
import os

final class CheckpointerTracerTests: Base {
    func testSQLiteCheckpointerAndTracerStandAloneWithTheirDDL() throws {
        let path = Files.join(tmp, "g.db")
        let db = SQLiteDatabase(path: { path }, prepare: { c in
            guard c.exec(SQLiteCheckpointer.ddl + SQLiteTracer.ddl) else { throw SwilError.runtime(c.errorMessage) }
        })
        let cp = SQLiteCheckpointer(db: db), tracer = SQLiteTracer(db: db)
        let g = StateGraph(nodes: ["a": { s in s["x"] = 1; return "b" }, "b": { _ in nil }], routes: ["a": ["b"]], checkpointer: cp, tracer: tracer)
        let root = tracer.root(run: 5, scope: "demo", name: "run 5")
        XCTAssertEqual(tracer.root(run: 5, scope: "demo", name: "again"), root)          // an open root is reused
        tracer.push(root)
        _ = try g.resume(thread: 5, initial: { Checkpoint(next: "a", state: [:]) }, attrs: SpanAttributes(run: 5, scope: "demo"))
        tracer.pop()
        tracer.close(root, SpanEnd(ok: true))
        XCTAssertEqual(try cp.load(5)?.next, "")
        XCTAssertEqual(try cp.load(5)?.state["x"], 1)
        let tree = try tracer.tree(run: 5)
        XCTAssertEqual(tree.map { String($0.prefix(10)) }, ["work run 5", "  step a 0", "  step b 0"], "\(tree)")
    }
}
