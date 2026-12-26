// Thread-bound conformers across modules hop off the cooperative pool through their async protocol.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainStore
@_spi(Internal) import SwilChainBackends
@_spi(Internal) import SwilChainTools
@_spi(Internal) import SwilChainHTTP
@_spi(Internal) import SwilChainMCP
@_spi(Internal) import SwilChainRAG
@_spi(Internal) import SwilChainMemory
@_spi(Internal) import SwilChainAgents
@_spi(Internal) import SwilChainA2A
import XCTest

final class ThreadBoundTests: Base {
    static func inTask() -> Bool { withUnsafeCurrentTask { $0 != nil } }

    /// A sync-tier store that records, per call, whether a Swift task was current.
    final class Probe: SyncKeyValueStore {
        let inTask = Locked<[Bool]>([]), d = Locked<[String: JSON]>([:])
        func update(_ key: String, _ edit: (inout JSON) -> Void) throws {
            inTask.v.append(ThreadBoundTests.inTask())
            d.withValue { edit(&$0[key, default: .null]) }
        }
        func get(_ key: String) throws -> JSON { inTask.v.append(ThreadBoundTests.inTask()); return d.v[key] ?? .null }
        func set(_ key: String, _ value: JSON) throws { inTask.v.append(ThreadBoundTests.inTask()); d.v[key] = value }
    }

    func testThreadBoundConformersHopOffThePoolThroughTheirAsyncProtocol() async throws {
        let seen = Locked<[Bool]>([]), file = Files.join(tmp, "c.db")
        let db = SQLiteDatabase(path: { seen.v.append(ThreadBoundTests.inTask()); return file }, prepare: { c in
            let ddl = "CREATE TABLE IF NOT EXISTS kv(key TEXT PRIMARY KEY, value TEXT);" + SQLiteCheckpointer.ddl + SQLiteRetriever.ddl
            guard c.exec(ddl) else { throw SwilError.runtime(c.errorMessage) }
        })
        func hopped(_ what: String, _ body: () async throws -> Void) async rethrows {
            seen.v = []
            try await body()
            XCTAssertFalse(seen.v.isEmpty, what)
            XCTAssertFalse(seen.v.contains(true), "\(what) ran on the cooperative pool")
        }
        let kv: any KeyValueStore = db, cp: any Checkpointer = SQLiteCheckpointer(db: db)
        let rag = SQLiteRetriever(db: db), index: any DocumentIndex = rag, lessons: any Memory = RetrieverMemory(index: rag, kind: "lesson")
        try await hopped("SQLiteDatabase") { try await kv.set("k", ["n": 1]); let v = try await kv.get("k"); XCTAssertEqual(v["n"].int, 1) }
        try await hopped("SQLiteCheckpointer") {
            try await cp.save(1, Checkpoint(next: "b", state: ["x": 1]))
            let saved = try await cp.load(1)
            XCTAssertEqual(saved?.next, "b")
        }
        try await hopped("SQLiteRetriever") {
            try await index.ingest(scope: "app", source: "a.md", text: "wombat burrow notes", kind: "doc", title: "A", revision: "1", sdk: "", ttlDays: nil)
            let docs = try await index.search(RetrievalQuery(text: "wombat", scopes: ["app"], semantic: false))
            XCTAssertEqual(docs.map(\.source), ["a.md"])
        }
        try await hopped("RetrieverMemory") { _ = try await lessons.recall("wombat", scope: "app", k: 3, maxChars: 500) }
        let tool: any Tool = FunctionTool(name: "probe", desc: "probe", params: []) { _ in
            seen.v.append(ThreadBoundTests.inTask()); return "OK"
        }
        try await hopped("FunctionTool") { let out = try await tool.call([:]); XCTAssertEqual(out, "OK") }

        let probe = Probe(), conv: any ConversationMemory = KVConversationMemory(store: probe, prefix: "c.", limit: 5, sessionTTL: 60)
        try await conv.append("t", [ChatTurn(role: "user", text: "hi", at: 1)])
        let history = try await conv.history("t")
        XCTAssertEqual(history.map(\.text), ["hi"])
        XCTAssertEqual(Set(probe.inTask.v), [false])                                    // KVConversationMemory hopped
        let backend: any AgentBackend = SimBackend(name: "s", host: FakeHost(), store: probe)
        probe.inTask.v = []
        let r = try await backend.run(RunSpec(prompt: "p", cwd: tmp), onSession: nil)
        XCTAssertTrue(r.ok, r.error)
        XCTAssertEqual(Set(probe.inTask.v), [false])                                    // the sync run happened off the pool
        let inline: any KeyValueStore = probe
        probe.inTask.v = []
        _ = try await inline.get("x")
        XCTAssertEqual(probe.inTask.v, [true])                                          // the witness rule: a sync-only member runs inline
    }
}
