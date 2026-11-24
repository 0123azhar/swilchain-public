// A Tracer over one SQLite `spans` table: run → step → agent call → tool call, with durations, tokens, cost, provider and errors.
// The open-span stack is per thread; without an explicit parent or a stack, a span hangs off SpanContext.current (async callers), else
// the run's newest open step or root span (worker threads).
import Foundation
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainStore

/// Records parent-child spans, timing and usage in SQLite.
public struct SQLiteTracer: SyncTracer {
    /// Schema for storing spans and indexing them by run. Execute it when preparing the database.
    public static let ddl = """
    CREATE TABLE IF NOT EXISTS spans(id INTEGER PRIMARY KEY, parent INTEGER, work_id INTEGER, project TEXT, kind TEXT, name TEXT,
        provider TEXT, model TEXT, ref TEXT, started REAL, ended REAL, dur_s REAL, ok INTEGER, error TEXT,
        input INTEGER, cached INTEGER, output INTEGER, cost_usd REAL);
    CREATE INDEX IF NOT EXISTS spans_work ON spans(work_id, id);
    """

    let db: SQLiteDatabase
    let key: String
    let redactor: Redactor

    /// `key` names this tracer's per-thread span stack; `redactor` cleans error texts before they are stored.
    public init(db: SQLiteDatabase, key: String = "swilchain.spans", redactor: Redactor = .standard) {
        self.db = db
        self.key = key
        self.redactor = redactor
    }

    /// Innermost open span on this thread (parent for the next one).
    public var current: Int? { (Thread.current.threadDictionary[key] as? [Int])?.last }
    public func push(_ id: Int) { Thread.current.threadDictionary[key] = ((Thread.current.threadDictionary[key] as? [Int]) ?? []) + [id] }
    public func pop() { var s = (Thread.current.threadDictionary[key] as? [Int]) ?? []; if !s.isEmpty { s.removeLast() }; Thread.current.threadDictionary[key] = s }

    @discardableResult
    public func open(_ kind: String, _ name: String, _ attrs: SpanAttributes, parent: Int?, started: Double?) -> Int {
        // worker threads (parallel experts) have no stack: hang off the task's span, else the run's innermost open span
        let par = parent ?? current ?? SpanContext.current.get() ?? attrs.run.flatMap { w in try? db.one("SELECT id FROM spans WHERE work_id=? AND kind IN ('step','work') AND ended IS NULL ORDER BY id DESC LIMIT 1", w)?["id"].optInt }
        return (try? db.x("INSERT INTO spans(parent,work_id,project,kind,name,provider,model,ref,started) VALUES(?,?,?,?,?,?,?,?,?)",
                          par, attrs.run, attrs.scope, kind, name, attrs.provider, attrs.model, attrs.ref, started ?? now()).lastRowId) ?? 0
    }

    public func close(_ id: Int, _ end: SpanEnd) {
        guard id > 0 else { return }
        let e = end.ended ?? now(), u = end.usage
        _ = try? db.x("UPDATE spans SET ended=?, dur_s=round(?-started,3), ok=?, error=?, input=?, cached=?, output=?, cost_usd=?, "
            + "provider=COALESCE(?,provider), model=COALESCE(NULLIF(?,''),model) WHERE id=?",
            e, e, end.ok, redactor.redact(end.error).cut(400), u["input"].optInt, u["cached"].optInt, u["output"].optInt, end.costUsd,
            end.provider, end.model, id)
    }

    /// The open root span ("work") of a run, opened on first use; a resumed run reuses it.
    public func root(run: Int, scope: String, name: String) -> Int {
        if let r = try? db.one("SELECT id FROM spans WHERE work_id=? AND kind='work' AND ended IS NULL ORDER BY id DESC LIMIT 1", run) { return r["id"].int }
        return open("work", name, SpanAttributes(run: run, scope: scope), parent: 0, started: nil)
    }

    /// Record tool calls a backend reported (name, start, end, error) as children of an agent span.
    public func tools(_ calls: [JSON], parent: Int, _ attrs: SpanAttributes) {
        for c in calls {
            let id = open("tool", c["name"].s, attrs, parent: parent, started: c["start"].dbl)
            close(id, SpanEnd(ok: !c["error"].truthy, error: c["error"].s, ended: c["end"].optDbl ?? c["start"].dbl))
        }
    }

    /// Record attempts a retry wrapper repeated as failed children of an agent span.
    public func retries(_ errors: [String], parent: Int, _ attrs: SpanAttributes) {
        for (i, e) in errors.enumerated() {
            let id = open("retry", "attempt \(i + 1)", attrs, parent: parent, started: nil)
            close(id, SpanEnd(ok: false, error: e))
        }
    }

    /// Indented tree of a run's spans with duration, tokens, cost and errors (⏸ for a suspension, ✗ for a failure).
    public func tree(run: Int) throws -> [String] {
        let rows = try db.q("SELECT * FROM spans WHERE work_id=? ORDER BY id", run)
        var kids: [Int: [JSON]] = [:]
        let ids = Set(rows.map { $0["id"].int })
        for r in rows { kids[ids.contains(r["parent"].int) ? r["parent"].int : 0, default: []].append(r) }
        var out: [String] = []
        func walk(_ p: Int, _ d: Int) {
            for r in kids[p] ?? [] {
                var s = String(repeating: "  ", count: d) + "\(r["kind"].s) \(r["name"].s)"
                if !r["provider"].s.isEmpty { s += " [\(r["provider"].s)\(r["model"].s.isEmpty ? "" : "/" + r["model"].s)]" }
                s += r["ended"].isNull ? " running" : " \(r["dur_s"].dbl)s"
                if r["input"].optInt != nil { s += " in=\(r["input"].int) cached=\(r["cached"].int) out=\(r["output"].int)" }
                if let c = r["cost_usd"].optDbl, c > 0 { s += String(format: " $%.4f", c) }
                if !r["ended"].isNull, !r["ok"].truthy { s += " ✗ \(r["error"].s.cut(80))" }
                else if r["error"].s.hasPrefix("waiting: ") { s += " ⏸ \(r["error"].s.dropFirst(9).description.cut(80))" }
                out.append(s)
                walk(r["id"].int, d + 1)
            }
        }
        walk(0, 0)
        return out
    }
}
