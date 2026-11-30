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

    private func open(_ path: String) -> SQLiteDatabase {
        SQLiteDatabase(path: { path }, prepare: { c in
            guard c.exec("""
                PRAGMA foreign_keys=ON;
                CREATE TABLE IF NOT EXISTS kv(key TEXT PRIMARY KEY, value TEXT);
                CREATE TABLE IF NOT EXISTS t(id INTEGER PRIMARY KEY, s TEXT);
                CREATE TABLE IF NOT EXISTS u(name TEXT UNIQUE);
                CREATE TABLE IF NOT EXISTS p(id INTEGER PRIMARY KEY);
                CREATE TABLE IF NOT EXISTS ch(pid INTEGER REFERENCES p(id) DEFERRABLE INITIALLY DEFERRED);
                """) else { throw SwilError.runtime(c.errorMessage) }
        })
    }

    private func bytes(_ j: JSON?) -> [UInt8]? { j?.str.map { Array($0.utf8) } }

    func testTextKeepsEveryByteThroughBindingDecodingAndReopen() throws {
        let path = Files.join(tmp, "nul.db"), nul = "a\u{0}b"
        var db = open(path)
        // binding alone: SQLite sees three bytes (the result is plain ASCII, so decoding is not involved)
        XCTAssertEqual(try db.one("SELECT hex(?) AS h", nul)?["h"].str, "610062")
        XCTAssertEqual(try db.one("SELECT length(CAST(? AS BLOB)) AS n", nul)?["n"].int, 3)
        // decoding alone: text produced inside SQLite
        XCTAssertEqual(bytes(try db.one("SELECT char(97,0,98) AS s")?["s"]), [97, 0, 98])
        XCTAssertEqual(bytes(try db.one("SELECT CAST(x'00' AS TEXT) AS s")?["s"]), [0])
        // both
        XCTAssertEqual(bytes(try db.one("SELECT ? AS s", nul)?["s"]), [97, 0, 98])

        let values: [String?] = [nul, "", nil, "h\u{e9}llo \u{1F30D} \u{65E5}\u{672C}", "\u{0}"]
        try db.tx { for (i, v) in values.enumerated() { try db.x("INSERT INTO t(id,s) VALUES(?,?)", i, v) } }
        try db.set("k", .string(nul))
        db = open(path)                                                     // a new connection on the same file
        let rows = try db.q("SELECT id, s, typeof(s) AS ty FROM t ORDER BY id")
        XCTAssertEqual(rows.map { $0["ty"].str }, ["text", "text", "null", "text", "text"])
        XCTAssertEqual(rows.map { bytes($0["s"]) }, values.map { $0.map { Array($0.utf8) } })
        XCTAssertEqual(rows[1]["s"], .string(""))
        XCTAssertEqual(rows[2]["s"], .null)
        XCTAssertEqual(try db.q("SELECT id FROM t WHERE s=?", nul).map { $0["id"].int }, [0])
        XCTAssertEqual(try db.q("SELECT id FROM t WHERE s=?", "a").count, 0)
        XCTAssertEqual(try db.q("SELECT id FROM t WHERE s=?", "").map { $0["id"].int }, [1])
        XCTAssertEqual(try db.get("k"), .string(nul))
    }

    func testBlobScanThrowsWhenAStepFails() throws {
        let db = open(Files.join(tmp, "scan.db"))
        var seen: [Int] = []
        // rows 1 and 2 succeed; row 3 raises "malformed JSON" while stepping, after prepare succeeded
        let sql = "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<3) SELECT i, json(CASE WHEN i<3 THEN '[1]' ELSE '[' END) FROM n"
        XCTAssertThrowsError(try db.blobScan(sql, []) { i, _ in seen.append(i) }) { XCTAssertTrue("\($0)".hasPrefix("sqlite: malformed JSON"), "\($0)") }
        XCTAssertEqual(seen, [1, 2])
        seen = []
        try db.blobScan("SELECT 7, x'0102'", []) { i, b in seen.append(i); XCTAssertEqual(Array(b), [1, 2]) }
        XCTAssertEqual(seen, [7])
    }

    func testFailedWriteTransactionRollsBackAndTheNextOneCommits() throws {
        let path = Files.join(tmp, "tx.db")
        let db = open(path)
        // a statement fails inside the body
        XCTAssertThrowsError(try db.tx {
            try db.x("INSERT INTO u VALUES('a')")
            try db.x("INSERT INTO u VALUES('dup')")
            try db.x("INSERT INTO u VALUES('dup')")
        }) { XCTAssertTrue("\($0)".hasPrefix("sqlite: UNIQUE constraint failed: u.name"), "\($0)") }
        XCTAssertEqual(try db.one("SELECT count(*) AS n FROM u")?["n"].int, 0)
        // COMMIT itself fails (deferred foreign key)
        XCTAssertThrowsError(try db.tx { try db.x("INSERT INTO ch VALUES(99)") }) {
            XCTAssertTrue("\($0)".hasPrefix("sqlite: FOREIGN KEY constraint failed"), "\($0)")
        }
        XCTAssertEqual(try db.one("SELECT count(*) AS n FROM ch")?["n"].int, 0)
        // the same connection then commits normally, visible to a new connection
        try db.tx { try db.x("INSERT INTO p VALUES(1)"); try db.x("INSERT INTO ch VALUES(1)"); try db.x("INSERT INTO u VALUES('b')") }
        let other = open(path)
        XCTAssertEqual(try other.one("SELECT (SELECT count(*) FROM ch) AS c, (SELECT group_concat(name) FROM u) AS u")?["u"].str, "b")
        XCTAssertEqual(try other.one("SELECT count(*) AS n FROM ch")?["n"].int, 1)
    }

    // Stored JSON: a record the Python engine wrote (nonfinite numbers, Python's float text) reads back after a reopen, and writing
    // it again stores the same text, so digests over it still verify.
    func testHistoricalJSONWithNonfiniteNumbersSurvivesReopenAndRewrite() throws {
        let path = Files.join(tmp, "py.db")
        let python = #"{"big":1000000000000000.0,"exp":1e-05,"inf":Infinity,"n":[1,2.5,1e+16],"nan":NaN,"neg":-Infinity,"nz":-0.0}"#
        try open(path).x("INSERT INTO kv(key,value) VALUES('rec',?)", python)
        let db = open(path)
        let v = try db.get("rec")
        XCTAssertEqual(v["inf"], .double(.infinity))
        XCTAssertEqual(v["neg"], .double(-.infinity))
        XCTAssertTrue(v["nan"].optDbl?.isNaN == true)
        XCTAssertEqual(v["n"], [1, .double(2.5), .double(1e16)])
        try db.set("rec", v)
        XCTAssertEqual(try open(path).one("SELECT value FROM kv WHERE key='rec'")?["value"].str, python)
    }
}
