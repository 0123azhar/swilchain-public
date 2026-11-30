// KVConversationMemory: newest turns, sessions within their TTL, other keys kept, concurrent appends.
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
@_spi(Internal) import SwilChainCore
import os

// KVConversationMemory: newest turns, sessions within their TTL, other keys kept, concurrent appends.

final class KVConversationMemoryTests: Base {
    final class Dict: SyncKeyValueStore, @unchecked Sendable {
        private let values = Locked<[String: JSON]>([:])
        func get(_ key: String) throws -> JSON { values.v[key] ?? .null }
        func set(_ key: String, _ value: JSON) throws { values.withValue { $0[key] = value } }
        func update(_ key: String, _ edit: (inout JSON) -> Void) throws { values.withValue { edit(&$0[key, default: .null]) } }
    }

    func testConversationKeepsNewestTurnsResumesWithinTTLAndKeepsOtherKeys() throws {
        let kv = Dict(), mem = KVConversationMemory(store: kv, prefix: "chat.", limit: 3, sessionTTL: 100)
        try mem.update("t") { $0["provider"] = "codex" }
        try mem.append("t", (1...4).map { ChatTurn(role: "owner", text: "q\($0)", at: Double($0)) })
        try mem.append("t", [ChatTurn(role: "agent", text: "a", at: 5, metadata: ["provider": "claude"])])
        XCTAssertEqual(try mem.history("t").map(\.text), ["q3", "q4", "a"])
        XCTAssertEqual(try kv.get("chat.t")["history"][2], ["role": "agent", "text": "a", "at": 5.0, "provider": "claude"])
        XCTAssertEqual(try mem.history("t").last?.metadata, ["provider": "claude"])
        try mem.setSession("t", id: "s1", backend: "claude", at: 1000)
        XCTAssertEqual(try mem.resumeId("t", backend: "claude", now: 1050), "s1")
        XCTAssertNil(try mem.resumeId("t", backend: "codex", now: 1050))                  // a session belongs to one backend
        XCTAssertNil(try mem.resumeId("t", backend: "claude", now: 1101))                 // past the TTL
        try mem.replace("t", [ChatTurn(role: "owner", text: "new", at: 6)])
        XCTAssertEqual(try mem.history("t").map(\.text), ["new"])
        XCTAssertEqual(try mem.session("t"), ChatSession(id: "s1", backend: "claude", at: 1000))   // replace keeps the session
        try mem.clear("t")
        XCTAssertEqual(try mem.history("t").count, 0)
        XCTAssertNil(try mem.session("t"))
        XCTAssertEqual(try kv.get("chat.t")["provider"], "codex")
        XCTAssertTrue(try mem.history("other").isEmpty)
    }

    func testConcurrentAppendsKeepEveryTurnAcrossStoreInstances() async throws {
        let path = Files.join(tmp, "history.db")
        func memory() -> KVConversationMemory {
            let db = SQLiteDatabase(path: { path }) { c in
                guard c.exec("CREATE TABLE IF NOT EXISTS kv(key TEXT PRIMARY KEY, value TEXT)") else { throw SwilError.runtime(c.errorMessage) }
            }
            return KVConversationMemory(store: db)
        }
        let first = memory(), second = memory()
        _ = try await first.history("t")
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<20 {
                group.addTask {
                    let store = i.isMultiple(of: 2) ? first : second
                    try await store.append("t", [ChatTurn(role: "user", text: String(i), at: Double(i))])
                }
            }
            try await group.waitForAll()
        }
        let turns = try await first.history("t")
        XCTAssertEqual(turns.compactMap { Int($0.text) }.sorted(), Array(0..<20))
    }

    func sqliteMemory(limit: Int, sessionTTL: Double = 100) -> KVConversationMemory {
        let db = SQLiteDatabase(path: { [tmp] in Files.join(tmp, "history.db") }) { c in
            guard c.exec("CREATE TABLE IF NOT EXISTS kv(key TEXT PRIMARY KEY, value TEXT)") else { throw SwilError.runtime(c.errorMessage) }
        }
        return KVConversationMemory(store: db, limit: limit, sessionTTL: sessionTTL)
    }

    // Each check opens the SQLite file again: metadata of every JSON type and the record's other keys are kept, the newest
    // `limit` turns stay (exactly `limit` is not cut; 0 keeps none) and a session is resumable for less than `sessionTTL`.
    func testHistoryMetadataAndRetentionBoundariesSurviveReopening() throws {
        let meta: JSON = ["provider": "claude", "tokens": 12, "cost": 0.25, "tools": ["read", "edit"], "flags": ["ok": true]]
        try sqliteMemory(limit: 3).update("t") { $0["provider"] = "codex" }
        try sqliteMemory(limit: 3).append("t", [ChatTurn(role: "user", text: "q1", at: 1, metadata: meta)])
        try sqliteMemory(limit: 3).append("t", [ChatTurn(role: "assistant", text: "a1", at: 2), ChatTurn(role: "user", text: "q2", at: 3)])
        XCTAssertEqual(try sqliteMemory(limit: 3).history("t").map(\.text), ["q1", "a1", "q2"])
        XCTAssertEqual(try sqliteMemory(limit: 3).history("t").first?.metadata, meta)
        try sqliteMemory(limit: 3).append("t", [ChatTurn(role: "assistant", text: "a2", at: 4)])
        XCTAssertEqual(try sqliteMemory(limit: 3).history("t").map(\.text), ["a1", "q2", "a2"])
        try sqliteMemory(limit: 3).append("t", (5...9).map { ChatTurn(role: "user", text: "m\($0)", at: Double($0)) })
        XCTAssertEqual(try sqliteMemory(limit: 3).history("t").map(\.text), ["m7", "m8", "m9"])
        try sqliteMemory(limit: 3).setSession("t", id: "s1", backend: "claude", at: 1000)
        try sqliteMemory(limit: 0).append("t", [ChatTurn(role: "user", text: "x", at: 10)])
        XCTAssertEqual(try sqliteMemory(limit: 0).history("t").count, 0)
        XCTAssertEqual(try sqliteMemory(limit: 3).record("t")["provider"], "codex")
        XCTAssertEqual(try sqliteMemory(limit: 3).resumeId("t", backend: "claude", now: 1099.5), "s1")
        XCTAssertNil(try sqliteMemory(limit: 3).resumeId("t", backend: "claude", now: 1100))                   // at the TTL: expired
        try sqliteMemory(limit: 3).setSession("t", id: nil, backend: "claude", at: 1001)
        XCTAssertNil(try sqliteMemory(limit: 3).session("t"))
    }

    func testConcurrentAppendsPastTheLimitKeepExactlyTheLimit() async throws {
        let first = sqliteMemory(limit: 5), second = sqliteMemory(limit: 5)
        _ = try await first.history("t")
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<20 {
                group.addTask { try await (i.isMultiple(of: 2) ? first : second).append("t", [ChatTurn(role: "user", text: String(i), at: Double(i))]) }
            }
            try await group.waitForAll()
        }
        let texts = try await sqliteMemory(limit: 5).history("t").map(\.text)
        XCTAssertEqual(texts.count, 5)
        XCTAssertEqual(Set(texts).count, 5)
    }
}
