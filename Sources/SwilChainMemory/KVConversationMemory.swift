// Conversation history in a KeyValueStore: one record per thread at `prefix + thread`, shaped
// {session:{id,provider,at}, history:[{role,text,at,…}], …}. Other keys in the record are kept, so callers can store their own
// per-thread settings next to the history (`record`/`update`).
import Foundation
@_spi(Internal) import SwilChainCore

/// Stores bounded turn histories and expiring backend sessions in a JSON key-value store.
public final class KVConversationMemory: SyncConversationMemory {
    let store: any SyncKeyValueStore
    /// Prefix prepended to each conversation thread's storage key.
    public let prefix: String
    /// The newest turns kept per thread.
    public let limit: Int
    /// How long, in seconds, a backend session stays resumable after its last use.
    public let sessionTTL: Double

    /// Selects the key namespace, maximum retained turns and session lifetime in seconds.
    public init(store: any SyncKeyValueStore, prefix: String = "agent.", limit: Int = 60, sessionTTL: Double = 1800) {
        self.store = store
        self.prefix = prefix
        self.limit = limit
        self.sessionTTL = sessionTTL
    }

    @_spi(Internal) public func key(_ thread: String) -> String { prefix + thread }

    /// The thread's whole record, or `[:]` when there is none.
    @_spi(Internal) public func record(_ thread: String) throws -> JSON {
        let r = try store.get(key(thread))
        return r.isNull ? [:] : r
    }

    /// Read, change and write back the thread's record.
    @_spi(Internal) public func update(_ thread: String, _ body: (inout JSON) -> Void) throws {
        try store.update(key(thread)) { record in
            if record.isNull { record = [:] }
            body(&record)
        }
    }

    public func history(_ thread: String) throws -> [ChatTurn] {
        try record(thread)["history"].arr.map { t in
            var extra = t
            for k in ["role", "text", "at"] { extra[k] = .null }
            return ChatTurn(role: t["role"].s, text: t["text"].s, at: t["at"].dbl, metadata: .object(extra.obj.filter { !$0.value.isNull }))
        }
    }

    public func append(_ thread: String, _ turns: [ChatTurn]) throws {
        try update(thread) { $0["history"] = .array(Array(($0["history"].arr + turns.map(Self.json)).suffix(max(0, limit)))) }
    }

    public func replace(_ thread: String, _ turns: [ChatTurn]) throws {
        try update(thread) { $0["history"] = .array(Array(turns.map(Self.json).suffix(max(0, limit)))) }
    }

    public func session(_ thread: String) throws -> ChatSession? {
        let s = try record(thread)["session"]
        guard case .object = s else { return nil }
        return ChatSession(id: s["id"].s, backend: s["provider"].s, at: s["at"].dbl)
    }

    public func resumeId(_ thread: String, backend: String, now: Double) throws -> String? {
        guard let s = try session(thread), s.at > now - sessionTTL, s.backend == backend, !s.id.isEmpty else { return nil }
        return s.id
    }

    public func setSession(_ thread: String, id: String?, backend: String, at: Double) throws {
        try update(thread) { $0["session"] = id.map { ["id": J($0), "provider": J(backend), "at": .double(at)] } ?? .null }
    }

    public func clear(_ thread: String) throws {
        try update(thread) { $0["history"] = []; $0["session"] = .null }
    }

    static func json(_ t: ChatTurn) -> JSON {
        var o = t.metadata.obj
        o["role"] = J(t.role)
        o["text"] = J(t.text)
        o["at"] = .double(t.at)
        return .object(o)
    }
}

// async main API
extension KVConversationMemory {
    public func history(_ thread: String) async throws -> [ChatTurn] { try await Blocking.run { try self.history(thread) } }
    public func append(_ thread: String, _ turns: [ChatTurn]) async throws { try await Blocking.run { try self.append(thread, turns) } }
    public func replace(_ thread: String, _ turns: [ChatTurn]) async throws { try await Blocking.run { try self.replace(thread, turns) } }
    public func session(_ thread: String) async throws -> ChatSession? { try await Blocking.run { try self.session(thread) } }

    public func resumeId(_ thread: String, backend: String, now: Double) async throws -> String? {
        try await Blocking.run { try self.resumeId(thread, backend: backend, now: now) }
    }

    public func setSession(_ thread: String, id: String?, backend: String, at: Double) async throws {
        try await Blocking.run { try self.setSession(thread, id: id, backend: backend, at: at) }
    }

    public func clear(_ thread: String) async throws { try await Blocking.run { try self.clear(thread) } }
}
