// SQLiteDatabase with its own prepare step.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainStore
import XCTest
import os

final class SQLiteDatabaseTests: Base {
    func testSQLiteDatabaseStandsAloneWithItsOwnPrepare() throws {
        let path = OSAllocatedUnfairLock(initialState: Files.join(tmp, "a", "t.db"))
        let db = SQLiteDatabase(path: { path.withLock { $0 } }, prepare: { c in
            guard c.exec("CREATE TABLE IF NOT EXISTS kv(key TEXT PRIMARY KEY, value TEXT)") else { throw SwilError.runtime(c.errorMessage) }
        })
        let kv: any SyncKeyValueStore = db
        XCTAssertEqual(try kv.get("k"), .null)
        try kv.set("k", ["n": 1])
        XCTAssertEqual(try kv.get("k")["n"].int, 1)
        try db.tx { try db.tx { try kv.set("k", .int(2)) } }
        XCTAssertThrowsError(try db.tx { try kv.set("k", .int(3)); throw SwilError.value("undo") })
        XCTAssertEqual(try kv.get("k"), .int(2))
        XCTAssertThrowsError(try db.q("SELECT nope FROM kv")) { XCTAssertTrue("\($0)".hasPrefix("sqlite: no such column: nope")) }
        path.withLock { $0 = Files.join(tmp, "b", "t.db") }                 // the path is read on every call: a new database, a new connection
        XCTAssertEqual(try kv.get("k"), .null)
    }
}
