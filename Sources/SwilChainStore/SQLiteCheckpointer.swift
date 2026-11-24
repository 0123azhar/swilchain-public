// A Checkpointer over one SQLite table: one row per thread holding the next step and the state after the last step.
import Foundation
@_spi(Internal) import SwilChainCore

/// Stores a graph's next step and JSON state in SQLite.
public final class SQLiteCheckpointer: SyncCheckpointer {
    /// Schema for the default checkpoint table. Execute it when preparing the database.
    public static let ddl = "CREATE TABLE IF NOT EXISTS wf(work_id INTEGER PRIMARY KEY, next TEXT, state TEXT, updated REAL);"

    let db: SQLiteDatabase
    let table: String

    /// `table` must have the columns of `ddl` (work_id, next, state, updated).
    public init(db: SQLiteDatabase, table: String = "wf") {
        self.db = db
        self.table = table
    }

    /// nil when the thread has no checkpoint. A state that does not parse comes back as `.null`.
    public func load(_ thread: Int) throws -> Checkpoint? {
        guard let row = try db.one("SELECT next, state FROM \(table) WHERE work_id=?", thread) else { return nil }
        return Checkpoint(next: row["next"].s, state: JSON.parse(row["state"].str) ?? .null)
    }

    public func save(_ thread: Int, _ checkpoint: Checkpoint) throws {
        try db.x("INSERT INTO \(table)(work_id,next,state,updated) VALUES(?,?,?,?) ON CONFLICT(work_id) DO UPDATE SET next=excluded.next, "
            + "state=excluded.state, updated=excluded.updated", thread, checkpoint.next, checkpoint.state.dump(), now())
    }
}

// async main API
extension SQLiteCheckpointer {
    public func load(_ thread: Int) async throws -> Checkpoint? {
        try await Blocking.run { try self.load(thread) }
    }

    public func save(_ thread: Int, _ checkpoint: Checkpoint) async throws {
        try await Blocking.run { try self.save(thread, checkpoint) }
    }
}
