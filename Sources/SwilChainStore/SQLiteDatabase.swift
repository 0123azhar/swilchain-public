// SQLite storage: one connection per thread and path, JSON rows, re-entrant write transactions, BLOB helpers, and a KeyValueStore
// over a kv(key TEXT PRIMARY KEY, value TEXT) table. The owner supplies the path (read on every call) and `prepare` (its schema and
// migrations, run on every new connection); this target holds no schema of its own.
import Foundation
import SQLite3
@_spi(Internal) import SwilChainCore

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// What a statement did: the last inserted row id and the number of rows changed.
public struct Exec: Sendable {
    /// SQLite row identifier of the most recent successful insert on this connection.
    public let lastRowId: Int
    /// Number of rows affected by the statement.
    public let changes: Int
}

/// A SQLite handle used to prepare the schema when opening a database.
public final class SQLiteConnection: @unchecked Sendable {  // unchecked: SQLite serializes handle access; transaction depth belongs to the owning database thread
    fileprivate let h: OpaquePointer
    /// Filesystem path of the opened database.
    public let path: String
    fileprivate var depth = 0

    /// Open `path` (30 s busy timeout, WAL journal), then run `prepare` on the new connection.
    public init(path: String, prepare: (SQLiteConnection) throws -> Void) throws {
        self.path = path
        var handle: OpaquePointer?
        guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK,
              let handle else {
            sqlite3_close(handle)
            throw SwilError.runtime("cannot open \(path)")
        }
        h = handle
        sqlite3_busy_timeout(h, 30000)
        sqlite3_exec(h, "PRAGMA journal_mode=WAL", nil, nil, nil)
        try prepare(self)
    }

    /// Run one or more statements that return no rows. False on failure; `errorMessage` says why.
    @discardableResult
    public func exec(_ sql: String) -> Bool { sqlite3_exec(h, sql, nil, nil, nil) == SQLITE_OK }

    /// Diagnostic from the last SQLite error on the connection.
    public var errorMessage: String {
        let mutex = sqlite3_db_mutex(h)
        sqlite3_mutex_enter(mutex)
        defer { sqlite3_mutex_leave(mutex) }
        return String(cString: sqlite3_errmsg(h))
    }

    deinit { sqlite3_close(h) }
}

/// Provides per-thread SQLite connections, transactions and JSON key-value storage.
public final class SQLiteDatabase: SyncKeyValueStore {
    private let path: @Sendable () -> String
    private let prepare: @Sendable (SQLiteConnection) throws -> Void
    private let key = "swilchain.sqlite." + UUID().uuidString   // this instance's connection in each thread's dictionary

    /// Resolves the path per access and runs schema preparation on each new connection.
    public init(path: @escaping @Sendable () -> String, prepare: @escaping @Sendable (SQLiteConnection) throws -> Void) {
        self.path = path
        self.prepare = prepare
    }

    /// One connection per thread, reopened when the path changes (an owner may switch databases between calls).
    public func conn() throws -> SQLiteConnection {
        let path = self.path()
        let td = Thread.current.threadDictionary
        if let c = td[key] as? SQLiteConnection, c.path == path { return c }
        try Files.mkdir((path as NSString).deletingLastPathComponent)
        let c = try SQLiteConnection(path: path, prepare: prepare)
        td[key] = c
        return c
    }

    @_spi(Internal) public static func bind(_ st: OpaquePointer?, _ args: [JSONable?], from: Int32 = 1) {
        for (n, a) in args.enumerated() {
            let i = Int32(n) + from
            switch a?.json ?? .null {
            case .null: sqlite3_bind_null(st, i)
            case .bool(let v): sqlite3_bind_int64(st, i, v ? 1 : 0)
            case .int(let v): sqlite3_bind_int64(st, i, Int64(v))
            case .double(let v): sqlite3_bind_double(st, i, v)
            case .string(let v): bindText(st, i, v)
            case let v: bindText(st, i, v.dump())
            }
        }
    }

    // Explicit byte length: a C-string conversion would stop at the first NUL.
    private static func bindText(_ st: OpaquePointer?, _ i: Int32, _ s: String) {
        s.utf8CString.withUnsafeBufferPointer {
            _ = sqlite3_bind_text64(st, i, $0.baseAddress, sqlite3_uint64($0.count - 1), SQLITE_TRANSIENT, UInt8(SQLITE_UTF8))
        }
    }

    // Text by its byte count (column_text before column_bytes, as SQLite requires), not up to the first NUL.
    private static func columnText(_ st: OpaquePointer?, _ i: Int32) -> String {
        guard let p = sqlite3_column_text(st, i) else { return "" }
        return String(decoding: UnsafeBufferPointer(start: p, count: Int(sqlite3_column_bytes(st, i))), as: UTF8.self)
    }

    private static func failure(_ c: SQLiteConnection, _ sql: String) -> SwilError {
        .runtime("sqlite: \(c.errorMessage) in: \(sql.cut(120))")
    }

    /// Run a statement whose first parameter is a BLOB (the rest are `args`).
    public func blobPut(_ sql: String, _ blob: Data, args: [JSONable?]) throws {
        let c = try conn()
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(c.h, sql, -1, &st, nil) == SQLITE_OK else { throw Self.failure(c, sql) }
        defer { sqlite3_finalize(st) }
        _ = blob.withUnsafeBytes { sqlite3_bind_blob(st, 1, $0.baseAddress, Int32($0.count), SQLITE_TRANSIENT) }
        Self.bind(st, args, from: 2)
        guard sqlite3_step(st) == SQLITE_DONE else { throw Self.failure(c, sql) }
    }

    /// Binds a BLOB and positional arguments to a write statement.
    public func blobPut(_ sql: String, _ blob: Data, _ args: JSONable?...) throws { try blobPut(sql, blob, args: args) }

    /// Visit rows of (integer, BLOB) without copying the BLOB; the bytes are valid only inside `each`.
    public func blobScan(_ sql: String, _ args: [JSONable?], _ each: (Int, UnsafeRawBufferPointer) -> Void) throws {
        let c = try conn()
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(c.h, sql, -1, &st, nil) == SQLITE_OK else { throw Self.failure(c, sql) }
        defer { sqlite3_finalize(st) }
        Self.bind(st, args)
        while true {
            let rc = sqlite3_step(st)
            if rc == SQLITE_DONE { return }
            guard rc == SQLITE_ROW else { throw Self.failure(c, sql) }
            each(Int(sqlite3_column_int64(st, 0)), UnsafeRawBufferPointer(start: sqlite3_column_blob(st, 1), count: Int(sqlite3_column_bytes(st, 1))))
        }
    }

    /// Rows as JSON objects (integer, real, null or text columns), and what the statement did.
    public func run(_ sql: String, _ args: [JSONable?]) throws -> ([JSON], Exec) {
        let c = try conn()
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(c.h, sql, -1, &st, nil) == SQLITE_OK else { throw Self.failure(c, sql) }
        defer { sqlite3_finalize(st) }
        Self.bind(st, args)
        var rows: [JSON] = []
        let n = sqlite3_column_count(st)
        while true {
            let rc = sqlite3_step(st)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw Self.failure(c, sql) }
            var o: [String: JSON] = [:]
            for i in 0..<n {
                let name = String(cString: sqlite3_column_name(st, i))
                switch sqlite3_column_type(st, i) {
                case SQLITE_INTEGER: o[name] = .int(Int(sqlite3_column_int64(st, i)))
                case SQLITE_FLOAT: o[name] = .double(sqlite3_column_double(st, i))
                case SQLITE_NULL: o[name] = .null
                default: o[name] = .string(Self.columnText(st, i))
                }
            }
            rows.append(.object(o))
        }
        return (rows, Exec(lastRowId: Int(sqlite3_last_insert_rowid(c.h)), changes: Int(sqlite3_changes(c.h))))
    }

    /// Returns every matching row as a JSON object keyed by column name.
    public func q(_ sql: String, _ args: JSONable?...) throws -> [JSON] { try run(sql, args).0 }
    /// Returns matching rows using an array of bind parameters.
    public func q(_ sql: String, args: [JSONable?]) throws -> [JSON] { try run(sql, args).0 }
    /// Returns the first matching row, or nil when the query is empty.
    public func one(_ sql: String, _ args: JSONable?...) throws -> JSON? { try run(sql, args).0.first }
    /// Executes a write and reports its row count and last inserted identifier.
    @discardableResult
    public func x(_ sql: String, _ args: JSONable?...) throws -> Exec { try run(sql, args).1 }
    /// Executes a write with an array of bind parameters.
    @discardableResult
    public func x(_ sql: String, args: [JSONable?]) throws -> Exec { try run(sql, args).1 }

    /// Re-entrant write transaction (BEGIN IMMEDIATE serialises writers across threads and processes).
    public func tx<T>(_ body: () throws -> T) throws -> T {
        let c = try conn()
        if c.depth > 0 {
            c.depth += 1
            defer { c.depth -= 1 }
            return try body()
        }
        try x("BEGIN IMMEDIATE")
        c.depth = 1
        defer { c.depth = 0 }
        do {
            let r = try body()
            try x("COMMIT")
            return r
        } catch {
            _ = try? x("ROLLBACK")
            throw error
        }
    }

    public func get(_ key: String) throws -> JSON {
        JSON.parse(try one("SELECT value FROM kv WHERE key=?", key)?["value"].str) ?? .null
    }

    public func update(_ key: String, _ edit: (inout JSON) -> Void) throws {
        try tx {
            var value = try get(key)
            edit(&value)
            try set(key, value)
        }
    }

    public func set(_ key: String, _ value: JSON) throws {
        try x("INSERT INTO kv(key,value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value", key, value.dump())
    }
}

// async main API
extension SQLiteDatabase {
    /// Run a whole synchronous operation (statements, a `tx`) on one `Blocking.io` thread, off the cooperative pool.
    public func perform<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await Blocking.run { try body() }
    }

    public func get(_ key: String) async throws -> JSON {
        try await Blocking.run { try self.get(key) }
    }

    public func set(_ key: String, _ value: JSON) async throws {
        try await Blocking.run { try self.set(key, value) }
    }
}
