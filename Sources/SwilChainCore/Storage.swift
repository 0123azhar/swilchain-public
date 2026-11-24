// Storage seams: a key-value store (StudioCore's kv table) and an audit log (its hash-chained audit table).
import Foundation

/// Reads and writes JSON values under string keys.
public protocol KeyValueStore: Sendable {
    /// `.null` when the key is missing.
    func get(_ key: String) async throws -> JSON
    /// Stores the JSON value for the supplied key.
    func set(_ key: String, _ value: JSON) async throws
}

/// Key-value operations that can participate in a transaction on the calling thread.
public protocol SyncKeyValueStore: KeyValueStore {
    /// `.null` when the key is missing.
    func get(_ key: String) throws -> JSON
    /// Stores the value on the calling thread.
    func set(_ key: String, _ value: JSON) throws
    /// Atomically read, edit and write one value.
    func update(_ key: String, _ edit: (inout JSON) -> Void) throws
}

/// Receives structured audit events from framework components.
public protocol Auditor: Sendable {
    /// Records an event, its actor and payload, and any associated scope or run.
    func record(_ event: String, actor: String, scope: String?, run: Int?, ref: String?, _ data: JSON) async throws
}

/// Synchronous tier of `Auditor` (the hash-chained audit table is written inside sync transactions).
public protocol SyncAuditor: Auditor {
    /// Records the attributed event on the calling thread.
    func record(_ event: String, actor: String, scope: String?, run: Int?, ref: String?, _ data: JSON) throws
}
